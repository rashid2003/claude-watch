import Foundation

/// A reading that is costly to take, re-taken at most every `every` seconds (and again after `invalidate`).
struct Throttled<T> {
    let every: TimeInterval
    private(set) var value: T?
    private var at: Date = .distantPast

    init(every: TimeInterval) { self.every = every }

    mutating func get(now: Date = Date(), _ read: () -> T) -> T {
        if let value, now.timeIntervalSince(at) < every, now >= at { return value }
        let v = read()
        value = v
        at = now
        return v
    }

    mutating func invalidate() { at = .distantPast }
}
