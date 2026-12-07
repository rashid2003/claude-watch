import Foundation

/// The one order every list of accounts uses, on the Mac and the iPhone: running accounts first, the most
/// recently active on top; then the ones not running, again by recent activity; accounts idle for longer than
/// `idleAfter` (or never seen active) last. Ties keep the order they came in.
public enum ProfileOrder {
    public static let idleAfter: TimeInterval = 30 * 86400

    /// The last chat activity on the account: `lastActiveAt` from the Mac, or (from Macs without it) its
    /// newest listed chat.
    public static func lastActive(_ a: AccountStatus) -> Date? {
        a.lastActiveAt ?? a.sessions.map(\.info.lastActivityAt).max()
    }

    /// 0 running, 1 not running but active within `idleAfter`, 2 idle longer (or never active).
    public static func tier(_ a: AccountStatus, now: Date) -> Int {
        if a.running || a.state == .working { return 0 }
        guard let at = lastActive(a), now.timeIntervalSince(at) <= idleAfter else { return 2 }
        return 1
    }

    public static func sorted(_ accounts: [AccountStatus], now: Date) -> [AccountStatus] {
        accounts.enumerated().map { (i: $0.offset, a: $0.element, tier: tier($0.element, now: now),
                                     at: lastActive($0.element) ?? .distantPast) }
            .sorted { x, y in
                if x.tier != y.tier { return x.tier < y.tier }
                if x.at != y.at { return x.at > y.at }
                return x.i < y.i
            }
            .map(\.a)
    }

    /// Orders anything that belongs to a profile (profiles, chat locations) like the accounts it belongs to.
    /// Items of profiles in no account keep their order, after the rest.
    public static func sorted<T>(_ items: [T], profileId: (T) -> String, like accounts: [AccountStatus]) -> [T] {
        var rank: [String: Int] = [:]
        for (i, a) in accounts.enumerated() {
            for id in [a.id] + a.memberProfileIds where rank[id] == nil { rank[id] = i }
        }
        return items.enumerated()
            .sorted { x, y in
                let rx = rank[profileId(x.element)] ?? Int.max, ry = rank[profileId(y.element)] ?? Int.max
                return rx != ry ? rx < ry : x.offset < y.offset
            }
            .map(\.element)
    }
}

/// An account the user hid from Session Watch. Its data stays where it is; only the lists leave it out.
public struct HiddenAccount: Codable, Hashable, Sendable, Identifiable {
    /// `AccountStatus.hideKey`: what config.json stores.
    public var id: String
    public var name: String
    public var lastActiveAt: Date?

    public init(id: String, name: String, lastActiveAt: Date? = nil) {
        self.id = id; self.name = name; self.lastActiveAt = lastActiveAt
    }
}

extension AccountStatus {
    /// What hiding stores: the signed-in account ("account/org"), so every window and CLI dir signed into
    /// it hides together; "profile:<id>" for a profile whose account isn't known.
    public var hideKey: String { accountUuid ?? "profile:" + profile.id }
}

extension Snapshot {
    /// The profiles (account ids and members) of the accounts whose `hideKey` is in `keys`.
    public static func hiddenProfileIds(_ accounts: [AccountStatus], keys: Set<String>) -> Set<String> {
        Set(accounts.filter { keys.contains($0.hideKey) }.flatMap { $0.memberProfileIds + [$0.id] })
    }

    /// The snapshot without the accounts whose `hideKey` is in `keys`: they move to `hiddenAccounts`, and their
    /// profiles, chat locations, prompts and retry items leave the other lists too.
    public func hiding(_ keys: Set<String>) -> Snapshot {
        guard !keys.isEmpty else { return self }
        let gone = Self.hiddenProfileIds(accounts, keys: keys)
        var s = self
        s.hiddenAccounts += accounts.filter { keys.contains($0.hideKey) }
            .map { HiddenAccount(id: $0.hideKey, name: $0.profile.name, lastActiveAt: ProfileOrder.lastActive($0)) }
        s.accounts.removeAll { keys.contains($0.hideKey) }
        s.profiles.removeAll { gone.contains($0.id) }
        s.locations.removeAll { gone.contains($0.profileId) }
        s.prompts.removeAll { gone.contains($0.profileId) }
        s.queue.removeAll { gone.contains($0.profileId) }
        return s
    }

    /// Accounts, profiles and chat locations in `ProfileOrder`.
    public func ordered(now: Date? = nil) -> Snapshot {
        var s = self
        s.accounts = ProfileOrder.sorted(accounts, now: now ?? at)
        s.profiles = ProfileOrder.sorted(profiles, profileId: \.id, like: s.accounts)
        s.locations = ProfileOrder.sorted(locations, profileId: \.profileId, like: s.accounts)
        return s
    }
}
