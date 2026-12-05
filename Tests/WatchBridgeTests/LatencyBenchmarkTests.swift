import XCTest
import Network
@testable import WatchBridge
import WatchCore
@testable import WatchProtocol

/// A relay room on 127.0.0.1 that acts like the Worker's Durable Object for one stream: the first socket is the Mac's
/// control socket, the second a phone's stream (the Mac is told to open a data socket for it), the third that data
/// socket. Binary frames are piped between phone and data socket as they come; plain pings get a pong.
final class FakeRoomRelay: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "fake.room")
    private var control: NWConnection?, phone: NWConnection?, data: NWConnection?
    private var early: [Data] = []   // phone → Mac before the Mac's data socket is up
    private var count = 0
    private var macBytes = 0
    private(set) var port: UInt16 = 0

    /// Bytes the Mac sent its phone (sealed frames, as the relay sees them).
    var macToPhoneBytes: Int { queue.sync { macBytes } }
    var url: String { "ws://127.0.0.1:\(port)" }

    init() throws {
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.maximumMessageSize = 4 << 20
        let params = NWParameters.tcp
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        listener = try NWListener(using: params, on: .any)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { [weak self] c in self?.accept(c) }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, let p = listener.port?.rawValue else {
            throw NSError(domain: "FakeRoomRelay", code: 1)
        }
        port = p
    }

    func stop() {
        queue.sync {
            [control, phone, data].forEach { $0?.cancel() }
            listener.cancel()
        }
    }

    private func accept(_ c: NWConnection) {
        let role = count
        count += 1
        c.start(queue: queue)
        switch role {
        case 0: control = c
        case 1:
            phone = c
            if let control { send(control, text: #"{"t":"open","sid":"s1"}"#) }
        case 2:
            data = c
            early.forEach { send(c, binary: $0) }
            early = []
        default: return c.cancel()
        }
        receive(c, role)
    }

    private func receive(_ c: NWConnection, _ role: Int) {
        c.receiveMessage { [weak self] bytes, ctx, _, error in
            guard let self, error == nil else { return }
            let meta = ctx?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            if let bytes {
                switch meta?.opcode {
                case .text?:
                    if RelayPipe.isRelayControl(String(decoding: bytes, as: UTF8.self)) { send(c, text: #"{"t":"pong"}"#) }
                case .binary?:
                    if role == 1 {
                        if let data { send(data, binary: bytes) } else { early.append(bytes) }
                    } else if role == 2, let phone {
                        macBytes += bytes.count
                        send(phone, binary: bytes)
                    }
                case .close?: return
                default: break
                }
            }
            receive(c, role)
        }
    }

    private func send(_ c: NWConnection, text: String) { send(c, Data(text.utf8), .text) }
    private func send(_ c: NWConnection, binary: Data) { send(c, binary, .binary) }
    private func send(_ c: NWConnection, _ d: Data, _ op: NWProtocolWebSocket.Opcode) {
        let ctx = NWConnection.ContentContext(identifier: "m", metadata: [NWProtocolWebSocket.Metadata(opcode: op)])
        c.send(content: d, contentContext: ctx, isComplete: true, completion: .idempotent)
    }
}

/// The phone's end of a relay stream as a local port (what the iOS app's relay proxy does): URLSession talks plain
/// HTTP/WebSocket to it, and the bytes go sealed through the relay to the Mac's bridge.
final class PhoneTunnel: @unchecked Sendable {
    private let listener: NWListener
    private var pipes: [RelayPipe] = []
    private(set) var port: UInt16 = 0

    init(socket: URLSessionWebSocketTask, channel: RelayChannel) throws {
        listener = try NWListener(using: .tcp, on: .any)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { [weak self] c in
            let pipe = RelayPipe(socket: socket, local: c, channel: channel)
            self?.pipes.append(pipe)
            c.stateUpdateHandler = { if case .ready = $0 { pipe.run() } }
            c.start(queue: .global())
        }
        listener.start(queue: .global())
        guard ready.wait(timeout: .now() + 5) == .success, let p = listener.port?.rawValue else {
            throw NSError(domain: "PhoneTunnel", code: 1)
        }
        port = p
    }

    func stop() {
        pipes.forEach { $0.close() }
        listener.cancel()
    }
}

/// T7: how long from a change on the Mac to a phone having it applied in its `LiveState`, and how many bytes a
/// typical change costs: straight to the bridge, through a relay room, and from a transcript write (FSEvents).
extension ServerTests {
    struct Bench {
        var latencies: [Double] = []
        var bytes: [Int] = []

        func percentile(_ p: Double) -> Double {
            let s = latencies.sorted()
            return s.isEmpty ? .nan : s[min(s.count - 1, Int((Double(s.count - 1) * p).rounded()))]
        }

        func report(_ name: String) -> String {
            String(format: "T7 %@: n=%d p50 %.1f ms, p95 %.1f ms, max %.1f ms; frame %d–%d B", name, latencies.count,
                   percentile(0.5) * 1000, percentile(0.95) * 1000, (latencies.max() ?? 0) * 1000,
                   bytes.min() ?? 0, bytes.max() ?? 0)
        }
    }

    /// `rounds` turns flipping one chat working ↔ idle; `change` makes it happen on the Mac (publishes the snapshot it
    /// is given, one way or another). Times each from the change to the phone's state showing it.
    private func bench(_ phone: LiveTestClient, _ st: inout LiveState, rounds: Int, gap: Duration = .zero,
                       change: (Snapshot) throws -> Void) async throws -> Bench {
        var b = Bench()
        var snap = handler.snap
        let chat = snap.accounts[0].sessions[1].id
        for i in 0..<rounds {
            if gap > .zero { try await Task.sleep(for: gap) }
            let want: SessionStatus.Activity = i % 2 == 0 ? .idle : .working
            snap.accounts[0].sessions[1].activity = want
            snap.accounts[0].sessions[1].tail.lastAt = LiveFixture.t0.addingTimeInterval(Double(i))
            snap.at = LiveFixture.t0.addingTimeInterval(Double(i))   // whole seconds: the wire keeps dates to the ms
            let start = Date()
            try change(snap)
            while st.entities.chats[chat]?.activity != want {
                let (f, n) = try await phone.next(timeout: 3)
                guard case .applied = st.apply(f) else { XCTFail("frame didn't apply: \(f)"); return b }
                if st.entities.chats[chat]?.activity == want {
                    b.latencies.append(Date().timeIntervalSince(start))
                    b.bytes.append(n)
                }
            }
        }
        handler.snap = snap
        return b
    }

    /// Reads on until the phone is at the Mac's head (a deferred tail patch may still be on its way).
    private func drain(_ phone: LiveTestClient, _ st: inout LiveState) async throws {
        try await Task.sleep(for: .milliseconds(50))   // the last change is on the server's queue
        let head: UInt64 = await withCheckedContinuation { c in server.liveMark { _, seq in c.resume(returning: seq) } }
        let end = Date().addingTimeInterval(3)
        while st.seq < head, Date() < end {
            _ = st.apply(try await phone.next(timeout: 3).0)
        }
    }

    private func hello(_ phone: LiveTestClient) async throws -> LiveState {
        try await phone.send(.hello(LiveHello(caps: LiveCaps.all, hb: 10)))
        var st = LiveState()
        let (first, _) = try await phone.next(timeout: 6)
        guard case .snap = first, case .reset = st.apply(first) else { throw URLError(.cannotParseResponse) }
        return st
    }

    func testLatencyDirect() async throws {
        let token = try await pair()
        handler.snap = LiveFixture.snapshot()
        server.publish(snapshot: handler.snap)
        let phone = LiveTestClient(port: port, token: token)
        defer { phone.close() }
        var st = try await hello(phone)
        _ = try await bench(phone, &st, rounds: 4) { server.publish(snapshot: $0) }   // warm up
        let b = try await bench(phone, &st, rounds: 60) { server.publish(snapshot: $0) }
        print(b.report("loopback, publish → applied"))
        XCTAssertLessThan(b.percentile(0.95), 0.150)
        XCTAssertLessThan(b.bytes.max() ?? .max, 1500)
        try await drain(phone, &st)
        XCTAssertEqual(st.entities, server.hub.published)
    }

    func testLatencyFromATranscriptWrite() async throws {
        let token = try await pair()
        handler.snap = LiveFixture.snapshot()
        server.publish(snapshot: handler.snap)
        let phone = LiveTestClient(port: port, token: token)
        defer { phone.close() }
        var st = try await hello(phone)

        // The Mac's own path: a transcript line lands → FSEvents → a poll → publish. The poll itself is the
        // snapshot handed over here (its cost is measured by PerformanceTests); this times the event and the wire.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("t7-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("chat.jsonl")
        FileManager.default.createFile(atPath: file.path, contents: Data())
        let next = NSLockedBox<Snapshot?>(nil)
        let server = self.server!
        let watcher = ChangeWatcher(queue: DispatchQueue(label: "t7.watch")) { _ in
            if let s = next.take() { server.publish(snapshot: s) }
        }
        watcher.watch(paths: [dir.path])
        defer { watcher.stop() }
        try await Task.sleep(for: .milliseconds(300))   // the stream is up
        // Changes a little apart, as turns are (a burst of writes is merged by the poll coalescer: ≤ 1 poll per 250 ms).
        let b = try await bench(phone, &st, rounds: 40, gap: .milliseconds(100)) { s in
            next.set(s)
            // As Claude Code writes a line (Node's appendFile: open, write, close).
            let h = try FileHandle(forWritingTo: file)
            h.seekToEndOfFile()
            h.write(Data(#"{"type":"assistant","message":{"content":"ok"}}"#.utf8 + [10]))
            try h.close()
        }
        print(b.report("loopback, transcript write → FSEvents → applied"))
        // FSEvents takes its 30 ms latency plus the daemon's own hiccups (p95 80–140 ms idle, more on a busy machine);
        // the poll's cost comes on top in the app. Bounds loose enough not to flake under a parallel build.
        XCTAssertLessThan(b.percentile(0.5), 0.100)
        XCTAssertLessThan(b.percentile(0.95), 0.500)
    }

    func testLatencyThroughARelay() async throws {
        let token = try await pair()
        handler.snap = LiveFixture.snapshot()
        server.publish(snapshot: handler.snap)

        let relay = try FakeRoomRelay()
        defer { relay.stop() }
        let idURL = FileManager.default.temporaryDirectory.appendingPathComponent("relay-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: idURL) }
        let identity = try RelayIdentity.loadOrCreate(at: idURL)
        let mac = try RelayConnector(url: relay.url, identity: identity, localPort: port)
        let up = expectation(description: "mac on the relay")
        mac.onStatus = { if $0 == .connected { up.fulfill() } }
        mac.start()
        await fulfillment(of: [up], timeout: 5)
        mac.onStatus = nil
        defer { mac.stop() }

        let session = URLSession(configuration: .ephemeral)
        let (socket, channel) = try await RelayStream.dial(try XCTUnwrap(identity.info(url: relay.url)), session: session, timeout: 5)
        let tunnel = try PhoneTunnel(socket: socket, channel: channel)
        defer { tunnel.stop() }
        let phone = LiveTestClient(port: tunnel.port, token: token)
        defer { phone.close() }
        let helloStart = Date()
        var st = try await hello(phone)
        print(String(format: "T7 relay: hello → snap applied in %.1f ms", Date().timeIntervalSince(helloStart) * 1000))

        _ = try await bench(phone, &st, rounds: 4) { server.publish(snapshot: $0) }
        let before = relay.macToPhoneBytes
        let b = try await bench(phone, &st, rounds: 60) { server.publish(snapshot: $0) }
        let perChange = (relay.macToPhoneBytes - before) / 60
        print(b.report("through a relay room, publish → applied") + "; \(perChange) B per change sealed on the relay")
        XCTAssertLessThan(b.percentile(0.95), 0.150)
        XCTAssertLessThan(b.bytes.max() ?? .max, 1500)
        XCTAssertLessThan(perChange, 1500, "WebSocket framing and sealing included")
        try await drain(phone, &st)
        XCTAssertEqual(st.entities, server.hub.published)
    }
}

/// A value shared with a callback on another queue.
final class NSLockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ v: T) { value = v }
    func set(_ v: T) { lock.withLock { value = v } }
    func take<U>() -> U? where T == U? { lock.withLock { let v = value; value = nil; return v } }
}
