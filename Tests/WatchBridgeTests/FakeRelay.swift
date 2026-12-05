import Foundation
import Network

/// A stand-in for the relay's control endpoint on 127.0.0.1: a WebSocket server whose behaviour is set
/// per connection, to act out what a relay deploy does to the Mac's control socket.
final class FakeRelay: @unchecked Sendable {
    enum Mode: Sendable {
        /// Answer every `{"t":"ping"}` with `{"t":"pong"}`.
        case answer
        /// Never answer (a socket the relay side lost without closing: half-open).
        case silent
        /// Answer the first ping, then go silent.
        case answerOnceThenSilent
        /// Answer the first ping, then send a close frame.
        case answerOnceThenClose(UInt16, String)
        /// Answer the first ping, then drop the TCP connection without a close frame.
        case answerOnceThenDrop
        /// Close at the first ping, without answering.
        case close(UInt16, String)
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "fake.relay")
    private let modeFor: @Sendable (Int) -> Mode
    private var connections: [NWConnection] = []
    private var texts: [String] = []
    private(set) var port: UInt16 = 0

    var connectionCount: Int { queue.sync { connections.count } }
    /// Text frames other than pings, in the order they came (`{"t":"away",…}`).
    var received: [String] { queue.sync { texts } }

    init(modeFor: @escaping @Sendable (Int) -> Mode) throws {
        self.modeFor = modeFor
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        let params = NWParameters.tcp
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        listener = try NWListener(using: params, on: .any)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { [weak self] c in self?.accept(c) }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, let p = listener.port?.rawValue else {
            throw NSError(domain: "FakeRelay", code: 1)
        }
        port = p
    }

    var url: String { "ws://127.0.0.1:\(port)" }

    func stop() {
        queue.sync {
            connections.forEach { $0.cancel() }
            listener.cancel()
        }
    }

    private func accept(_ c: NWConnection) {
        let mode = modeFor(connections.count)
        connections.append(c)
        c.start(queue: queue)
        receive(c, mode, pings: 0)
    }

    private func receive(_ c: NWConnection, _ mode: Mode, pings: Int) {
        c.receiveMessage { [weak self] data, _, _, error in
            guard let self, error == nil else { return }
            var pings = pings
            if let data, !data.isEmpty, String(decoding: data, as: UTF8.self) != #"{"t":"ping"}"# {
                texts.append(String(decoding: data, as: UTF8.self))
            }
            if let data, String(decoding: data, as: UTF8.self) == #"{"t":"ping"}"# {
                pings += 1
                switch mode {
                case .answer: send(c, #"{"t":"pong"}"#)
                case .silent: break
                case .answerOnceThenSilent: if pings == 1 { send(c, #"{"t":"pong"}"#) }
                case .answerOnceThenClose(let code, let why):
                    send(c, #"{"t":"pong"}"#)
                    queue.asyncAfter(deadline: .now() + 0.1) { self.close(c, code, why) }
                    return
                case .answerOnceThenDrop:
                    send(c, #"{"t":"pong"}"#)
                    queue.asyncAfter(deadline: .now() + 0.1) { c.forceCancel() }
                    return
                case .close(let code, let why):
                    close(c, code, why)
                    return
                }
            }
            receive(c, mode, pings: pings)
        }
    }

    private func send(_ c: NWConnection, _ text: String) {
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let ctx = NWConnection.ContentContext(identifier: "text", metadata: [meta])
        c.send(content: Data(text.utf8), contentContext: ctx, isComplete: true, completion: .idempotent)
    }

    private func close(_ c: NWConnection, _ code: UInt16, _ why: String) {
        let meta = NWProtocolWebSocket.Metadata(opcode: .close)
        meta.closeCode = code >= 4000 ? .privateCode(code) : (NWProtocolWebSocket.CloseCode.Defined(rawValue: code).map { .protocolCode($0) } ?? .applicationCode(code))
        let ctx = NWConnection.ContentContext(identifier: "close", metadata: [meta])
        c.send(content: Data(why.utf8), contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
    }
}
