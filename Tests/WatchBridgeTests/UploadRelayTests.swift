import CryptoKit
import Foundation
import Network
import XCTest
@testable import WatchBridge
import WatchProtocol

/// A relay room in miniature: one phone socket and one Mac socket, every frame passed on as it is (like the Worker's
/// `webSocketMessage`), the largest one remembered.
private final class MiniRelay: @unchecked Sendable {
    private let queue = DispatchQueue(label: "mini.relay")
    private let phone: NWListener, mac: NWListener
    private var ends: [String: NWConnection] = [:]
    private(set) var largest = 0
    private(set) var frames = 0

    init() throws {
        func listener() throws -> NWListener {
            let ws = NWProtocolWebSocket.Options()
            ws.autoReplyPing = true
            let params = NWParameters.tcp
            params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
            return try NWListener(using: params, on: .any)
        }
        phone = try listener(); mac = try listener()
        for (role, l) in [("p", phone), ("m", mac)] {
            let ready = DispatchSemaphore(value: 0)
            l.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
            l.newConnectionHandler = { [weak self] c in self?.accept(role, c) }
            l.start(queue: queue)
            guard ready.wait(timeout: .now() + 5) == .success else { throw NSError(domain: "MiniRelay", code: 1) }
        }
    }

    var phoneURL: URL { URL(string: "ws://127.0.0.1:\(phone.port!.rawValue)")! }
    var macURL: URL { URL(string: "ws://127.0.0.1:\(mac.port!.rawValue)")! }
    var stats: (largest: Int, frames: Int) { queue.sync { (largest, frames) } }

    func stop() {
        queue.sync { ends.values.forEach { $0.cancel() }; phone.cancel(); mac.cancel() }
    }

    private func accept(_ role: String, _ c: NWConnection) {
        ends[role] = c
        c.start(queue: queue)
        // Both ends here: start passing frames (anything sent before waits in the connection).
        if let p = ends["p"], let m = ends["m"] { pass(p, m); pass(m, p) }
    }

    private func pass(_ from: NWConnection, _ to: NWConnection) {
        from.receiveMessage { [weak self] data, _, _, error in
            guard let self, error == nil else { return }
            if let data, !data.isEmpty {
                largest = max(largest, data.count)
                frames += 1
                let meta = NWProtocolWebSocket.Metadata(opcode: .binary)
                to.send(content: data, contentContext: NWConnection.ContentContext(identifier: "frame", metadata: [meta]),
                        isComplete: true, completion: .idempotent)
            }
            pass(from, to)
        }
    }
}

final class UploadRelayTests: XCTestCase {
    /// The relay Worker's `MAX_FRAME` (relay/src/index.ts): it closes a stream that sends a bigger frame.
    static let relayMaxFrame = 1 << 20

    func testAnUploadOfTheCapSizeCrossesTheRelayInSmallFrames() async throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("upload-relay-\(UUID().uuidString)")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        let handler = FakeHandler()   // the server holds it weakly
        let port = UInt16.random(in: 40001...50000)
        let server = BridgeServer(port: port, devices: DeviceStore(url: tmp.appendingPathComponent("devices.json")),
                                  audit: AuditLog(url: tmp.appendingPathComponent("audit.jsonl")), macName: "Test Mac",
                                  handler: handler, hosts: { ["127.0.0.1"] })
        server.uploads = UploadStore(root: tmp.appendingPathComponent("uploads"))
        server.start()
        defer { server.stop() }
        for _ in 0..<50 where server.boundHosts.isEmpty { usleep(20_000) }
        usleep(100_000)
        let token = server.devices.add(name: "Test iPhone").token

        let relay = try MiniRelay()
        defer { relay.stop() }
        let session = URLSession(configuration: .ephemeral)

        // Keys as a real stream agrees them: the phone's hello, the Mac's reply.
        let macKey = Curve25519.KeyAgreement.PrivateKey()
        let hs = try RelayHandshake.Phone(macKey: macKey.publicKey.rawRepresentation.base64EncodedString())
        let macWS = session.webSocketTask(with: relay.macURL), phoneWS = session.webSocketTask(with: relay.phoneURL)
        macWS.maximumMessageSize = 2 << 20; phoneWS.maximumMessageSize = 2 << 20
        macWS.resume(); phoneWS.resume()
        try await phoneWS.send(.data(hs.hello))
        let macChannel = try await RelayStream.answer(macWS, staticKey: macKey)
        guard case .data(let reply) = try await phoneWS.receive() else { return XCTFail("no reply") }
        let phoneChannel = try hs.finish(reply: reply)

        // Mac end: the relay stream ↔ its bridge on loopback (as `RelayConnector.openStream`).
        let toBridge = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        let macPipe = RelayPipe(socket: macWS, local: toBridge, channel: macChannel)
        toBridge.stateUpdateHandler = { if case .ready = $0 { macPipe.run() } }
        toBridge.start(queue: .global())

        // Phone end: a loopback listener URLSession talks to (as `RelayProxy`).
        let proxy = try NWListener(using: .tcp, on: .any)
        let proxyReady = expectation(description: "proxy")
        proxy.stateUpdateHandler = { if case .ready = $0 { proxyReady.fulfill() } }
        var phonePipe: RelayPipe?
        proxy.newConnectionHandler = { c in
            let pipe = RelayPipe(socket: phoneWS, local: c, channel: phoneChannel)
            phonePipe = pipe
            c.stateUpdateHandler = { if case .ready = $0 { pipe.run() } }
            c.start(queue: .global())
        }
        proxy.start(queue: .global())
        await fulfillment(of: [proxyReady], timeout: 5)
        defer { proxy.cancel(); phonePipe?.close(); macPipe.close() }

        let file = Data((0..<NewChatAttachments.maxBytes).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(proxy.port!.rawValue)/v1/uploads")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 60
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("big.bin", forHTTPHeaderField: NewChatAttachments.Header.filename)
        let (body, resp) = try await session.upload(for: req, from: file)
        XCTAssertEqual((resp as? HTTPURLResponse)?.statusCode, 201, String(decoding: body, as: UTF8.self))
        let r = try WireCoder.decoder.decode(UploadResponse.self, from: body)
        XCTAssertEqual(r.size, NewChatAttachments.maxBytes)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(server.uploads?.file(r.id))), file)

        let (largest, frames) = relay.stats
        XCTAssertLessThan(largest, Self.relayMaxFrame, "every frame fits the relay's cap")
        XCTAssertGreaterThan(frames, NewChatAttachments.maxBytes / (64 << 10))
    }
}
