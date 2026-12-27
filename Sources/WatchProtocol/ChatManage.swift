import Foundation

// Managing a chat from the phone: rename, archive, delete, end. Each kind of chat offers only what its own agent
// supports, done the agent's own way:
// - Claude desktop chats: rename, archive (and unarchive), delete. In the running window through the app's own UI;
//   with the window closed, in the app's own storage (the record's `title` / `isArchived`, `archived-sessions.idx`,
//   a `deleted_` tombstone). Deleted records and transcripts are kept in a backup folder on the Mac.
// - Terminal `claude` chats: rename only (what `/rename` writes); the CLI has no archive or delete.
// - Terminal sessions the phone opened (`CommandRuns`): end the session; remove an ended one from the list.

/// One thing the phone can do to a chat (besides open / stop, which every chat has).
public enum ChatAction: String, Codable, CaseIterable, Sendable {
    case rename, archive, unarchive, delete
    /// A terminal session: end its shell (as closing its window would).
    case end
    /// An ended terminal session: drop it from the list (its recorded output goes too).
    case remove

    /// Lowercase label for buttons ("rename", "end session", ...).
    public var label: String {
        switch self {
        case .rename: "rename"
        case .archive: "archive"
        case .unarchive: "unarchive"
        case .delete: "delete"
        case .end: "end session"
        case .remove: "remove"
        }
    }

    /// Past tense for results ("Archived", ...).
    public var done: String {
        switch self {
        case .rename: "Renamed"
        case .archive: "Archived"
        case .unarchive: "Unarchived"
        case .delete: "Deleted"
        case .end: "Ended"
        case .remove: "Removed"
        }
    }

    /// Takes the chat off the list once done.
    public var removesChat: Bool { self == .archive || self == .delete || self == .remove }
}

/// What a kind of chat supports, and why the rest isn't offered. Shared by the Mac (which sets
/// `SessionInfo.actions`) and the phone (which explains what isn't there).
public enum ChatActions {
    /// Longest title the Mac accepts.
    public static let maxTitle = 200

    /// The actions this chat's agent supports, in menu order.
    public static func supported(_ info: SessionInfo) -> [ChatAction] {
        if info.isCommand == true { return info.openInTerminal == true ? [.end] : [.remove] }
        if info.isTerminalChat {
            if info.isArchived { return [.unarchive, .delete] }
            return info.openInTerminal == true ? [.rename, .archive, .end] : [.rename, .archive, .delete]
        }
        return info.isArchived ? [.rename, .unarchive, .delete] : [.rename, .archive, .delete]
    }

    /// Why `action` isn't offered for this chat; nil when it is.
    public static func unsupportedReason(_ action: ChatAction, _ info: SessionInfo) -> String? {
        if supported(info).contains(action) { return nil }
        if info.isCommand == true {
            switch action {
            case .end: return "the session has already ended"
            case .remove: return "end the session first"
            default: return "a terminal session can only be ended or removed"
            }
        }
        if info.isTerminalChat {
            switch action {
            case .archive: return "already archived"
            case .unarchive: return "not archived"
            case .delete: return "it's open in a terminal. End the session first"
            case .end: return "claude isn't running in a terminal for it"
            default: return "only for terminal sessions"
            }
        }
        switch action {
        case .archive: return "already archived"
        case .unarchive: return "not archived"
        default: return "only for terminal sessions"
        }
    }

    /// A title as the Mac will store it: one line, trimmed, at most `maxTitle` characters; nil when empty.
    public static func cleanTitle(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let one = raw.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !one.isEmpty else { return nil }
        return String(one.prefix(maxTitle))
    }
}

/// A change to a desktop chat waiting for its Claude window to close (a running window rewrites its own
/// storage, so the change can't be written under it), or one that finished. Same model as `PendingMove`:
/// it runs once the window is closed, or at once when the phone asks to restart the window.
public struct ChatEdit: Codable, Hashable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable { case pending, done, failed }
    public var id: String
    public var sessionId: String
    public var profileId: String
    /// The window's display name ("Claude 3").
    public var profileName: String
    /// "account/org" folder the record lives in.
    public var folder: String
    /// The chat's title when the change was asked for.
    public var title: String
    public var action: ChatAction
    /// The new title (rename).
    public var newTitle: String?
    public var createdAt: Date
    public var status: Status
    public var finishedAt: Date?
    /// Why it's waiting (the window's UI couldn't be used), or what happened.
    public var note: String?
    /// Delete: the folder the record and transcripts were moved to.
    public var backupDir: String?
    /// Delete: the transcripts to move along (found when it was asked for).
    public var transcripts: [String]?

    public init(id: String, sessionId: String, profileId: String, profileName: String, folder: String, title: String,
                action: ChatAction, newTitle: String? = nil, createdAt: Date, status: Status = .pending,
                finishedAt: Date? = nil, note: String? = nil, backupDir: String? = nil, transcripts: [String]? = nil) {
        self.id = id; self.sessionId = sessionId; self.profileId = profileId; self.profileName = profileName
        self.folder = folder; self.title = title; self.action = action; self.newTitle = newTitle
        self.createdAt = createdAt; self.status = status; self.finishedAt = finishedAt; self.note = note
        self.backupDir = backupDir; self.transcripts = transcripts
    }

    /// "archive waits for Claude 3 to close" / "rename to “x” waits for Claude 3 to close".
    public var waitingLine: String {
        let what = action == .rename ? "rename to “\(newTitle ?? "")”" : action.label
        return "\(what) waits for \(profileName) to close"
    }
}

/// A chat's waiting change as the phone shows it (`SessionInfo.pendingEdit`).
public struct ChatEditNote: Codable, Hashable, Sendable {
    /// The `ChatEdit` id: restart the window for it, or cancel it.
    public var id: String
    /// "archive waits for Claude 3 to close".
    public var text: String
    /// Why the window's own UI couldn't do it.
    public var why: String?
    public init(id: String, text: String, why: String? = nil) { self.id = id; self.text = text; self.why = why }
}

extension ChatEdit {
    public var phoneNote: ChatEditNote { ChatEditNote(id: id, text: waitingLine, why: note) }
}

extension SessionInfo {
    /// What the Mac lets the phone do to this chat (`actions`); empty from Macs without chat management.
    public var chatActions: [ChatAction] { (actions ?? []).compactMap(ChatAction.init(rawValue:)) }
}

/// `POST /v1/chats/<id>/manage`.
public struct ManageChatBody: Codable, Sendable {
    public var requestId: String
    public var action: ChatAction
    /// The new title (rename).
    public var title: String?
    public init(requestId: String = UUID().uuidString, action: ChatAction, title: String? = nil) {
        self.requestId = requestId; self.action = action; self.title = title
    }
}
