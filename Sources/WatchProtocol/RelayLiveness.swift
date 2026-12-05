import Foundation

/// Waits between reconnect attempts: doubling from `base` up to `cap`, each shortened by a random
/// share of up to `jitter`, so the Mac and every phone don't all dial the relay at the same instant
/// after a relay deploy drops them together.
public struct ReconnectBackoff: Sendable, Equatable {
    public var base: TimeInterval
    public var cap: TimeInterval
    public var jitter: Double
    /// Attempts since the last `reset()`.
    public private(set) var attempt = 0

    public init(base: TimeInterval = 1, cap: TimeInterval = 60, jitter: Double = 0.5) {
        self.base = base; self.cap = cap; self.jitter = min(max(jitter, 0), 1)
    }

    /// The wait before the next attempt. `unit` (0..<1) picks where in the jitter range it lands.
    public mutating func next(unit: Double = .random(in: 0..<1)) -> TimeInterval {
        attempt += 1
        let ceiling = min(cap, base * pow(2, Double(min(attempt - 1, 32))))
        return ceiling * (1 - jitter * min(max(unit, 0), 1))
    }

    /// Back to the shortest wait, once a connection has worked.
    public mutating func reset() { attempt = 0 }
}

/// The watchdog for a long-lived relay socket. A socket can die without anyone being told: the
/// upgrade never answered, or the relay side gone while the TCP connection still looks open (what a
/// relay deploy can leave behind). Neither ever fails a `receive()`, so liveness is judged by what
/// was heard: call `tick` every few seconds; it says when to ping and when to give up on the socket.
public struct RelayLiveness: Sendable, Equatable {
    public enum Action: Sendable, Equatable {
        case wait
        case ping
        /// Tear the socket down and reconnect; the string says why.
        case reconnect(String)
    }

    public var pingEvery: TimeInterval
    /// How long a new socket may take to say anything (the relay answers the first ping at once).
    public var connectTimeout: TimeInterval
    /// How long an open socket may stay silent: a few missed pongs.
    public var silenceTimeout: TimeInterval
    private var openedAt: Date
    private var lastHeard: Date?
    private var lastPing: Date

    public init(pingEvery: TimeInterval = 20, connectTimeout: TimeInterval = 15, silenceTimeout: TimeInterval = 50,
                now: Date = Date()) {
        self.pingEvery = pingEvery; self.connectTimeout = connectTimeout; self.silenceTimeout = silenceTimeout
        openedAt = now; lastPing = now
    }

    /// A new socket was opened and its first ping sent.
    public mutating func opened(at now: Date) {
        openedAt = now; lastPing = now; lastHeard = nil
    }

    /// Anything arrived on the socket.
    public mutating func heard(at now: Date) { lastHeard = now }

    public var hasHeard: Bool { lastHeard != nil }

    public mutating func tick(now: Date) -> Action {
        if let lastHeard {
            if now.timeIntervalSince(lastHeard) >= silenceTimeout {
                return .reconnect("No answer from the relay for \(Int(silenceTimeout.rounded())) s.")
            }
        } else if now.timeIntervalSince(openedAt) >= connectTimeout {
            return .reconnect("The relay didn't answer within \(Int(connectTimeout.rounded())) s.")
        }
        if now.timeIntervalSince(lastPing) >= pingEvery {
            lastPing = now
            return .ping
        }
        return .wait
    }
}
