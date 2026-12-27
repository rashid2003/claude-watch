import Foundation
import WatchProtocol

/// Runs a chat action from the phone the way the chat's own agent does it (`ChatActions`), and says what happened,
/// why, and what to do next. Desktop chats: in the running window's own UI; with the window closed, in the app's own
/// storage. When the window's UI can't be used (screen locked, no Accessibility, the window busy, the sidebar not as
/// expected) the change waits for the window to close, and the phone can restart the window to run it now.
public struct ChatManager {
    public struct Outcome: Equatable, Sendable {
        public var ok: Bool
        public var message: String
        /// The change now waiting for its window to close.
        public var queued: ChatEdit?
        public init(ok: Bool, message: String, queued: ChatEdit? = nil) { self.ok = ok; self.message = message; self.queued = queued }
        static func fail(_ m: String) -> Outcome { Outcome(ok: false, message: m) }
    }

    public var edits: ChatEditStore
    /// The desktop profiles (windows) on the Mac.
    public var profiles: () -> [Profile]
    /// The profile's Claude window is running.
    public var isRunning: (Profile) -> Bool
    /// The chat's transcripts: every copy for a desktop chat (current and earlier CLI sessions), the main one for a
    /// terminal chat.
    public var transcripts: (SessionInfo) -> [URL]
    /// Does the change in the running window's UI; `verify` reads the app's storage.
    public var window: (_ action: ChatAction, _ title: String?, _ chat: SessionInfo, _ profile: Profile,
                        _ verify: @escaping () -> Bool) -> Result<String, RetryError>
    public var commandDir: URL
    public var archive: TerminalArchive
    public var now: () -> Date

    public init(edits: ChatEditStore, profiles: @escaping () -> [Profile], isRunning: @escaping (Profile) -> Bool,
                transcripts: @escaping (SessionInfo) -> [URL],
                window: @escaping (ChatAction, String?, SessionInfo, Profile, @escaping () -> Bool) -> Result<String, RetryError>,
                commandDir: URL = Paths.commandRuns, archive: TerminalArchive, now: @escaping () -> Date = Date.init) {
        self.edits = edits; self.profiles = profiles; self.isRunning = isRunning; self.transcripts = transcripts
        self.window = window; self.commandDir = commandDir; self.archive = archive; self.now = now
    }

    /// `chat`: the chat as the Mac lists it; nil for one it doesn't list (an archived chat being unarchived), which
    /// is then looked up by id.
    public func perform(_ action: ChatAction, chatId: String, chat: SessionInfo?, title: String?) -> Outcome {
        if CommandRuns.isId(chatId) { return command(action, id: chatId) }
        guard let info = chat ?? archivedChat(chatId) else { return .fail("That chat isn't on the Mac any more") }
        if let why = ChatActions.unsupportedReason(action, info) { return .fail("Can't \(action.label) this chat: \(why)") }
        if action == .rename, ChatActions.cleanTitle(title) == nil { return .fail("Give the chat a name") }
        if info.isTerminalChat {
            switch action {
            case .rename: return renameTerminal(info, title: ChatActions.cleanTitle(title)!)
            case .archive, .unarchive: return archiveTerminal(info, action == .archive)
            case .delete: return deleteTerminal(info)
            case .end, .remove: return .fail("Can't \(action.label) this chat here")   // the bridge ends the process
            }
        }
        return desktop(action, info, title: ChatActions.cleanTitle(title))
    }

    // MARK: Terminal sessions the phone opened

    func command(_ action: ChatAction, id: String) -> Outcome {
        let r: Result<String, RetryError>
        switch action {
        case .end: r = CommandRuns.end(id: id, dir: commandDir)
        case .remove: r = CommandRuns.remove(id: id, dir: commandDir)
        default: return .fail("A terminal session can only be ended or removed")
        }
        switch r {
        case .success(let m): return Outcome(ok: true, message: m)
        case .failure(let e): return .fail(e.message)
        }
    }

    // MARK: Terminal claude chats

    func renameTerminal(_ info: SessionInfo, title: String) -> Outcome {
        guard let url = transcripts(info).first else {
            return .fail("Couldn't rename it: its transcript isn't on the Mac any more")
        }
        do {
            try ChatEditor.renameTranscript(url, sessionId: info.cliSessionId ?? info.id, title: title)
        } catch {
            return .fail("Couldn't rename it: \((error as? ChatEditError)?.description ?? error.localizedDescription)")
        }
        let open = info.openInTerminal == true ? ". The open terminal shows the new name once the chat is resumed" : ""
        return Outcome(ok: true, message: "Renamed to “\(title)”" + open)
    }

    func archiveTerminal(_ info: SessionInfo, _ on: Bool) -> Outcome {
        do { try archive.set(on, info.id, now: now()) } catch {
            return .fail("Couldn't save it: \(error.localizedDescription)")
        }
        return Outcome(ok: true, message: on ? "Archived “\(info.title)”. It comes back when you use it again" : "Unarchived “\(info.title)”. It's back in the list")
    }

    func deleteTerminal(_ info: SessionInfo) -> Outcome {
        let files = transcripts(info)
        guard !files.isEmpty else { return .fail("Couldn't delete it: its transcript isn't on the Mac any more") }
        do {
            let backup = try ChatEditor.deleteTerminalChat(id: info.id, title: info.title, transcripts: files, backups: edits.backups, now: now())
            try? archive.set(true, info.id, now: now())   // off the list at once, before the folders are read again
            return Outcome(ok: true, message: "Deleted “\(info.title)”. A copy is kept on the Mac in \(backup.path)")
        } catch {
            return .fail("Couldn't delete “\(info.title)”: \((error as? ChatEditError)?.description ?? error.localizedDescription)")
        }
    }

    // MARK: Desktop chats

    /// An archived (unlisted) desktop chat, from its record.
    func archivedChat(_ id: String) -> SessionInfo? {
        guard let (p, folder) = ChatEditor.locate(sessionId: id, profiles: profiles()) else { return nil }
        let url = ChatEditor.recordURL(sessionId: id, in: ChatEditor.folder(profile: p, folder: folder))
        var info = SessionIndex.parse(url: url, profileId: p.id, accountUuid: folder)
        info?.folder = folder
        if let rec = ChatEditor.record(sessionId: id, in: ChatEditor.folder(profile: p, folder: folder)),
           (rec["isArchived"] as? Bool) != true,
           SessionMover.readArchived(ChatEditor.folder(profile: p, folder: folder)).contains(id) {
            info?.isArchived = true
        }
        return info
    }

    func desktop(_ action: ChatAction, _ info: SessionInfo, title: String?) -> Outcome {
        guard let p = profiles().first(where: { $0.id == info.profileId }) else {
            return .fail("The chat's Claude window (\(info.profileId)) isn't set up on this Mac any more")
        }
        guard ChatEditor.validFolder(info.folder) else { return .fail("The Mac doesn't know where this chat's record is") }
        let dir = ChatEditor.folder(profile: p, folder: info.folder)
        var edit = ChatEdit(id: ChatEditStore.newId(now()), sessionId: info.id, profileId: p.id, profileName: p.name,
                            folder: info.folder, title: info.title, action: action, newTitle: title, createdAt: now())
        if action == .delete {
            edit.transcripts = transcripts(info).map(\.path)
        }

        // An archive and an unarchive cancel out; a change behind a waiting delete is refused.
        let waiting = edits.pending.filter { $0.sessionId == info.id }
        let opposite: ChatAction? = action == .archive ? .unarchive : action == .unarchive ? .archive : nil
        if waiting.contains(where: { $0.action == .delete }) || waiting.contains(where: { $0.action == opposite }) {
            return queue(edit, why: nil)
        }

        guard isRunning(p) else {
            // The window is closed: write the change into the app's storage now.
            do {
                let backup = try ChatEditStore.apply(edit, profiles: [p], backups: edits.backups, now: now())
                return Outcome(ok: true, message: done(action, info, title: title, backup: backup, window: p.name))
            } catch {
                return .fail("Couldn't \(action.label) “\(info.title)”: \((error as? ChatEditError)?.description ?? error.localizedDescription)")
            }
        }

        // The window is running: its own UI does it, or the change waits for the window to close.
        let verify: () -> Bool = {
            let rec = ChatEditor.record(sessionId: info.id, in: dir)
            switch action {
            case .rename: return (rec?["title"] as? String) == title
            case .archive: return (rec?["isArchived"] as? Bool) == true
            case .unarchive: return rec != nil && (rec?["isArchived"] as? Bool) != true
            case .delete: return !FileManager.default.fileExists(atPath: ChatEditor.recordURL(sessionId: info.id, in: dir).path)
            case .end, .remove: return false
            }
        }
        switch window(action, title, info, p, verify) {
        case .success(let m): return Outcome(ok: true, message: m)
        case .failure(let e): return queue(edit, why: e.message)
        }
    }

    private func queue(_ e: ChatEdit, why: String?) -> Outcome {
        var e = e
        e.note = why
        switch edits.add(e) {
        case .refused(let m): return .fail(m)
        case .cancelled(let old):
            return Outcome(ok: true, message: "The waiting \(old.action.label) was cancelled: “\(e.title)” stays as it is")
        case .queued(let q):
            let reason = why.map { "Couldn't \(e.action.label) it in the \(e.profileName) window (\($0)). " } ?? ""
            return Outcome(ok: true, message: reason + "It's queued: done when \(e.profileName) next closes, or restart that window now from the chat",
                           queued: q)
        }
    }

    private func done(_ action: ChatAction, _ info: SessionInfo, title: String?, backup: String?, window: String) -> String {
        switch action {
        case .rename: return "Renamed to “\(title ?? "")”. \(window) shows it when it opens"
        case .archive: return "Archived “\(info.title)”. It's in \(window)'s archived chats"
        case .unarchive: return "Unarchived “\(info.title)”. It's back in the list"
        case .delete: return "Deleted “\(info.title)”." + (backup.map { " A copy is kept on the Mac in \($0)" } ?? "")
        case .end, .remove: return action.done
        }
    }
}
