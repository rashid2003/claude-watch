import XCTest
import WatchProtocol
@testable import WatchCore

/// The caches and filters that keep Session Watch light (docs/PERFORMANCE.md): each must give the
/// same answers as the full work it replaces.
final class PerformanceTests: XCTestCase {
    var dir: URL!
    let fm = FileManager.default
    let a = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
    let b = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"

    override func setUp() {
        dir = fm.temporaryDirectory.appendingPathComponent("perf-\(UUID().uuidString)")
        try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? fm.removeItem(at: dir) }

    func touch(_ path: String, _ text: String = "{}\n", age: TimeInterval? = nil) {
        let url = dir.appendingPathComponent(path)
        try! fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! text.write(to: url, atomically: true, encoding: .utf8)
        if let age { try! fm.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path) }
    }

    /// Moves a folder's mtime on, as adding an entry would (tests can be faster than the clock).
    func bump(_ path: String, by s: TimeInterval = 5) {
        let p = dir.appendingPathComponent(path).path
        let m = (try! fm.attributesOfItem(atPath: p)[.modificationDate] as! Date).addingTimeInterval(s)
        try! fm.setAttributes([.modificationDate: m], ofItemAtPath: p)
    }

    // MARK: Throttled

    func testThrottledReadsAtMostOncePerIntervalAndAgainAfterInvalidate() {
        var t = Throttled<Int>(every: 60)
        var reads = 0
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(t.get(now: t0) { reads += 1; return 1 }, 1)
        XCTAssertEqual(t.get(now: t0.addingTimeInterval(59)) { reads += 1; return 2 }, 1, "cached")
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(t.get(now: t0.addingTimeInterval(61)) { reads += 1; return 3 }, 3, "stale: read again")
        t.invalidate()
        XCTAssertEqual(t.get(now: t0.addingTimeInterval(62)) { reads += 1; return 4 }, 4, "invalidated")
        XCTAssertEqual(t.get(now: t0.addingTimeInterval(1)) { reads += 1; return 5 }, 5, "clock went back: read again")
        XCTAssertEqual(reads, 4)
    }

    // MARK: Directory listings

    func testListingIsReusedUntilTheFolderChanges() {
        touch("p/one.jsonl")
        let l = DirectoryListings()
        let path = dir.appendingPathComponent("p").path
        XCTAssertEqual(l.names(path), ["one.jsonl"])
        XCTAssertEqual(l.changes, 1)
        XCTAssertEqual(l.names(path), ["one.jsonl"])
        XCTAssertEqual(l.changes, 1, "same mtime: not listed again")

        touch("p/two.jsonl")
        bump("p")
        XCTAssertEqual(Set(l.names(path)), ["one.jsonl", "two.jsonl"])
        XCTAssertEqual(l.changes, 2)

        try! fm.removeItem(atPath: path)
        XCTAssertEqual(l.names(path), [])
        XCTAssertEqual(l.changes, 3, "a folder that went away counts as a change")
        XCTAssertEqual(l.names(dir.appendingPathComponent("p/one.jsonl").path), [], "not a folder")
    }

    func testFoldersNotVisitedInAPassAreForgotten() {
        touch("x/f"); touch("y/f")
        let l = DirectoryListings()
        l.beginPass(); _ = l.names(dir.appendingPathComponent("x").path); _ = l.names(dir.appendingPathComponent("y").path); l.endPass()
        let before = l.changes
        l.beginPass(); _ = l.names(dir.appendingPathComponent("x").path); l.endPass()
        XCTAssertEqual(l.changes, before + 1)
        l.beginPass(); _ = l.names(dir.appendingPathComponent("y").path); l.endPass()
        XCTAssertEqual(l.changes, before + 3, "y was listed again (and x forgotten)")
    }

    // MARK: Transcript locator

    func paths(_ m: [String: [URL]]) -> [String: [String]] {
        m.mapValues { $0.map { $0.path.replacingOccurrences(of: dir.path + "/", with: "") } }
    }

    func testLocatorFollowsNewTranscriptsSubagentsAndRemovals() {
        touch("c1/projects/-app/\(a).jsonl")
        touch("c1/projects/-app/\(a)/subagents/agent-1.jsonl")
        touch("c1/projects/-app/\(a)/tool-results/x.txt")
        let roots = [dir.appendingPathComponent("c1/projects")]
        let loc = TranscriptLocator()
        let first = loc.locate(roots)
        XCTAssertEqual(paths(first), [a: ["c1/projects/-app/\(a).jsonl", "c1/projects/-app/\(a)/subagents/agent-1.jsonl"]])
        XCTAssertEqual(paths(first), paths(TranscriptScanner.locate(roots)), "same as a fresh walk")
        XCTAssertEqual(paths(loc.locate(roots)), paths(first), "nothing changed")

        touch("c1/projects/-app/\(b).jsonl"); bump("c1/projects/-app")
        touch("c1/projects/-app/\(a)/subagents/agent-2.jsonl"); bump("c1/projects/-app/\(a)/subagents")
        let second = paths(loc.locate(roots))
        XCTAssertEqual(second[b], ["c1/projects/-app/\(b).jsonl"])
        XCTAssertEqual(Set(second[a] ?? []), ["c1/projects/-app/\(a).jsonl", "c1/projects/-app/\(a)/subagents/agent-1.jsonl",
                                               "c1/projects/-app/\(a)/subagents/agent-2.jsonl"])
        XCTAssertEqual(second[a]?.first, "c1/projects/-app/\(a).jsonl", "main transcript first")

        try! fm.removeItem(at: dir.appendingPathComponent("c1/projects/-app/\(a)/subagents"))
        XCTAssertEqual(paths(loc.locate(roots))[a], ["c1/projects/-app/\(a).jsonl"], "removed subagents dropped")
    }

    func testACopiedChatFollowsTheNewerTranscriptEvenWhenNoFolderChanged() {
        touch("c1/projects/-app/\(a).jsonl", age: 600)
        touch("c2/projects/-app/\(a).jsonl", age: 60)
        let roots = [dir.appendingPathComponent("c1/projects"), dir.appendingPathComponent("c2/projects")]
        let loc = TranscriptLocator()
        XCTAssertEqual(paths(loc.locate(roots))[a], ["c2/projects/-app/\(a).jsonl"])
        // c1's copy gets written to (an append changes no folder's mtime).
        try! fm.setAttributes([.modificationDate: Date()], ofItemAtPath: dir.appendingPathComponent("c1/projects/-app/\(a).jsonl").path)
        XCTAssertEqual(paths(loc.locate(roots))[a], ["c1/projects/-app/\(a).jsonl"])
        XCTAssertEqual(paths(loc.locate(Array(roots.suffix(1))))[a], ["c2/projects/-app/\(a).jsonl"], "a dir dropped from the list")
    }

    // MARK: Transcript scanning

    func testNewlineOffsets() {
        XCTAssertEqual(TranscriptScanner.newlines(in: Data("ab\nc\n\nd".utf8)), [2, 4, 5])
        XCTAssertEqual(TranscriptScanner.newlines(in: Data()), [])
        let slice = Data("xx\nab\ncd".utf8).dropFirst(3)   // offsets count from the slice's start
        XCTAssertEqual(TranscriptScanner.newlines(in: slice), [2])
    }

    func testIncrementalScanMatchesAFullRead() throws {
        func assistant(_ id: String, _ out: Int, _ ts: String, stop: String = "tool_use") -> String {
            String(decoding: try! JSONSerialization.data(withJSONObject: [
                "type": "assistant", "timestamp": ts,
                "message": ["id": id, "model": "claude", "stop_reason": stop,
                            "usage": ["input_tokens": 10, "output_tokens": out]]] as [String: Any]), as: UTF8.self)
        }
        let now = Date()
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let ts = iso.string(from: now.addingTimeInterval(-60))
        let lines = [assistant("m1", 5, ts), assistant("m1", 7, ts), assistant("m2", 3, ts, stop: "end_turn")]
        let path = "c/projects/-app/\(a).jsonl"
        let session = SessionInfo(id: "local_x", cliSessionId: a, priorCliSessionIds: [], profileId: "default", accountUuid: "u",
                                  title: "t", cwd: "/", model: nil, permissionMode: nil, lastActivityAt: now, isArchived: false,
                                  desktopError: nil, desktopErrorAt: nil, hasPendingPermission: false)
        func scanner(_ name: String) -> TranscriptScanner {
            let s = TranscriptScanner(cacheURL: dir.appendingPathComponent(name), projectsDir: dir.appendingPathComponent("c/projects"))
            return s
        }
        // Written in two goes (the second line arriving half at first) vs all at once.
        touch(path, lines[0] + "\n" + String(lines[1].prefix(15)))
        let inc = scanner("inc.json")
        inc.scan(sessions: [session], now: now)
        let h = try FileHandle(forWritingTo: dir.appendingPathComponent(path))
        h.seekToEndOfFile(); h.write(Data((String(lines[1].dropFirst(15)) + "\n" + lines[2] + "\n").utf8)); try h.close()
        inc.scan(sessions: [session], now: now)

        let full = scanner("full.json")
        full.scan(sessions: [session], now: now)
        XCTAssertEqual(inc.buckets(for: "local_x").sum(from: .distantPast), full.buckets(for: "local_x").sum(from: .distantPast))
        XCTAssertEqual(full.buckets(for: "local_x").sum(from: .distantPast).raw, 10 + 7 + 10 + 3, "a streamed response counts once")
        XCTAssertEqual(inc.tail(for: session).last, .assistantDone)
        XCTAssertEqual(inc.tail(for: session), full.tail(for: session))
    }

    // MARK: Transcript meta

    func testMetaReadsOnlyWhatMattersButFindsEverything() {
        func line(_ o: [String: Any]) -> String {
            String(decoding: try! JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]), as: UTF8.self)
        }
        let tool = line(["type": "user", "cwd": "/w", "entrypoint": "cli",
                         "message": ["role": "user", "content": [["type": "tool_result", "content": "a summary of things"]]]])
        let noise = line(["type": "assistant", "message": ["content": [["type": "text", "text": String(repeating: "x", count: 900)]]]])
        var lines = [line(["type": "queue-operation"]),
                     tool,
                     line(["type": "user", "isMeta": true, "message": ["content": "<reminder>"]]),
                     line(["type": "user", "cwd": "/w", "entrypoint": "cli", "message": ["role": "user", "content": "Ship the thing"]]),
                     line(["type": "summary", "summary": "Head summary"])]
        lines += Array(repeating: noise, count: 600)                    // past the 64 KB head and the 256 KB tail window
        lines += [line(["type": "ai-title", "aiTitle": "Tail title"])]
        lines += Array(repeating: noise, count: 10)
        touch("t.jsonl", lines.joined(separator: "\n") + "\n")
        let url = dir.appendingPathComponent("t.jsonl")
        let size = FileStat.get(url.path)!.size
        XCTAssertGreaterThan(size, 320 << 10)
        let m = TerminalSessionIndex.readMeta(url, size: size)
        XCTAssertEqual(m.entrypoint, "cli")
        XCTAssertEqual(m.cwd, "/w")
        XCTAssertEqual(m.firstPrompt, "Ship the thing")
        XCTAssertTrue(m.hasUser)
        XCTAssertEqual(m.title, "Tail title", "an AI title beats a summary")

        // A tail cut mid-line, and a custom title beating the rest.
        touch("u.jsonl", ([line(["type": "user", "entrypoint": "cli", "message": ["content": "hi"]]),
                           line(["type": "custom-title", "customTitle": "Mine"]),
                           line(["type": "agent-name", "agentName": "Agent"])].joined(separator: "\n")) + "\n{\"type\":\"ai-ti")
        let u = dir.appendingPathComponent("u.jsonl")
        let mu = TerminalSessionIndex.readMeta(u, size: FileStat.get(u.path)!.size)
        XCTAssertEqual(mu.title, "Mine")
        XCTAssertEqual(mu.firstPrompt, "hi")
    }

    // MARK: Process listing

    func testOnlyClaudeNamedProcessesHaveTheirArgumentsRead() {
        for n in ["claude", "Claude", "claude.exe", "Claude Helper (R"] { XCTAssertTrue(Runners.isClaudeName(n), n) }
        for n in ["clang", "ClassKitAppInten", "node", "", "my-claude"] { XCTAssertFalse(Runners.isClaudeName(n), n) }
        let procs = Runners.allProcs()
        XCTAssertTrue(procs.contains { $0.pid == getpid() }, "lists this process")
        XCTAssertFalse(procs.contains { $0.comm.isEmpty })
    }

    // MARK: Buddy pacing

    func testBuddyOnlyMovesWhileWalkingOrSettlingAndSleepsSlowly() {
        XCTAssertTrue(BuddyPacing.petMoves(mood: .busy, walks: true, offset: 0))
        XCTAssertFalse(BuddyPacing.petMoves(mood: .busy, walks: false, offset: 0))
        XCTAssertFalse(BuddyPacing.petMoves(mood: .sleeping, walks: true, offset: 0))
        XCTAssertTrue(BuddyPacing.petMoves(mood: .sleeping, walks: true, offset: 12), "eases back home")
        XCTAssertFalse(BuddyPacing.petMoves(mood: .needsYou, walks: true, offset: 0.2))
        XCTAssertLessThanOrEqual(BuddyPacing.petFrame(.sleeping), 1.0 / 5, "still animates while asleep")
        for m in BuddyMood.allCases {
            XCTAssertGreaterThanOrEqual(BuddyPacing.petFrame(m), 1.0 / 30, "never above 30 fps")
            XCTAssertGreaterThanOrEqual(BuddyPacing.dockFrame(.sleeping), BuddyPacing.dockFrame(m))
            XCTAssertGreaterThanOrEqual(BuddyPacing.menuBarFrame(.sleeping), BuddyPacing.menuBarFrame(m))
        }
    }

    func testProcessIdentityIsReadOncePerProcessLife() {
        var cache = ProcIdentityCache()
        var reads = 0
        let start = Date(timeIntervalSince1970: 1000), now = Date(timeIntervalSince1970: 2000)
        let read = { () -> ProcIdentity in reads += 1; return ProcIdentity(path: "/bin/p\(reads)", name: "p\(reads)", responsible: nil) }
        let p = ProcessTree.Proc(pid: 42, ppid: 1, startedAt: start)
        XCTAssertEqual(cache.get(p, now: now, read: read).name, "p1")
        XCTAssertEqual(cache.get(p, now: now.addingTimeInterval(60), read: read).name, "p1", "same process: cached")
        XCTAssertEqual(reads, 1)
        let reused = ProcessTree.Proc(pid: 42, ppid: 1, startedAt: start.addingTimeInterval(5))
        XCTAssertEqual(cache.get(reused, now: now.addingTimeInterval(61), read: read).name, "p2", "a reused pid is read again")
        XCTAssertEqual(cache.get(reused, now: now.addingTimeInterval(61 + ProcIdentityCache.maxAge), read: read).name, "p3",
                       "and again after maxAge, in case it exec'd")
        cache.keep([])
        XCTAssertEqual(cache.count, 0, "gone processes are forgotten")
    }

    func testProcessScanStillReadsPathsAndNames() {
        let me = ProcessScan().sample().first { $0.0.pid == getpid() }?.0
        XCTAssertNotNil(me)
        XCTAssertFalse(me!.path.isEmpty)
        XCTAssertEqual(me!.name, (me!.path as NSString).lastPathComponent)
    }

    func testLauncherScriptIsDecompiledOnlyWhenItChanges() {
        touch("A.app/main.scpt")
        let script = dir.appendingPathComponent("A.app/main.scpt").path
        let cache = LauncherScriptCache()
        var runs = 0
        let src = "set dataDir to \"/Users/r/Claude-Profiles/.engines/x\"\nset d to \"/Users/r/Claude-Profiles/claude-2\""
        let decompile = { (_: String) -> String? in runs += 1; return src }
        XCTAssertEqual(cache.profileId(script: script, decompile: decompile), "claude-2", "skips the hidden .engines path")
        XCTAssertEqual(cache.profileId(script: script, decompile: decompile), "claude-2")
        XCTAssertEqual(runs, 1)
        bump("A.app/main.scpt")
        _ = cache.profileId(script: script, decompile: decompile)
        XCTAssertEqual(runs, 2, "an edited launcher is read again")
        XCTAssertNil(cache.profileId(script: script + ".missing", decompile: decompile))
    }
}
