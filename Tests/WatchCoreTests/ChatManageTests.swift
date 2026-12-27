import XCTest
@testable import WatchCore
import WatchProtocol

/// Rename / archive / delete per kind of chat, on a fake profile tree (see `MoveTreeCase`).
final class ChatEditorTests: MoveTreeCase {
    let id = "local_aaaa-1111"
    var dir: URL { folder(p1, a1, o1) }
    var backups: URL { root.appendingPathComponent("deleted") }

    func testRenameSetsTheTitleAsTheAppDoes() throws {
        try writeRecord(id, cwd: "/tmp/x")
        try ChatEditor.rename(sessionId: id, in: dir, to: "  New\nname ")
        let rec = json(dir.appendingPathComponent(id + ".json"))
        XCTAssertEqual(rec["title"] as? String, "New name")
        XCTAssertEqual(rec["titleSource"] as? String, "user")
        XCTAssertNotNil(rec["remoteMcpServersConfig"], "other keys are kept")
        XCTAssertThrowsError(try ChatEditor.rename(sessionId: id, in: dir, to: "   "))
        XCTAssertThrowsError(try ChatEditor.rename(sessionId: "local_missing", in: dir, to: "x"))
        XCTAssertThrowsError(try ChatEditor.rename(sessionId: "../evil", in: dir, to: "x"))
    }

    func testArchiveAndUnarchiveKeepRecordAndIndexInStep() throws {
        try writeRecord(id, cwd: "/tmp/x")
        try writeIdx(["local_other"], dir)
        try ChatEditor.setArchived(true, sessionId: id, in: dir)
        XCTAssertEqual(json(dir.appendingPathComponent(id + ".json"))["isArchived"] as? Bool, true)
        XCTAssertEqual(SessionMover.readArchived(dir), ["local_other", id])
        try ChatEditor.setArchived(true, sessionId: id, in: dir)
        XCTAssertEqual(SessionMover.readArchived(dir), ["local_other", id], "archiving twice lists it once")
        try ChatEditor.setArchived(false, sessionId: id, in: dir)
        XCTAssertEqual(json(dir.appendingPathComponent(id + ".json"))["isArchived"] as? Bool, false)
        XCTAssertEqual(SessionMover.readArchived(dir), ["local_other"])
    }

    func testDeleteMovesEverythingToABackupAndRestorePutsItBack() throws {
        try writeRecord(id, cwd: "/tmp/x", archived: true)
        try writeIdx([id], dir)
        let project = roots.projects.appendingPathComponent("-tmp-x")
        try fm.createDirectory(at: project.appendingPathComponent("cli-\(id)/subagents"), withIntermediateDirectories: true)
        let transcript = project.appendingPathComponent("cli-\(id).jsonl")
        try Data("{}\n".utf8).write(to: transcript)

        let backup = try ChatEditor.delete(sessionId: id, in: dir, transcripts: [transcript, transcript], backups: backups)
        XCTAssertFalse(fm.fileExists(atPath: dir.appendingPathComponent(id + ".json").path))
        XCTAssertFalse(fm.fileExists(atPath: transcript.path))
        XCTAssertFalse(fm.fileExists(atPath: project.appendingPathComponent("cli-\(id)").path), "its side folder goes too")
        XCTAssertTrue(fm.fileExists(atPath: dir.appendingPathComponent("deleted_aaaa-1111").path), "the app's tombstone")
        XCTAssertEqual(SessionMover.readArchived(dir), [])
        XCTAssertTrue(fm.fileExists(atPath: backup.appendingPathComponent("record.json").path))
        XCTAssertTrue(fm.fileExists(atPath: backup.appendingPathComponent("README.txt").path))

        XCTAssertEqual(try ChatEditor.restore(backup: backup), id)
        XCTAssertTrue(fm.fileExists(atPath: dir.appendingPathComponent(id + ".json").path))
        XCTAssertTrue(fm.fileExists(atPath: transcript.path))
        XCTAssertTrue(fm.fileExists(atPath: project.appendingPathComponent("cli-\(id)/subagents").path))
        XCTAssertFalse(fm.fileExists(atPath: dir.appendingPathComponent("deleted_aaaa-1111").path))
        XCTAssertEqual(SessionMover.readArchived(dir), [id])
    }

    func testADeleteThatFailsHalfwayPutsEverythingBack() throws {
        try writeRecord(id, cwd: "/tmp/x")
        try fm.createDirectory(at: backups, withIntermediateDirectories: true)
        try "not a folder".write(to: backups.appendingPathComponent("blocker"), atomically: true, encoding: .utf8)
        let transcript = roots.projects.appendingPathComponent("p/cli.jsonl")
        try fm.createDirectory(at: transcript.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}\n".utf8).write(to: transcript)
        // The backup folder can't be made under a file: nothing moves.
        XCTAssertThrowsError(try ChatEditor.delete(sessionId: id, in: dir, transcripts: [transcript],
                                                   backups: backups.appendingPathComponent("blocker")))
        XCTAssertTrue(fm.fileExists(atPath: dir.appendingPathComponent(id + ".json").path))
        XCTAssertTrue(fm.fileExists(atPath: transcript.path))
        XCTAssertFalse(fm.fileExists(atPath: dir.appendingPathComponent("deleted_aaaa-1111").path))
    }

    func testLocateFindsTheRecordInAnyProfile() throws {
        try writeRecord(id, cwd: "/tmp/x")
        let hit = try XCTUnwrap(ChatEditor.locate(sessionId: id, profiles: [p2, p1]))
        XCTAssertEqual(hit.profile.id, p1.id)
        XCTAssertEqual(hit.folder, "\(a1)/\(o1)")
        XCTAssertNil(ChatEditor.locate(sessionId: "local_nope", profiles: [p1, p2]))
    }

    func testTerminalRenameAppendsWhatSlashRenameWritesAndTheListReadsIt() throws {
        let url = root.appendingPathComponent("t.jsonl")
        try Data(#"{"type":"user","message":{"role":"user","content":"hi"},"cwd":"/tmp","sessionId":"s1"}"#.utf8).write(to: url)
        try ChatEditor.renameTranscript(url, sessionId: "s1", title: "First")
        try ChatEditor.renameTranscript(url, sessionId: "s1", title: "Second")
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.count, 5, "the half line got its newline; two lines per rename")
        XCTAssertTrue(lines[1].contains(#""type":"custom-title""#))
        XCTAssertTrue(lines[2].contains(#""type":"agent-name""#))
        let size = (try fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.uint64Value ?? 0
        XCTAssertEqual(TerminalSessionIndex.readMeta(url, size: size).customTitle, "Second")
        XCTAssertThrowsError(try ChatEditor.renameTranscript(root.appendingPathComponent("gone.jsonl"), sessionId: "s", title: "x"))
    }
}

final class ChatEditStoreTests: MoveTreeCase {
    var store: ChatEditStore!
    override func setUpWithError() throws {
        try super.setUpWithError()
        store = ChatEditStore(url: root.appendingPathComponent("edits.json"), backups: root.appendingPathComponent("deleted"))
    }

    func edit(_ action: ChatAction, _ title: String? = nil, session: String = "local_a") -> ChatEdit {
        ChatEdit(id: ChatEditStore.newId(Date()), sessionId: session, profileId: p1.id, profileName: "One",
                 folder: "\(a1)/\(o1)", title: "Chat", action: action, newTitle: title, createdAt: Date())
    }

    func testWaitingChangesFold() {
        guard case .queued(let r1) = store.add(edit(.rename, "A")) else { return XCTFail() }
        guard case .queued(let r2) = store.add(edit(.rename, "B")) else { return XCTFail() }
        XCTAssertEqual(r2.id, r1.id, "a second rename replaces the first")
        XCTAssertEqual(store.pending.map(\.newTitle), ["B"])
        _ = store.add(edit(.archive))
        guard case .cancelled = store.add(edit(.unarchive)) else { return XCTFail("archive + unarchive cancel out") }
        XCTAssertEqual(store.pending.map(\.action), [.rename])
        _ = store.add(edit(.delete))
        XCTAssertEqual(store.pending.map(\.action), [.delete], "a delete replaces the rest")
        XCTAssertEqual(store.add(edit(.rename, "C")), .refused("A delete is already waiting for this chat"))
        XCTAssertNotNil(store.cancel(id: store.pending[0].id))
        XCTAssertTrue(store.pending.isEmpty)
    }

    func testRunDueSkipsRunningWindowsAndReportsWhatHappened() throws {
        try writeRecord("local_a", cwd: "/tmp")
        _ = store.add(edit(.rename, "Done name"))
        _ = store.add(edit(.archive, session: "local_missing"))
        XCTAssertTrue(store.runDue(profiles: [p1], running: [p1.id]).isEmpty, "the window is open: waits")
        let finished = store.runDue(profiles: [p1], running: [])
        XCTAssertEqual(finished.map(\.status), [.done, .failed])
        XCTAssertEqual(json(folder(p1, a1, o1).appendingPathComponent("local_a.json"))["title"] as? String, "Done name")
        XCTAssertEqual(finished[1].outcome, "Couldn't archive “Chat”: the chat's record isn't on the Mac any more")
        XCTAssertTrue(store.pending.isEmpty)
    }
}

final class ChatManagerTests: MoveTreeCase {
    var store: ChatEditStore!
    var running = false
    var windowResult: Result<String, RetryError> = .failure(RetryError(message: "the Mac's screen is locked", blocked: true))
    var windowCalls: [ChatAction] = []
    var transcriptURLs: [URL] = []
    var cmdDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        store = ChatEditStore(url: root.appendingPathComponent("edits.json"), backups: root.appendingPathComponent("deleted"))
        cmdDir = root.appendingPathComponent("commands")
    }

    var manager: ChatManager {
        ChatManager(edits: store, profiles: { [unowned self] in [p1!, p2!] }, isRunning: { [unowned self] _ in running },
                    transcripts: { [unowned self] _ in transcriptURLs },
                    window: { [unowned self] action, _, _, _, verify in
                        windowCalls.append(action)
                        if case .success = windowResult { XCTAssertFalse(verify(), "nothing changed in storage") }
                        return windowResult
                    }, commandDir: cmdDir, archive: TerminalArchive(url: root.appendingPathComponent("archived.json")))
    }

    func desktop(_ id: String = "local_a") throws -> SessionInfo {
        let url = try writeRecord(id, cwd: "/tmp/x")
        var info = try XCTUnwrap(SessionIndex.parse(url: url, profileId: p1.id, accountUuid: a1))
        info.folder = "\(a1)/\(o1)"
        info.actions = ChatActions.supported(info).map(\.rawValue)
        return info
    }

    func testDesktopChatWithItsWindowClosedIsChangedInStorage() throws {
        let info = try desktop()
        let o = manager.perform(.archive, chatId: info.id, chat: info, title: nil)
        XCTAssertTrue(o.ok, o.message)
        XCTAssertNil(o.queued)
        XCTAssertTrue(windowCalls.isEmpty)
        XCTAssertEqual(json(folder(p1, a1, o1).appendingPathComponent("local_a.json"))["isArchived"] as? Bool, true)
        // Unarchive finds the chat by id although the list no longer shows it.
        let back = manager.perform(.unarchive, chatId: info.id, chat: nil, title: nil)
        XCTAssertTrue(back.ok, back.message)
        XCTAssertEqual(json(folder(p1, a1, o1).appendingPathComponent("local_a.json"))["isArchived"] as? Bool, false)
    }

    func testDesktopDeleteKeepsABackupAndSaysWhere() throws {
        let info = try desktop()
        let o = manager.perform(.delete, chatId: info.id, chat: info, title: nil)
        XCTAssertTrue(o.ok, o.message)
        XCTAssertTrue(o.message.contains("A copy is kept on the Mac in"), o.message)
        XCTAssertFalse(fm.fileExists(atPath: folder(p1, a1, o1).appendingPathComponent("local_a.json").path))
    }

    func testRunningWindowUsesItsUIAndQueuesWithTheReasonWhenThatFails() throws {
        let info = try desktop()
        running = true
        let o = manager.perform(.rename, chatId: info.id, chat: info, title: "New")
        XCTAssertEqual(windowCalls, [.rename])
        XCTAssertTrue(o.ok)
        XCTAssertEqual(o.queued?.newTitle, "New")
        XCTAssertEqual(o.message, "Couldn't rename it in the One window (the Mac's screen is locked). "
                       + "It's queued: done when One next closes, or restart that window now from the chat")
        XCTAssertEqual(o.queued?.phoneNote.text, "rename to “New” waits for One to close")
        XCTAssertEqual(o.queued?.phoneNote.why, "the Mac's screen is locked")
        // The window's own UI worked: nothing waits.
        windowResult = .success("Archived in the One window")
        let a = manager.perform(.archive, chatId: info.id, chat: info, title: nil)
        XCTAssertEqual(a, ChatManager.Outcome(ok: true, message: "Archived in the One window"))
        XCTAssertEqual(store.pending.count, 1)
    }

    func testTerminalChatsRenameArchiveAndDelete() throws {
        let url = root.appendingPathComponent("s1.jsonl")
        try Data("{}\n".utf8).write(to: url)
        transcriptURLs = [url]
        var info = SessionInfo(id: "s1", cliSessionId: "s1", priorCliSessionIds: [], profileId: Profile.terminalId, accountUuid: "a",
                               title: "t", cwd: "/tmp", model: nil, permissionMode: nil, lastActivityAt: Date(), isArchived: false,
                               desktopError: nil, desktopErrorAt: nil, hasPendingPermission: false)
        info.isTerminal = true
        XCTAssertEqual(ChatActions.supported(info), [.rename, .archive, .delete])
        info.openInTerminal = true
        XCTAssertEqual(ChatActions.supported(info), [.rename, .archive, .end])
        let d = manager.perform(.delete, chatId: "s1", chat: info, title: nil)
        XCTAssertEqual(d, .init(ok: false, message: "Can't delete this chat: it's open in a terminal. End the session first"))
        XCTAssertFalse(manager.perform(.rename, chatId: "s1", chat: info, title: "  ").ok)
        let r = manager.perform(.rename, chatId: "s1", chat: info, title: "Named")
        XCTAssertTrue(r.ok, r.message)
        XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains(#""customTitle":"Named""#))
        // Archived: hidden until a newer message, across restarts.
        info.openInTerminal = nil
        let used = Date()
        XCTAssertTrue(manager.perform(.archive, chatId: "s1", chat: info, title: nil).ok)
        for a in [manager.archive, TerminalArchive(url: root.appendingPathComponent("archived.json"))] {
            XCTAssertTrue(a.contains("s1", lastUsed: used))
            XCTAssertFalse(a.contains("s1", lastUsed: Date() + 5))
            XCTAssertFalse(a.contains("s2", lastUsed: used))
        }
        try manager.archive.set(false, "s1")
        XCTAssertFalse(manager.archive.contains("s1", lastUsed: used))
        // Deleted: the transcript and its side folder move to the backups, nothing is lost.
        let side = root.appendingPathComponent("s1")
        try FileManager.default.createDirectory(at: side, withIntermediateDirectories: true)
        let gone = manager.perform(.delete, chatId: "s1", chat: info, title: nil)
        XCTAssertTrue(gone.ok, gone.message)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path) || FileManager.default.fileExists(atPath: side.path))
        let kept = FileManager.default.enumerator(atPath: store.backups.path)?.compactMap { ($0 as? String).map { ($0 as NSString).lastPathComponent } } ?? []
        XCTAssertTrue(Set(["s1.jsonl", "s1", "README.txt"]).isSubset(of: Set(kept)), "\(kept)")
        XCTAssertTrue(manager.archive.contains("s1", lastUsed: used), "off the list at once")
        transcriptURLs = []
        XCTAssertEqual(manager.perform(.rename, chatId: "s1", chat: info, title: "x").message,
                       "Couldn't rename it: its transcript isn't on the Mac any more")
    }

    func testTerminalSessionsEndAndRemove() throws {
        let (run, _) = try CommandRuns.prepare(command: "ls", cwd: "/", dir: cmdDir,
                                               now: Date().addingTimeInterval(-CommandRuns.startGrace - 1))
        let s = try XCTUnwrap(CommandRuns.state(run.id, dir: cmdDir))
        XCTAssertEqual(ChatActions.supported(CommandRuns.info(s, accountUuid: "a")), [.remove], "ended: only remove")
        XCTAssertEqual(manager.perform(.end, chatId: run.id, chat: nil, title: nil).message, "That session has already ended")
        XCTAssertEqual(manager.perform(.rename, chatId: run.id, chat: nil, title: "x").message, "A terminal session can only be ended or removed")
        let r = manager.perform(.remove, chatId: run.id, chat: nil, title: nil)
        XCTAssertTrue(r.ok, r.message)
        XCTAssertNil(CommandRuns.state(run.id, dir: cmdDir))
        XCTAssertTrue(((try? fm.contentsOfDirectory(atPath: cmdDir.path)) ?? []).filter { $0.hasPrefix(run.id) }.isEmpty)
    }

    func testDesktopActionsByState() throws {
        var info = try desktop()
        XCTAssertEqual(ChatActions.supported(info), [.rename, .archive, .delete])
        info.isArchived = true
        XCTAssertEqual(ChatActions.supported(info), [.rename, .unarchive, .delete])
        XCTAssertEqual(ChatActions.unsupportedReason(.archive, info), "already archived")
        XCTAssertEqual(ChatActions.cleanTitle(String(repeating: "x", count: 500))?.count, ChatActions.maxTitle)
    }
}

final class DesktopMenuMatchTests: XCTestCase {
    func testMenuItemsMatchTheirWordOnly() {
        XCTAssertTrue(DesktopActions.menuItemMatches("Rename…", word: "rename"))
        XCTAssertTrue(DesktopActions.menuItemMatches("Archive chat", word: "archive"))
        XCTAssertTrue(DesktopActions.menuItemMatches(" Delete ", word: "delete"))
        XCTAssertFalse(DesktopActions.menuItemMatches("Unarchive", word: "archive"))
        XCTAssertFalse(DesktopActions.menuItemMatches("Delete all chats", word: "delete"))
        XCTAssertTrue(DesktopActions.rowMatches(["  My chat ", "2h"], title: "My chat"))
        XCTAssertFalse(DesktopActions.rowMatches(["My chat 2"], title: "My chat"))
        XCTAssertFalse(DesktopActions.rowMatches(["x"], title: "  "))
    }
}
