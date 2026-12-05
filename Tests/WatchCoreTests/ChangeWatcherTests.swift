import XCTest
@testable import WatchCore
import WatchProtocol

final class ChangeWatcherTests: XCTestCase {
    var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("cw-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir.appendingPathComponent("proj"), withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func testTranscriptAppendIsSignalledFast() throws {
        let q = DispatchQueue(label: "cw.test")
        let file = dir.appendingPathComponent("proj/s.jsonl")
        try Data("{}\n".utf8).write(to: file)
        var latencies: [TimeInterval] = []
        var writtenAt = Date()
        var hits = 0
        let got = expectation(description: "signalled")
        got.expectedFulfillmentCount = 5
        got.assertForOverFulfill = false
        let w = ChangeWatcher(queue: q) { c in
            guard case .files(let paths) = c, paths.contains(where: { $0.hasSuffix("s.jsonl") }) else { return }
            hits += 1
            latencies.append(Date().timeIntervalSince(writtenAt))
            got.fulfill()
        }
        q.sync { w.watch(paths: [dir.appendingPathComponent("proj").path, dir.appendingPathComponent("missing").path]) }
        XCTAssertEqual(q.sync { w.paths.count }, 1, "folders that don't exist are left out")
        Thread.sleep(forTimeInterval: 0.3)   // FSEvents needs a moment to start
        for i in 0..<5 {
            q.sync { writtenAt = Date() }
            let h = try FileHandle(forWritingTo: file)
            h.seekToEndOfFile(); h.write(Data("{\"n\":\(i)}\n".utf8)); try h.close()
            Thread.sleep(forTimeInterval: 0.25)
        }
        wait(for: [got], timeout: 5)
        let worst = q.sync { latencies.max() ?? 1 }
        print("ChangeWatcher: append → signal, worst of \(latencies.count): \(Int(worst * 1000)) ms")
        XCTAssertLessThan(worst, 0.2, "append → signal well under the old 15 s poll")
        q.sync { w.stop() }
    }

    func testSamePathsDoNotRestartTheStream() {
        let q = DispatchQueue(label: "cw.test2")
        let w = ChangeWatcher(queue: q) { _ in }
        q.sync {
            w.watch(paths: [dir.path])
            let first = w.paths
            w.watch(paths: [dir.path, dir.path])
            XCTAssertEqual(w.paths, first)
            w.stop()
            XCTAssertTrue(w.paths.isEmpty)
        }
    }

    func testProcessExitIsSignalled() throws {
        let q = DispatchQueue(label: "cw.test3")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["0.3"]
        try p.run()
        let pid = p.processIdentifier
        let exited = expectation(description: "exit seen")
        let w = ChangeWatcher(queue: q) { c in if c == .processExit(pid) { exited.fulfill() } }
        q.sync { w.watch(pids: [pid]) }
        wait(for: [exited], timeout: 3)
        XCTAssertFalse(q.sync { w.watchedPids.contains(pid) })
    }

    // MARK: Coalescing

    func testFirstSignalPollsAtOnceAndBurstsMerge() {
        var c = PollCoalescer()
        let t0 = Date(timeIntervalSince1970: 1000)
        XCTAssertEqual(c.signal(now: t0), .pollNow, "leading edge")
        c.polled(at: t0)
        XCTAssertEqual(c.signal(now: t0.addingTimeInterval(0.05)), .pollAt(t0.addingTimeInterval(0.25)))
        XCTAssertEqual(c.signal(now: t0.addingTimeInterval(0.10)), .nothing, "merged into the scheduled poll")
        XCTAssertEqual(c.signal(now: t0.addingTimeInterval(0.11), urgent: true), .pollNow,
                       "a hook doesn't wait for the burst window")
        c.polled(at: t0.addingTimeInterval(0.11))
        XCTAssertEqual(c.signal(now: t0.addingTimeInterval(0.5)), .pollNow, "quiet again: at once")
    }

    func testUrgentSignalRightAfterAPollWaitsBriefly() {
        var c = PollCoalescer()
        let t0 = Date(timeIntervalSince1970: 1000)
        c.polled(at: t0)
        XCTAssertEqual(c.signal(now: t0.addingTimeInterval(0.01), urgent: true), .pollAt(t0.addingTimeInterval(0.05)))
    }

    // MARK: Deadlines

    func testDeadlinesFollowTheTimeRules() {
        let now = Date(timeIntervalSince1970: 10_000)
        let tail = TranscriptTail(last: .assistantTool, lastAt: now.addingTimeInterval(-2))
        let d = Monitor.deadlines(tail: tail, transcriptMtime: now.addingTimeInterval(-2), live: true, now: now)
        XCTAssertTrue(d.contains(now.addingTimeInterval(28.05)), "the 30 s mtime rule")
        XCTAssertTrue(d.contains(now.addingTimeInterval(-2 + PromptDetector.quiet + 0.05)), "the detector's quiet spell")
        let done = TranscriptTail(last: .assistantDone, lastAt: now.addingTimeInterval(-100))
        XCTAssertTrue(Monitor.deadlines(tail: done, transcriptMtime: now.addingTimeInterval(-100), live: false, now: now).isEmpty)
    }

    func testBackstopInterval() {
        var c = Config()
        c.pollSeconds = 15
        XCTAssertEqual(Monitor.interval(c), Monitor.backstopSeconds)
        c.eventDriven = false
        XCTAssertEqual(Monitor.interval(c), 15)
        c.eventDriven = true; c.pollSeconds = 60
        XCTAssertEqual(Monitor.interval(c), 60)
    }
}

final class HookSignalTests: XCTestCase {
    let t = Date(timeIntervalSince1970: 50_000)

    func testParsesHookInput() throws {
        let h = try XCTUnwrap(HookSignal(hookInput: Data(#"{"session_id":"abc","hook_event_name":"Stop","transcript_path":"/x/abc.jsonl","stop_hook_active":false}"#.utf8), at: t))
        XCTAssertEqual(h, HookSignal(kind: .stop, sessionId: "abc", transcriptPath: "/x/abc.jsonl", at: t))
        XCTAssertEqual(HookSignal(hookInput: Data(#"{"session_id":"abc","hook_event_name":"NewThing"}"#.utf8))?.kind, .other)
        XCTAssertNil(HookSignal(hookInput: Data(#"{"hook_event_name":"Stop"}"#.utf8)))
        XCTAssertNil(HookSignal(hookInput: Data("nope".utf8)))
    }

    func testStopEndsTheTurnAtOnce() {
        // The transcript was written 2 s ago: the mtime rule alone says "working" for 28 s more.
        let tail = TranscriptTail(last: .assistantDone, lastAt: t.addingTimeInterval(-2))
        let stop = HookSignal(kind: .stop, sessionId: "s", at: t.addingTimeInterval(-1.9))
        XCTAssertEqual(HookSignal.activity(.working, hook: stop, tail: tail, now: t), .idle)
        XCTAssertEqual(HookSignal.activity(.waiting, hook: stop, tail: tail, now: t), .waiting, "only working flips")
        XCTAssertEqual(HookSignal.activity(.failed, hook: stop, tail: tail, now: t), .failed)
        XCTAssertEqual(HookSignal.activity(.working, hook: HookSignal(kind: .stopFailure, sessionId: "s", at: t), tail: tail, now: t), .idle)
    }

    func testStopDoesNotWinOverATranscriptThatWentOn() {
        // Another Stop hook made Claude go on: new tool calls after the Stop event.
        let stop = HookSignal(kind: .stop, sessionId: "s", at: t.addingTimeInterval(-10))
        let goingOn = TranscriptTail(last: .assistantTool, lastAt: t.addingTimeInterval(-1))
        XCTAssertEqual(HookSignal.activity(.working, hook: stop, tail: goingOn, now: t), .working)
        let newPrompt = TranscriptTail(last: .userPrompt, lastAt: t.addingTimeInterval(-1))
        XCTAssertEqual(HookSignal.activity(.working, hook: stop, tail: newPrompt, now: t), .working)
    }

    func testPromptSubmitStartsTheTurnBeforeTheTranscript() {
        let submit = HookSignal(kind: .userPromptSubmit, sessionId: "s", at: t.addingTimeInterval(-0.1))
        let old = TranscriptTail(last: .assistantDone, lastAt: t.addingTimeInterval(-300))
        XCTAssertEqual(HookSignal.activity(.idle, hook: submit, tail: old, now: t), .working)
        // That turn finished (Stop hook missing): the transcript wins.
        let finished = TranscriptTail(last: .assistantDone, lastAt: t)
        XCTAssertEqual(HookSignal.activity(.idle, hook: submit, tail: finished, now: t), .idle)
        XCTAssertEqual(HookSignal.activity(.idle, hook: submit, tail: old, now: t.addingTimeInterval(700)), .idle, "expires")
        XCTAssertEqual(HookSignal.activity(.idle, hook: nil, tail: old, now: t), .idle)
    }
}

final class ActivityHookInstallerTests: XCTestCase {
    var dir: URL!
    var settings: URL { dir.appendingPathComponent("settings.json") }
    let cmd = ActivityHookInstaller.command(cli: "/Applications/Session Watch.app/Contents/MacOS/claude-watch")

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ah-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func json() throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as? [String: Any])
    }

    func backups() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".bak") }
    }

    func testInstallKeepsOtherHooksAndIsIdempotent() throws {
        let existing: [String: Any] = [
            "model": "opus",
            "hooks": ["Stop": [["hooks": [["type": "command", "command": "say done"]]]],
                      "PermissionRequest": [["matcher": "*", "hooks": [["type": "command", "command": "'/x/claude-watch' prompt-hook --socket '/s'"]]]]],
        ]
        try JSONSerialization.data(withJSONObject: existing).write(to: settings)
        try ActivityHookInstaller.install(settings: settings, command: cmd, now: Date(timeIntervalSince1970: 1))
        XCTAssertTrue(ActivityHookInstaller.isInstalled(settings: settings, command: cmd))
        let obj = try json()
        XCTAssertEqual(obj["model"] as? String, "opus")
        let hooks = try XCTUnwrap(obj["hooks"] as? [String: Any])
        for k in HookSignal.Kind.installed { XCTAssertNotNil(hooks[k.rawValue], k.rawValue) }
        let stop = try XCTUnwrap(hooks["Stop"] as? [[String: Any]])
        XCTAssertEqual(stop.count, 2, "the user's own Stop hook stays")
        let ours = try XCTUnwrap((stop[1]["hooks"] as? [[String: Any]])?.first)
        XCTAssertEqual(ours["async"] as? Bool, true)
        XCTAssertEqual(ours["command"] as? String, cmd)
        XCTAssertNotNil(hooks["PermissionRequest"], "the prompt hook is someone else's entry here")
        XCTAssertEqual(backups().count, 1)

        // Again: no change, no write.
        let before = try Data(contentsOf: settings)
        try ActivityHookInstaller.install(settings: settings, command: cmd, now: Date(timeIntervalSince1970: 2))
        XCTAssertEqual(try Data(contentsOf: settings), before)
        XCTAssertEqual(backups().count, 1)

        // A moved app: the command is replaced, not added twice.
        let moved = ActivityHookInstaller.command(cli: "/Users/me/.local/bin/claude-watch")
        try ActivityHookInstaller.install(settings: settings, command: moved, now: Date(timeIntervalSince1970: 3))
        XCTAssertTrue(ActivityHookInstaller.isInstalled(settings: settings, command: moved))
        XCTAssertEqual((try json()["hooks"] as? [String: Any])?["Stop"].flatMap { $0 as? [Any] }?.count, 2)

        try ActivityHookInstaller.remove(settings: settings, now: Date(timeIntervalSince1970: 4))
        let after = try XCTUnwrap(try json()["hooks"] as? [String: Any])
        XCTAssertEqual((after["Stop"] as? [Any])?.count, 1, "only ours went")
        XCTAssertNil(after["UserPromptSubmit"], "an event left empty is dropped")
        XCTAssertNotNil(after["PermissionRequest"])
        XCTAssertFalse(ActivityHookInstaller.isInstalled(settings: settings))
        let n = backups().count
        try ActivityHookInstaller.remove(settings: settings, now: Date(timeIntervalSince1970: 5))
        XCTAssertEqual(backups().count, n, "nothing to remove: no write")
    }

    func testRefusesUnreadableSettings() throws {
        try Data("{ not json".utf8).write(to: settings)
        XCTAssertThrowsError(try ActivityHookInstaller.install(settings: settings, command: cmd))
        XCTAssertEqual(try String(contentsOf: settings, encoding: .utf8), "{ not json")
        try JSONSerialization.data(withJSONObject: ["hooks": ["Stop": "oops"]]).write(to: settings)
        XCTAssertThrowsError(try ActivityHookInstaller.install(settings: settings, command: cmd))
    }

    func testSharedSettingsFileOnceThroughSymlinks() throws {
        let a = dir.appendingPathComponent(".claude"), b = dir.appendingPathComponent(".claude-2")
        try FileManager.default.createDirectory(at: a, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: b, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: a.appendingPathComponent("settings.json"))
        try FileManager.default.createSymbolicLink(atPath: b.appendingPathComponent("settings.json").path,
                                                   withDestinationPath: a.appendingPathComponent("settings.json").path)
        let dirs = [CLIConfigDir(dir: a, isDefault: true), CLIConfigDir(dir: b, isDefault: false)]
        XCTAssertTrue(ActivityHookInstaller.sync(on: true, cli: "/x/claude-watch", dirs: dirs).isEmpty)
        XCTAssertTrue(ActivityHookInstaller.isInstalled(settings: b.appendingPathComponent("settings.json")))
        let link = try FileManager.default.destinationOfSymbolicLink(atPath: b.appendingPathComponent("settings.json").path)
        XCTAssertTrue(link.hasSuffix(".claude/settings.json"), "the link stays a link")
        let stop = try XCTUnwrap((JSONSerialization.jsonObject(with: Data(contentsOf: a.appendingPathComponent("settings.json"))) as? [String: Any])?["hooks"] as? [String: Any])["Stop"] as? [Any]
        XCTAssertEqual(stop?.count, 1, "one entry for the shared file")
        XCTAssertTrue(ActivityHookInstaller.sync(on: false, cli: nil, dirs: dirs).isEmpty)
        XCTAssertFalse(ActivityHookInstaller.isInstalled(settings: a.appendingPathComponent("settings.json")))
    }

    func testPromptHookAndActivityHooksDoNotTakeEachOthersEntries() throws {
        try PromptHookInstaller.install(settings: settings, command: PromptHookInstaller.command(cli: "/x/claude-watch", socket: "/s"))
        try ActivityHookInstaller.install(settings: settings, command: cmd)
        try ActivityHookInstaller.remove(settings: settings)
        XCTAssertTrue(PromptHookInstaller.isInstalled(settings: settings))
        try ActivityHookInstaller.install(settings: settings, command: cmd)
        try PromptHookInstaller.remove(settings: settings)
        XCTAssertTrue(ActivityHookInstaller.isInstalled(settings: settings))
    }

    func testTokenFile() {
        let url = dir.appendingPathComponent("hook-token")
        XCTAssertNil(HookToken.read(at: url))
        let t = HookToken.loadOrCreate(at: url)
        XCTAssertEqual(HookToken.loadOrCreate(at: url), t, "kept")
        XCTAssertEqual(HookToken.read(at: url), t)
        let mode = (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) ?? 0
        XCTAssertEqual(mode & 0o077, 0, "owner only")
        XCTAssertTrue(HookToken.matches(t, t))
        XCTAssertFalse(HookToken.matches(nil, t))
        XCTAssertFalse(HookToken.matches(t + "x", t))
    }

    func testForwarderWithoutBridgeIsSilent() {
        let start = Date()
        XCTAssertNil(HookForwarder.post(Data("{}".utf8), port: 1, token: "x"))
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5)
    }
}
