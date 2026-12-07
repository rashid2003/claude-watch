import Foundation
import WatchProtocol

/// "Continue at reset" requests, kept on disk until they go out or are cancelled. One per chat.
public final class ContinueSchedule: @unchecked Sendable {
    private let url: URL?
    private let lock = NSLock()
    private var items: [ScheduledContinue]

    /// `url` nil keeps the schedule in memory only (tests).
    public init(url: URL?) {
        self.url = url
        items = url.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? WireCoder.decoder.decode([ScheduledContinue].self, from: $0) } ?? []
    }

    public var all: [ScheduledContinue] { lock.withLock { items.sorted { $0.fireAt < $1.fireAt } } }

    public func item(chatId: String) -> ScheduledContinue? { lock.withLock { items.first { $0.chatId == chatId } } }

    /// Adds or replaces the chat's scheduled continue.
    public func set(_ c: ScheduledContinue) {
        mutate { list in
            list.removeAll { $0.chatId == c.chatId }
            list.append(c)
        }
    }

    /// Removes the chat's scheduled continue. False when there was none.
    @discardableResult
    public func cancel(chatId: String) -> Bool {
        var found = false
        mutate { list in
            found = list.contains { $0.chatId == chatId }
            list.removeAll { $0.chatId == chatId }
        }
        return found
    }

    /// Takes every item due at `now` (they leave the schedule; `postpone` puts one back).
    public func takeDue(now: Date) -> [ScheduledContinue] {
        var due: [ScheduledContinue] = []
        mutate { list in
            due = list.filter { $0.fireAt <= now }
            list.removeAll { $0.fireAt <= now }
        }
        return due
    }

    /// Puts an item back for later, with why it didn't go out now.
    public func postpone(_ c: ScheduledContinue, to at: Date, note: String?) {
        var c = c
        c.fireAt = at
        c.note = note
        mutate { list in
            guard !list.contains(where: { $0.chatId == c.chatId }) else { return }   // replaced meanwhile
            list.append(c)
        }
    }

    /// What to do with a due item: send it, hold it until the account's limit is over, or drop it because the
    /// chat moved on by itself (continued by hand or by the retry engine) or isn't listed any more.
    public enum Decision: Equatable, Sendable {
        case send
        case postpone(Date)
        case drop(String)
    }

    public static func decide(_ c: ScheduledContinue, session: SessionStatus?, account: AccountStatus?, now: Date) -> Decision {
        guard let s = session else { return .drop("The chat isn't listed any more") }
        guard LimitPolicy.isStoppedOnLimit(s) else { return .drop("The chat already went on") }
        if let a = account, a.state == .limited {
            guard let until = a.limitedUntil else { return .postpone(now.addingTimeInterval(600)) }   // no reset time: look again later
            if until > now { return .postpone(until.addingTimeInterval(LimitPolicy.resetGrace)) }
        }
        return .send
    }

    private func mutate(_ f: (inout [ScheduledContinue]) -> Void) {
        lock.withLock {
            f(&items)
            guard let url, let data = try? WireCoder.encoder.encode(items) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }
}
