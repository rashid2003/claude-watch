import Foundation

/// Passes values on at most once per `interval`, keeping the latest: the first value goes at once (leading edge),
/// later ones within the interval are merged into one trailing call when it ends. Nothing is dropped, so the last
/// value always arrives (the Live Activity used to drop changes for 20 s, design doc 6).
@MainActor
final class TrailingCoalescer<Value> {
    let interval: TimeInterval
    private let fire: (Value) -> Void
    private var lastFire: Date?
    private var pending: Value?
    private var timer: Task<Void, Never>?

    init(interval: TimeInterval, fire: @escaping (Value) -> Void) {
        self.interval = interval
        self.fire = fire
    }

    /// A value is waiting for the trailing call.
    var isPending: Bool { pending != nil }

    func submit(_ value: Value, now: Date = Date()) {
        if let last = lastFire, now.timeIntervalSince(last) < interval {
            pending = value
            guard timer == nil else { return }
            let wait = interval - now.timeIntervalSince(last)
            timer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(0, wait)))
                guard !Task.isCancelled else { return }
                self?.flush()
            }
        } else {
            timer?.cancel()
            timer = nil
            pending = nil
            lastFire = now
            fire(value)
        }
    }

    /// Sends the waiting value now (if any).
    func flush() {
        timer?.cancel()
        timer = nil
        guard let v = pending else { return }
        pending = nil
        lastFire = Date()
        fire(v)
    }

    /// Forgets the waiting value and the last call: the next value goes at once.
    func reset() {
        timer?.cancel()
        timer = nil
        pending = nil
        lastFire = nil
    }
}
