import Foundation
#if canImport(WatchProtocol)
import WatchProtocol
#endif

// The transport-independent half of the phone's `/v1/live` client (design doc 4.3–4.7): the socket abstraction, the
// hello → first frame handshake, heartbeat timing, route order and the race between routes. No URLSession, UIKit or
// Network here, so `iOS/Tests/run-live-tests.sh` runs it on macOS against a fake socket. `LiveSocket` is the real
// socket, `MacLink` drives it.

/// One `/v1/live` connection, as `MacLink` sees it.
protocol LiveTransport: AnyObject, Sendable {
    func send(_ frame: LiveFrame) async throws
    /// The next frame from the Mac (frames this build can't decode are skipped).
    func receive() async throws -> LiveFrame
    func close()
    /// "closed 1001 · reason" once the server closed it, for the connection log.
    var closeInfo: String? { get }
    /// Bytes of the last message received (compressed size for binary frames), for the connection log.
    var lastBytes: Int { get }
}

enum LiveError: LocalizedError, Equatable {
    /// `/v1/live` answered 404: a Mac older than protocol 5. Use `/v1/stream` + REST.
    case notSupported
    /// No first frame within the handshake timeout.
    case timeout
    /// The socket closed (or was closed by the liveness check).
    case closed(String?)

    var errorDescription: String? {
        switch self {
        case .notSupported: "The Mac doesn't speak protocol 5 yet."
        case .timeout: "The Mac didn't answer in time."
        case .closed(let why): why ?? "The connection closed."
        }
    }
}

enum LiveHandshake {
    /// Sends `hello` and waits for the Mac's first frame (a `snap` or a `resume`, normally). Closes the socket and
    /// throws `LiveError.timeout` when nothing comes in `timeout`.
    static func run(_ t: LiveTransport, hello: LiveHello, timeout: Duration) async throws -> LiveFrame {
        try await withThrowingTaskGroup(of: LiveFrame?.self) { group in
            group.addTask {
                try await t.send(.hello(hello))
                return try await t.receive()
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                return nil
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw LiveError.timeout }
            guard let frame = first else {
                t.close()
                throw LiveError.timeout
            }
            return frame
        }
    }
}

/// When to send a heartbeat and when to give up on a silent socket (design doc 4.7): `hb` every `period` (10 s
/// direct, 25 s relay); two periods without hearing anything → reconnect.
struct LiveHeartbeat: Sendable {
    let period: TimeInterval

    static let direct = LiveHeartbeat(period: 10)
    static let relay = LiveHeartbeat(period: 25)
    /// How long the foreground check waits for the Mac's answer.
    static let probeTimeout: TimeInterval = 2

    enum Action: Equatable { case wait, send, dead }

    /// Called every `period`. `lastHeard`: the last frame from the Mac.
    func action(now: Date, lastHeard: Date) -> Action {
        now.timeIntervalSince(lastHeard) > 2 * period + 1 ? .dead : .send
    }

    var seconds: Int { Int(period) }
}

/// The order to try a Mac's routes in (design doc 4.7): the user's setting first; on Wi-Fi (or wired) the direct
/// hosts lead, on cellular the relay does.
enum LiveRoutes {
    enum Mode: Sendable { case relayOnly, auto, directOnly }
    enum Network: Sendable, Equatable { case wifi, wired, cellular, other, none }

    static func order<C>(direct: [C], relay: C?, mode: Mode, network: Network) -> [C] {
        guard let relay else { return direct }
        switch mode {
        case .relayOnly: return [relay]
        case .directOnly: return direct
        case .auto:
            switch network {
            case .wifi, .wired: return direct + [relay]
            case .cellular, .other, .none: return [relay] + direct
            }
        }
    }

    /// Gap between starting one route and the next (happy eyeballs).
    static let stagger: Duration = .milliseconds(250)
}

/// Starts `attempt` for each item, the next one `stagger` after the previous, and returns the first that succeeds;
/// the others are cancelled, and any that still succeed are handed to `discard`. An error for which `fatal` says
/// true ends the race at once (a 401, a 404). With every attempt failed, the last error is thrown.
enum Race {
    static func first<C: Sendable, R: Sendable>(
        _ items: [C], stagger: Duration,
        fatal: @escaping @Sendable (Error) -> Bool = { _ in false },
        discard: @escaping @Sendable (R) -> Void = { _ in },
        onFailure: @escaping @Sendable (C, Error) -> Void = { _, _ in },
        attempt: @escaping @Sendable (C) async throws -> R
    ) async throws -> (C, R) {
        guard !items.isEmpty else { throw LiveError.closed("No route to try.") }
        return try await withThrowingTaskGroup(of: (C, R).self) { group in
            for (i, item) in items.enumerated() {
                group.addTask {
                    if i > 0 { try await Task.sleep(for: stagger * i) }
                    do { return (item, try await attempt(item)) } catch {
                        if !(error is CancellationError), !fatal(error) { onFailure(item, error) }
                        throw error
                    }
                }
            }
            var lastError: Error = LiveError.closed("No route answered.")
            var winner: (C, R)?
            while true {
                do {
                    guard let r = try await group.next() else { break }
                    if winner == nil {
                        winner = r
                        group.cancelAll()
                    } else {
                        discard(r.1)   // answered after the winner: not needed
                    }
                } catch {
                    if winner == nil, fatal(error) { group.cancelAll(); throw error }
                    if !(error is CancellationError) { lastError = error }
                }
            }
            if let winner { return winner }
            throw lastError
        }
    }
}

/// Describes a received frame for the connection log, or nil for ones not worth a line.
enum LiveLogLine {
    static func describe(_ frame: LiveFrame, bytes: Int) -> String? {
        switch frame {
        case .snap(let s):
            return "snap · seq \(s.seq) · \(s.state.chats.count) chats · \(kb(bytes))"
        case .resume(let r):
            return r.to >= r.from ? "resume · \(r.to - r.from + 1) change\(r.to == r.from ? "" : "s") (seq \(r.from)–\(r.to))"
                : "resume · up to date (seq \(r.to))"
        default:
            return nil
        }
    }

    static func kb(_ bytes: Int) -> String {
        bytes < 1024 ? "\(bytes) B" : String(format: "%.1f KB", Double(bytes) / 1024)
    }
}
