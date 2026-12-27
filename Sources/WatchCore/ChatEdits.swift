import Foundation
import WatchProtocol

public struct ChatEditError: Error, CustomStringConvertible, Sendable {
    public var description: String
    public init(_ description: String) { self.description = description }
}

/// Renames, archives and deletes chats the way their own agent does, in its own storage.
///
/// Desktop chats (only with the chat's Claude window closed: a running window rewrites its session folder):
/// - rename: the record's `title`, with `titleSource: "user"` as the app's own rename sets it;
/// - archive / unarchive: the record's `isArchived` and the folder's `archived-sessions.idx`;
/// - delete: the record leaves the folder and a `deleted_<uuid>` tombstone (the time in ms) takes its place, as the
///   app's own delete leaves one. The record and the chat's transcripts are moved to a backup folder, not erased.
/// Terminal `claude` chats: rename appends what `/rename` appends (a `custom-title` and an `agent-name` line).
public enum ChatEditor {
    static let tombstonePrefix = "deleted_"
    static let recordPrefix = "local_"

    /// A profile's session folder for "account/org".
    public static func folder(profile: Profile, folder: String) -> URL {
        profile.dataDir.appendingPathComponent("claude-code-sessions/" + folder)
    }

    public static func recordURL(sessionId: String, in dir: URL) -> URL { dir.appendingPathComponent(sessionId + ".json") }

    static func validId(_ id: String) -> Bool { id.range(of: "^local_[A-Za-z0-9-]+$", options: .regularExpression) != nil }

    static func validFolder(_ f: String) -> Bool {
        let parts = f.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { !$0.isEmpty && $0 != ".." && $0 != "." }
    }

    /// The record's JSON object, nil when missing or unreadable.
    public static func record(sessionId: String, in dir: URL) -> [String: Any]? {
        JSONFile.object(at: recordURL(sessionId: sessionId, in: dir))
    }

    private static func load(_ sessionId: String, _ dir: URL) throws -> [String: Any] {
        guard validId(sessionId) else { throw ChatEditError("invalid chat id") }
        let url = recordURL(sessionId: sessionId, in: dir)
        guard FileManager.default.fileExists(atPath: url.path) else { throw ChatEditError("the chat's record isn't on the Mac any more") }
        guard let rec = JSONFile.object(at: url) else { throw ChatEditError("the chat's record is unreadable") }
        return rec
    }

    private static func save(_ rec: [String: Any], _ sessionId: String, _ dir: URL) throws {
        let url = recordURL(sessionId: sessionId, in: dir)
        try JSONSerialization.data(withJSONObject: rec).write(to: url, options: .atomic)
        chmod(url.path, 0o600)   // Claude keeps chat records private to the user
    }

    /// Sets the chat's title as the app's own rename does.
    public static func rename(sessionId: String, in dir: URL, to title: String) throws {
        guard let title = ChatActions.cleanTitle(title) else { throw ChatEditError("the new name is empty") }
        var rec = try load(sessionId, dir)
        rec["title"] = title
        rec["titleSource"] = "user"
        try save(rec, sessionId, dir)
    }

    /// Archives (or unarchives) the chat: its record's flag and the folder's archived list.
    public static func setArchived(_ archived: Bool, sessionId: String, in dir: URL) throws {
        var rec = try load(sessionId, dir)
        let index = try SessionMover.loadIndex(dir, label: "this folder")
        var ids = index?["archived"] as? [String] ?? []
        let had = ids.contains(sessionId)
        if archived, !had { ids.append(sessionId) }
        if !archived { ids.removeAll { $0 == sessionId } }
        rec["isArchived"] = archived
        try save(rec, sessionId, dir)
        if archived != had || (index == nil && archived) { try SessionMover.writeArchived(ids, dir, existing: index) }
    }

    /// What a delete leaves in its backup folder, so it can be put back (`restore`).
    struct DeleteManifest: Codable {
        var sessionId: String
        var folder: String          // the session folder's path
        var title: String
        var at: Date
        var wasArchived: Bool
        /// original path -> path inside the backup folder
        var moved: [String: String]
    }

    /// Takes the chat out of the app: the record and `transcripts` (each `.jsonl` with its sibling folder, if any) move
    /// into a new folder under `backups`, the id leaves the archived list, and a tombstone is written. All or nothing.
    /// Returns the backup folder.
    @discardableResult
    public static func delete(sessionId: String, in dir: URL, transcripts: [URL], backups: URL, now: Date = Date()) throws -> URL {
        let fm = FileManager.default
        let rec = try load(sessionId, dir)
        let index = try SessionMover.loadIndex(dir, label: "this folder")
        let archivedIds = index?["archived"] as? [String] ?? []

        var backup = backups.appendingPathComponent(SessionMover.stamp(now) + "-" + sessionId)
        var n = 2
        while fm.fileExists(atPath: backup.path) {
            backup = backups.appendingPathComponent(SessionMover.stamp(now) + "-" + sessionId + "-\(n)")
            n += 1
        }
        try fm.createDirectory(at: backup, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        var moved: [(from: URL, to: URL)] = []
        var undo: [() throws -> Void] = []
        func move(_ from: URL, _ to: URL) throws {
            try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: from, to: to)
            moved.append((from, to))
            undo.append { try fm.moveItem(at: to, to: from) }
        }
        let tombstone = dir.appendingPathComponent(tombstonePrefix + String(sessionId.dropFirst(recordPrefix.count)))
        do {
            try move(recordURL(sessionId: sessionId, in: dir), backup.appendingPathComponent("record.json"))
            var seen = Set<String>()
            for t in transcripts where fm.fileExists(atPath: t.path) && seen.insert(t.standardizedFileURL.path).inserted {
                let project = t.deletingLastPathComponent()
                // transcripts/<config dir>/<project>/: copies from several config dirs (~/.claude, ~/.claude-3) stay apart.
                let configDir = project.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
                let into = backup.appendingPathComponent("transcripts/\(configDir)/\(project.lastPathComponent)")
                try move(t, into.appendingPathComponent(t.lastPathComponent))
                let side = project.appendingPathComponent(t.deletingPathExtension().lastPathComponent)   // subagents, tool output
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: side.path, isDirectory: &isDir), isDir.boolValue {
                    try move(side, into.appendingPathComponent(side.lastPathComponent))
                }
            }
            if archivedIds.contains(sessionId) {
                let idx = dir.appendingPathComponent(SessionMover.archiveIndex)
                let copy = backup.appendingPathComponent(SessionMover.archiveIndex)
                try fm.copyItem(at: idx, to: copy)
                undo.append { try? fm.removeItem(at: idx); try fm.copyItem(at: copy, to: idx) }
                try SessionMover.writeArchived(archivedIds.filter { $0 != sessionId }, dir, existing: index)
            }
            try Data(String(Int64(now.timeIntervalSince1970 * 1000)).utf8).write(to: tombstone, options: .atomic)
            chmod(tombstone.path, 0o600)
            let manifest = DeleteManifest(sessionId: sessionId, folder: dir.path,
                                          title: rec["title"] as? String ?? "", at: now,
                                          wasArchived: (rec["isArchived"] as? Bool ?? false) || archivedIds.contains(sessionId),
                                          moved: Dictionary(moved.map { ($0.from.path, $0.to.path) }, uniquingKeysWith: { a, _ in a }))
            try JSONCoder.pretty.encode(manifest).write(to: backup.appendingPathComponent("delete.json"))
            try Data(restoreNote(manifest).utf8).write(to: backup.appendingPathComponent("README.txt"))
            return backup
        } catch {
            var failures: [String] = []
            for u in undo.reversed() { do { try u() } catch { failures.append(error.localizedDescription) } }
            try? fm.removeItem(at: tombstone)
            let why = (error as? ChatEditError)?.description ?? error.localizedDescription
            if failures.isEmpty {
                try? fm.removeItem(at: backup)
                throw ChatEditError(why)
            }
            throw ChatEditError("\(why), and putting it back was incomplete (\(failures.joined(separator: "; "))). What was moved is in \(backup.path)")
        }
    }

    static func restoreNote(_ m: DeleteManifest) -> String {
        """
        Session Watch deleted the Claude chat “\(m.title)” (\(m.sessionId)) from the iPhone.
        Everything it removed is in this folder. To put it back, quit that Claude window, then move each file back:
        \(m.moved.sorted { $0.key < $1.key }.map { "  \($0.value)\n    -> \($0.key)" }.joined(separator: "\n"))
        and delete the tombstone \(m.folder)/\(tombstonePrefix)\(m.sessionId.dropFirst(recordPrefix.count)).

        """
    }

    /// Puts a deleted chat back from its backup folder (window closed). Returns its session id.
    @discardableResult
    public static func restore(backup: URL) throws -> String {
        let fm = FileManager.default
        guard let data = try? Data(contentsOf: backup.appendingPathComponent("delete.json")),
              let m = try? JSONCoder.decoder.decode(DeleteManifest.self, from: data) else {
            throw ChatEditError("no delete.json in \(backup.path)")
        }
        for (orig, kept) in m.moved where fm.fileExists(atPath: kept) {
            guard !fm.fileExists(atPath: orig) else { throw ChatEditError("\(orig) exists again") }
        }
        for (orig, kept) in m.moved where fm.fileExists(atPath: kept) {
            try fm.createDirectory(at: URL(fileURLWithPath: orig).deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(atPath: kept, toPath: orig)
        }
        let dir = URL(fileURLWithPath: m.folder)
        try? fm.removeItem(at: dir.appendingPathComponent(tombstonePrefix + String(m.sessionId.dropFirst(recordPrefix.count))))
        if m.wasArchived {
            let index = try SessionMover.loadIndex(dir, label: "this folder")
            var ids = index?["archived"] as? [String] ?? []
            if !ids.contains(m.sessionId) { ids.append(m.sessionId) }
            try SessionMover.writeArchived(ids, dir, existing: index)
        }
        return m.sessionId
    }

    /// Where a desktop chat's record is, across every profile (for a chat the list no longer shows, e.g. archived).
    public static func locate(sessionId: String, profiles: [Profile]) -> (profile: Profile, folder: String)? {
        guard validId(sessionId) else { return nil }
        let fm = FileManager.default
        for p in profiles where !p.isTerminal {
            let root = p.dataDir.appendingPathComponent("claude-code-sessions")
            for a in SessionMover.subdirectories(root) {
                for o in SessionMover.subdirectories(root.appendingPathComponent(a))
                where fm.fileExists(atPath: root.appendingPathComponent("\(a)/\(o)/\(sessionId).json").path) {
                    return (p, a + "/" + o)
                }
            }
        }
        return nil
    }

    // MARK: Terminal chats

    /// Moves every copy of a terminal chat's transcript (each with its side folder) into a new folder under `backups`,
    /// with a note on how to put it back. All or nothing. The chat must not be open in a terminal.
    static func deleteTerminalChat(id: String, title: String, transcripts: [URL], backups: URL, now: Date) throws -> URL {
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else {
            throw ChatEditError("that isn't a chat id")
        }
        let fm = FileManager.default
        var backup = backups.appendingPathComponent(SessionMover.stamp(now) + "-" + id), n = 2
        while fm.fileExists(atPath: backup.path) {
            backup = backups.appendingPathComponent(SessionMover.stamp(now) + "-" + id + "-\(n)"); n += 1
        }
        try fm.createDirectory(at: backup, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var moved: [(from: URL, to: URL)] = []
        do {
            var seen = Set<String>()
            for t in transcripts where fm.fileExists(atPath: t.path) && seen.insert(t.resolvingSymlinksInPath().path).inserted {
                let project = t.deletingLastPathComponent()
                let configDir = project.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
                let into = backup.appendingPathComponent("transcripts/\(configDir)/\(project.lastPathComponent)")
                try fm.createDirectory(at: into, withIntermediateDirectories: true)
                for from in [t, t.deletingPathExtension()] where fm.fileExists(atPath: from.path) {
                    let to = into.appendingPathComponent(from.lastPathComponent)
                    try fm.moveItem(at: from, to: to)
                    moved.append((from, to))
                }
            }
            guard !moved.isEmpty else { throw ChatEditError("its transcript isn't on the Mac any more") }
            let note = "Session Watch deleted the terminal chat “\(title)” (\(id)) from the iPhone.\nTo put it back, move each item back:\n"
                + moved.map { "  \($0.to.path)\n    -> \($0.from.path)" }.joined(separator: "\n") + "\n"
            try Data(note.utf8).write(to: backup.appendingPathComponent("README.txt"))
            return backup
        } catch {
            var stuck = false
            for m in moved.reversed() { do { try fm.moveItem(at: m.to, to: m.from) } catch { stuck = true } }
            guard !stuck else { throw ChatEditError("\(error.localizedDescription). What was moved is in \(backup.path)") }
            try? fm.removeItem(at: backup)
            throw error
        }
    }

    /// Renames a terminal `claude` chat as `/rename` does: appends a `custom-title` and an `agent-name` line to its
    /// transcript. Safe while the chat is open in a terminal: the CLI only ever appends to the file too.
    public static func renameTranscript(_ url: URL, sessionId: String, title: String) throws {
        guard let title = ChatActions.cleanTitle(title) else { throw ChatEditError("the new name is empty") }
        guard let h = try? FileHandle(forUpdating: url) else { throw ChatEditError("the chat's transcript isn't on the Mac any more") }
        defer { try? h.close() }
        let end = try h.seekToEnd()
        var out = Data()
        if end > 0 {
            try h.seek(toOffset: end - 1)
            if h.readData(ofLength: 1) != Data([0x0A]) { out.append(0x0A) }   // never glue onto a half-written line
        }
        for obj: [String: String] in [["type": "custom-title", "customTitle": title, "sessionId": sessionId],
                                      ["type": "agent-name", "agentName": title, "sessionId": sessionId]] {
            out.append(try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes]))
            out.append(0x0A)
        }
        try h.seekToEnd()
        try h.write(contentsOf: out)
    }
}

/// Desktop-chat changes waiting for their window to close, shared by the app and the CLI through `chat-edits.json`
/// (under an exclusive lock on `chat-edits.json.lock`), like `MoveStore`.
public final class ChatEditStore {
    public let url: URL
    /// Where deletes keep what they remove.
    public let backups: URL
    static let keepFinished = 100

    public init(url: URL = Paths.chatEdits, backups: URL = Paths.deletedChats) {
        self.url = url
        self.backups = backups
    }

    struct File: Codable { var edits: [ChatEdit] = [] }

    public func all() -> [ChatEdit] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONCoder.decoder.decode(File.self, from: data))?.edits ?? []
    }

    public var pending: [ChatEdit] { all().filter { $0.status == .pending } }

    @discardableResult
    func update<T>(_ body: (inout [ChatEdit]) -> T) -> (value: T, saved: Bool) {
        let fd = open(url.path + ".lock", O_CREAT | O_RDWR, 0o644)
        if fd >= 0 { flock(fd, LOCK_EX) }
        defer { if fd >= 0 { flock(fd, LOCK_UN); close(fd) } }
        var list: [ChatEdit] = []
        if let data = try? Data(contentsOf: url) {
            guard let f = try? JSONCoder.decoder.decode(File.self, from: data) else {
                // Never overwrite a file we can't read: set it aside first.
                let aside = url.deletingLastPathComponent()
                    .appendingPathComponent(url.lastPathComponent + ".corrupt-\(Int(Date().timeIntervalSince1970))")
                guard (try? FileManager.default.moveItem(at: url, to: aside)) != nil else { return (body(&list), false) }
                return finish(&list, body)
            }
            list = f.edits
        }
        return finish(&list, body)
    }

    private func finish<T>(_ list: inout [ChatEdit], _ body: (inout [ChatEdit]) -> T) -> (value: T, saved: Bool) {
        let result = body(&list)
        let finished = list.filter { $0.status != .pending }
        if finished.count > Self.keepFinished {
            let drop = Set(finished.prefix(finished.count - Self.keepFinished).map(\.id))
            list.removeAll { drop.contains($0.id) }
        }
        guard let data = try? JSONCoder.pretty.encode(File(edits: list)),
              (try? data.write(to: url, options: .atomic)) != nil else { return (result, false) }
        return (result, true)
    }

    public enum AddResult: Equatable {
        /// Waiting now (a new one, or one already waiting for the chat that now carries the new title).
        case queued(ChatEdit)
        /// The opposite change was waiting (archive / unarchive): both are gone, the chat stays as it is.
        case cancelled(ChatEdit)
        case refused(String)
    }

    public static func newId(_ now: Date) -> String { "ed-\(Int(now.timeIntervalSince1970))-" + UUID().uuidString.prefix(4).lowercased() }

    /// Queues `e`, folded into what already waits for the chat: a second rename replaces the first, an archive and an
    /// unarchive cancel out, a delete replaces everything else, and nothing is added after a delete.
    public func add(_ e: ChatEdit) -> AddResult {
        let r = update { list -> AddResult in
            let waiting = list.indices.filter { list[$0].sessionId == e.sessionId && list[$0].status == .pending }
            if waiting.contains(where: { list[$0].action == .delete }) {
                return .refused("A delete is already waiting for this chat")
            }
            if let i = waiting.first(where: { list[$0].action == e.action }) {
                if e.action == .rename { list[i].newTitle = e.newTitle }
                list[i].note = e.note ?? list[i].note
                return .queued(list[i])
            }
            let opposite: ChatAction? = e.action == .archive ? .unarchive : e.action == .unarchive ? .archive : nil
            if let o = opposite, let i = waiting.first(where: { list[$0].action == o }) {
                return .cancelled(list.remove(at: i))
            }
            if e.action == .delete { list.removeAll { $0.sessionId == e.sessionId && $0.status == .pending } }
            list.append(e)
            return .queued(e)
        }
        return r.saved ? r.value : .refused("Couldn't save the change on the Mac")
    }

    @discardableResult
    public func cancel(id: String) -> ChatEdit? {
        update { list -> ChatEdit? in
            guard let i = list.firstIndex(where: { $0.id == id && $0.status == .pending }) else { return nil }
            return list.remove(at: i)
        }.value
    }

    /// Runs the pending changes whose window isn't running (only those in `only`, when given), in the order they were
    /// asked for. Returns the ones that finished.
    public func runDue(profiles: [Profile], running: Set<String>, only: Set<String>? = nil, now: Date = Date()) -> [ChatEdit] {
        update { list in
            var finished: [ChatEdit] = []
            for i in list.indices where list[i].status == .pending && (only?.contains(list[i].id) ?? true) {
                guard !running.contains(list[i].profileId) else { continue }
                do {
                    list[i].backupDir = try Self.apply(list[i], profiles: profiles, backups: backups, now: now)
                    list[i].status = .done
                    list[i].note = nil
                } catch {
                    list[i].status = .failed
                    list[i].note = (error as? ChatEditError)?.description ?? error.localizedDescription
                }
                list[i].finishedAt = now
                finished.append(list[i])
            }
            return finished
        }.value
    }

    /// Writes one change into the app's storage (window closed). Returns the backup folder of a delete.
    public static func apply(_ e: ChatEdit, profiles: [Profile], backups: URL, now: Date = Date()) throws -> String? {
        guard ChatEditor.validFolder(e.folder) else { throw ChatEditError("invalid folder \(e.folder)") }
        guard let p = profiles.first(where: { $0.id == e.profileId }) else { throw ChatEditError("the \(e.profileName) window isn't set up on this Mac any more") }
        let dir = ChatEditor.folder(profile: p, folder: e.folder)
        switch e.action {
        case .rename: try ChatEditor.rename(sessionId: e.sessionId, in: dir, to: e.newTitle ?? "")
        case .archive: try ChatEditor.setArchived(true, sessionId: e.sessionId, in: dir)
        case .unarchive: try ChatEditor.setArchived(false, sessionId: e.sessionId, in: dir)
        case .delete:
            return try ChatEditor.delete(sessionId: e.sessionId, in: dir, transcripts: (e.transcripts ?? []).map { URL(fileURLWithPath: $0) },
                                         backups: backups, now: now).path
        case .end, .remove: throw ChatEditError("not a desktop chat change")
        }
        return nil
    }
}

extension ChatEdit {
    /// What happened, for the phone and the Mac's notification.
    public var outcome: String {
        let what = action == .rename ? "Renamed “\(title)” to “\(newTitle ?? "")”" : "\(action.done) “\(title)”"
        switch status {
        case .done: return what + (backupDir.map { ". A copy is kept in \($0)" } ?? "")
        case .failed: return "Couldn't \(action.label) “\(title)”: \(note ?? "unknown error")"
        case .pending: return waitingLine
        }
    }
}
