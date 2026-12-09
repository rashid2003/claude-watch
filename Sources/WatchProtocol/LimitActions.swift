import Foundation

// What can be done about a chat that stopped on a usage limit, and when the composer can take text.
// Pure functions over the snapshot, so the iPhone and the Mac offer the same things.

/// One way out of a usage limit, in the order the UI lists them.
public enum LimitAction: String, Codable, Sendable, CaseIterable {
    /// Send "continue" now.
    case continueNow
    /// Copy the chat to another account that is under its limit and continue it there.
    case otherAccount
    /// Send "continue" by itself when the limit resets.
    case waitForReset
    /// Make the chat's retry-queue item due now (the Mac's retry engine sends and verifies it).
    case retryNow
    /// Bring the chat up where it runs on the Mac: its terminal, or its Claude window.
    case openOnMac
}

/// A "continue" the Mac sends by itself at `fireAt` (the limit's reset). One per chat.
public struct ScheduledContinue: Codable, Hashable, Sendable, Identifiable {
    public var chatId: String
    public var profileId: String
    public var title: String
    public var fireAt: Date
    public var createdAt: Date
    public var text: String
    /// Why the last attempt didn't go out (it stays listed until it does, or is cancelled).
    public var note: String?
    public var id: String { chatId }

    public init(chatId: String, profileId: String, title: String, fireAt: Date, createdAt: Date = Date(),
                text: String = LimitPolicy.continueText, note: String? = nil) {
        self.chatId = chatId; self.profileId = profileId; self.title = title; self.fireAt = fireAt
        self.createdAt = createdAt; self.text = text; self.note = note
    }
}

/// `POST /v1/chats/<id>/continue-elsewhere`: copy the chat to `toProfileId` (a terminal config dir of another
/// account) and continue it there. Nil `toProfileId` lets the Mac pick the account with the most room.
public struct ContinueElsewhereBody: Codable, Sendable {
    public var requestId: String
    public var toProfileId: String?
    public var text: String?
    public init(requestId: String = UUID().uuidString, toProfileId: String? = nil, text: String? = nil) {
        self.requestId = requestId; self.toProfileId = toProfileId; self.text = text
    }
}

/// `POST /v1/chats/<id>/schedule-continue`: send "continue" at `at`, or at the chat's limit reset when nil.
public struct ScheduleContinueBody: Codable, Sendable {
    public var requestId: String
    public var at: Date?
    public init(requestId: String = UUID().uuidString, at: Date? = nil) { self.requestId = requestId; self.at = at }
}

/// An account a limited chat can move to: one of its terminal (CLI config dir) profiles.
public struct ContinueTarget: Hashable, Sendable, Identifiable {
    public var profileId: String
    public var accountName: String
    /// The account's 5-hour usage, when known.
    public var fiveHour: Double?
    public var id: String { profileId }
    public init(profileId: String, accountName: String, fiveHour: Double?) {
        self.profileId = profileId; self.accountName = accountName; self.fiveHour = fiveHour
    }
}

public enum LimitPolicy {
    public static let continueText = "continue"
    /// How long after the reset the scheduled continue goes out, so the account reads as free by then.
    public static let resetGrace: TimeInterval = 30

    /// Stopped on a usage limit and not running again.
    public static func isStoppedOnLimit(_ s: SessionStatus) -> Bool {
        s.activity != .working && (s.tail.last == .rateLimited || (s.activity == .failed && s.tail.lastRateLimit != nil))
    }

    /// When the chat's limit resets: from the limit message, else its account's.
    public static func resetAt(_ s: SessionStatus, account: AccountStatus?) -> Date? {
        if let r = s.tail.lastRateLimit?.resetsAt { return r }
        guard let a = account else { return nil }
        if let u = a.limitedUntil { return u }
        return a.limitKind == .weekly ? a.weekly.resetsAt : a.fiveHour.resetsAt
    }

    /// Whether an account has room now: not limited, under 100% on both windows, and running or a terminal login.
    public static func hasRoom(_ a: AccountStatus, now: Date) -> Bool {
        if a.state == .limited, (a.limitedUntil ?? .distantFuture) > now { return false }
        return (a.fiveHour.percent ?? 0) < 100 && (a.weekly.percent ?? 0) < 100
    }

    /// Other accounts with room that have a terminal (CLI config dir) login to run the copy, most room first. Only on
    /// the chat's own Mac, when the phone merges several (`MacScope`).
    public static func continueTargets(for s: SessionStatus, in snap: Snapshot, now: Date = Date()) -> [ContinueTarget] {
        guard s.info.cliSessionId != nil else { return [] }   // nothing to copy yet
        let own = snap.account(forProfile: s.info.profileId)
        let mac = MacScope.mac(s.id)
        var out: [ContinueTarget] = []
        for a in snap.accounts where a.id != own?.id && !a.memberProfileIds.contains(s.info.profileId) {
            guard MacScope.mac(a.id) == mac else { continue }
            if let u = own?.accountUuid, let v = a.accountUuid, u == v { continue }
            guard hasRoom(a, now: now) else { continue }
            let terminal = ([a.profile.id] + a.memberProfileIds).first(where: Profile.isTerminalId)
            guard let pid = terminal else { continue }
            out.append(ContinueTarget(profileId: pid, accountName: a.profile.name, fiveHour: a.fiveHour.percent))
        }
        return out.sorted { ($0.fiveHour ?? 0, $0.accountName) < ($1.fiveHour ?? 0, $1.accountName) }
    }

    /// The chat's retry-queue item that "Retry now" can make due (waiting, or failed and allowed to start over).
    public static func retryItem(for s: SessionStatus, in snap: Snapshot) -> RetryItem? {
        snap.queue.last { $0.sessionId == s.id && ($0.status == .waiting || $0.status == .failed) }
    }

    /// What the UI offers for a chat stopped on a limit; empty when it isn't stopped on one.
    /// `scheduled` is the chat's pending scheduled continue: while there is one, "wait" is shown as its countdown.
    public static func actions(for s: SessionStatus, in snap: Snapshot, now: Date = Date()) -> [LimitAction] {
        guard isStoppedOnLimit(s) else { return [] }
        var out: [LimitAction] = [.continueNow]
        if !continueTargets(for: s, in: snap, now: now).isEmpty { out.append(.otherAccount) }
        if snap.scheduled(forChat: s.id) != nil || (resetAt(s, account: snap.account(forProfile: s.info.profileId)).map { $0 > now } ?? false) {
            out.append(.waitForReset)
        }
        if retryItem(for: s, in: snap) != nil { out.append(.retryNow) }
        out.append(.openOnMac)
        return out
    }
}

/// Whether the reply box can take text for a chat, and if not, the one line shown in its place.
public enum ComposerPolicy {
    public enum Block: String, Codable, Sendable, Equatable {
        /// The chat isn't in the Mac's list (any more).
        case unknownChat
        /// A permission, question or plan prompt waits: the prompt card is the way to answer.
        case prompt
        /// Waiting on a prompt the phone can't see (only on the Mac).
        case waitingOnMac
        /// Stopped on a usage limit: the limit actions replace the composer.
        case limitHit
        /// Nothing can deliver text to it: a terminal chat that isn't open and has no CLI session to resume.
        case unreachable
        /// A terminal session (command run) from the phone that has ended: nothing reads input any more.
        case commandEnded

        public var reason: String {
            switch self {
            case .unknownChat: "This chat isn't listed on the Mac any more"
            case .prompt: "Answer the prompt above to go on"
            case .waitingOnMac: "Claude is waiting on you on the Mac"
            case .limitHit: "Stopped on a usage limit: pick a way to go on above"
            case .unreachable: "Can't send to this chat from here: open it on the Mac"
            case .commandEnded: "This terminal session has ended"
            }
        }
    }

    /// Nil when typing can work; otherwise why not. `prompts` are the chat's pending prompts.
    public static func block(chat s: SessionStatus?, prompts: [PendingPrompt]) -> Block? {
        guard let s else { return .unknownChat }
        if prompts.contains(where: { $0.chatId == s.id }) { return .prompt }
        if LimitPolicy.isStoppedOnLimit(s) { return .limitHit }
        if s.activity == .waiting || s.info.hasPendingPermission { return .waitingOnMac }
        if s.info.isCommand == true { return s.info.openInTerminal == true ? nil : .commandEnded }
        if s.info.isTerminalChat, s.info.openInTerminal != true, s.info.cliSessionId == nil { return .unreachable }
        return nil
    }

    public static func canType(chat: SessionStatus?, prompts: [PendingPrompt]) -> Bool {
        block(chat: chat, prompts: prompts) == nil
    }
}
