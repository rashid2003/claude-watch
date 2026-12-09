import XCTest
import WatchProtocol
@testable import WatchCore

/// Sub-agents (Agent / Task calls): a chat waiting on one is working, a prompt inside one reaches the phone with its
/// name, and its transcript can be read. Fixture `Fixtures/subagents`: a chat that launched a background agent
/// (ccc333, non-interactive) and then two foreground ones at once, "Clean build folder" (aaa111, stuck on a
/// `rm -rf build` permission) and "Map the parser" (bbb222, between tools), laid out as Claude Code writes them.
final class SubagentTests: XCTestCase {
    var dir: URL!
    var main: URL { dir.appendingPathComponent("parent.jsonl") }
    let t0 = TranscriptScanner.parseISO("2026-09-28T20:00:00.000Z")!

    override func setUpWithError() throws {
        let src = try XCTUnwrap(Bundle.module.url(forResource: "subagents", withExtension: nil, subdirectory: "Fixtures"))
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("sub-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: src, to: dir)
        // Every transcript last written a minute after the fixture's last line.
        for f in try FileManager.default.subpathsOfDirectory(atPath: dir.path) where f.hasSuffix(".jsonl") {
            try FileManager.default.setAttributes([.modificationDate: t0.addingTimeInterval(60)],
                                                  ofItemAtPath: dir.appendingPathComponent(f).path)
        }
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func lines(_ url: URL) -> [Data] {
        (try! Data(contentsOf: url)).split(separator: 0x0A).map { Data($0) }
    }

    private func session() -> SessionInfo {
        SessionInfo(id: "c1", cliSessionId: "parent", priorCliSessionIds: [], profileId: "cli", accountUuid: "a",
                    title: "watch", cwd: "/repo", model: nil, permissionMode: nil, lastActivityAt: t0, isArchived: false,
                    desktopError: nil, desktopErrorAt: nil, hasPendingPermission: false)
    }

    // MARK: Files

    func testListsSubagentsFromTheirMetaFiles() {
        let all = Subagents.list(transcript: main)
        XCTAssertEqual(Set(all.map(\.id)), ["aaa111", "bbb222", "ccc333"])
        let clean = Subagents.find(transcript: main, key: "toolu_P1")
        XCTAssertEqual(clean?.id, "aaa111")
        XCTAssertEqual(clean?.label, "Clean build folder")
        XCTAssertEqual(Subagents.find(transcript: main, key: "bbb222")?.label, "Explore: Map the parser")
        XCTAssertEqual(Subagents.find(transcript: main, key: "ccc333")?.nonInteractive, true)
        XCTAssertNil(Subagents.find(transcript: main, key: "nope"))
    }

    func testReadsASubagentsTranscriptAsMessages() {
        let url = Subagents.find(transcript: main, key: "toolu_P1")!.transcript
        let page = Subagents.page(transcript: url, cursor: nil, limit: 50)
        XCTAssertEqual(page.messages.map(\.kind), [.user, .assistant, .tool, .tool])
        XCTAssertEqual(page.messages.first?.text, "remove the build folder")
        XCTAssertEqual(page.messages[2].text, "Read Package.swift")
        XCTAssertEqual(page.messages[2].toolOK, true)
        XCTAssertNil(page.messages[3].toolOK)   // still waiting on you
        XCTAssertNil(page.cursor)

        // Paged from the end: the cursor leads to the messages before.
        let last = Subagents.page(transcript: url, cursor: nil, limit: 2)
        XCTAssertEqual(last.messages.map(\.kind), [.tool, .tool])
        let before = Subagents.page(transcript: url, cursor: last.cursor, limit: 2)
        XCTAssertEqual(before.messages.map(\.kind), [.user, .assistant])
        XCTAssertNil(before.cursor)
    }

    func testTheChatItselfLeavesSubagentLinesOut() {
        // A sub-agent's lines never show as the chat's own messages.
        let msgs = ChatFeed.messages(fromLines: lines(Subagents.find(transcript: main, key: "aaa111")!.transcript))
        XCTAssertTrue(msgs.isEmpty)
    }

    // MARK: Prompts

    func testPermissionInsideAForegroundSubagentIsFound() throws {
        let opens = PromptDetector.openToolUses(url: main)
        XCTAssertEqual(opens.map(\.id), ["toolu_P1", "toolu_P2"])
        // Before: the chat's oldest open call is an Agent call, which never waits on you, so nothing was found.
        XCTAssertFalse(PromptDetector.isWaiting(opens[0], transcriptMtime: t0, childStarts: [], now: t0.addingTimeInterval(600)))

        let w = try XCTUnwrap(PromptDetector.waiting(opens, transcript: main, transcriptMtime: t0.addingTimeInterval(2),
                                                     childStarts: [], now: t0.addingTimeInterval(90)))
        XCTAssertEqual(w.tool.id, "toolu_S2")
        XCTAssertEqual(w.tool.name, "Bash")
        XCTAssertEqual(w.agent?.label, "Clean build folder")
        var p = PromptDetector.prompt(for: session(), tool: w.tool)
        p.agent = w.agent?.label
        XCTAssertEqual(p.chatId, "c1")                    // attributed to the chat that runs the sub-agent
        XCTAssertEqual(p.id, "c1/toolu_S2")
        XCTAssertEqual(p.summary, "Remove build folder: rm -rf build")
        XCTAssertEqual(p.agent, "Clean build folder")
        XCTAssertEqual(p.kind, .permission)
    }

    func testSubagentStillWritingOrRunningAToolIsNotWaiting() {
        let opens = PromptDetector.openToolUses(url: main)
        // Its transcript moved a second ago.
        XCTAssertNil(PromptDetector.waiting(opens, transcript: main, transcriptMtime: t0, childStarts: [],
                                            now: t0.addingTimeInterval(61)))
        // A process started for its Bash call: running, not asking.
        XCTAssertNil(PromptDetector.waiting(opens, transcript: main, transcriptMtime: t0, childStarts: [t0.addingTimeInterval(4.5)],
                                            now: t0.addingTimeInterval(90)))
    }

    func testBackgroundNonInteractiveSubagentsAreNotProbed() {
        // Only the background agent's call is open: Claude Code answers its prompts itself.
        let bg = OpenToolUse(id: "toolu_P3", name: "Agent", fields: [:], at: t0)
        XCTAssertNil(PromptDetector.waiting([bg], transcript: main, transcriptMtime: t0, childStarts: [],
                                            now: t0.addingTimeInterval(600)))
    }

    func testHookPromptFromInsideASubagentIsLabelled() {
        let input: [String: Any] = ["hook_event_name": "PermissionRequest", "session_id": "parent",
                                    "transcript_path": main.path, "cwd": "/repo", "tool_name": "Bash",
                                    "tool_input": ["command": "rm -rf build"], "agent_id": "bbb222", "agent_type": "Explore"]
        XCTAssertEqual(PromptHook.agentLabel(input: input), "Explore: Map the parser")
        XCTAssertEqual(PromptHook.request(input: input, wait: 300)["agent"] as? String, "Explore: Map the parser")
        XCTAssertEqual(PromptHook.request(input: input, wait: 300)["sessionId"] as? String, "parent")

        // The sub-agent's own transcript as the path, and a meta file that's gone: its type still names it.
        var own = input
        own["transcript_path"] = dir.appendingPathComponent("parent/subagents/agent-aaa111.jsonl").path
        own["agent_id"] = "aaa111"; own["agent_type"] = "general-purpose"
        XCTAssertEqual(PromptHook.agentLabel(input: own), "Clean build folder")
        own["agent_id"] = "zzz"; own["agent_type"] = "Plan"
        XCTAssertEqual(PromptHook.agentLabel(input: own), "Plan")

        // The chat's own prompt (and a `--agent` session's main thread, which sends agent_type alone).
        var mainThread = input
        mainThread["agent_id"] = nil
        XCTAssertNil(PromptHook.agentLabel(input: mainThread))
        XCTAssertNil(PromptHook.request(input: mainThread, wait: 300)["agent"])
    }

    // MARK: Activity

    func testChatWaitingOnASubagentStaysWorking() {
        let scanner = TranscriptScanner(cacheURL: URL(fileURLWithPath: "/dev/null"), projectsDir: URL(fileURLWithPath: "/nonexistent"))
        var st = FileScanState()
        var b = TokenBuckets()
        for l in lines(main) { scanner.processLine(l, state: &st, buckets: &b, horizon: .distantPast) }
        XCTAssertEqual(st.tail.last, .assistantTool)
        let later = t0.addingTimeInterval(40 * 60)   // 40 minutes into the sub-agents' run
        // Before: the chat's transcript had been still for 40 minutes, so it read idle (and pushed "finished").
        XCTAssertEqual(Monitor.activity(session: session(), tail: st.tail, transcriptMtime: t0.addingTimeInterval(2), now: later), .idle)
        // A sub-agent wrote a minute ago: working.
        let wrote = later.addingTimeInterval(-60)
        XCTAssertEqual(Monitor.activity(session: session(), tail: st.tail, transcriptMtime: wrote, agentWrite: wrote, now: later), .working)
        // Its transcript quiet for over 10 minutes (and no other sign): idle again.
        let quiet = later.addingTimeInterval(-11 * 60)
        XCTAssertEqual(Monitor.activity(session: session(), tail: st.tail, transcriptMtime: quiet, agentWrite: quiet, now: later), .idle)

        // The brief work names the agents running; "3 agents running" for the working bar.
        let w = st.work!.live(now: t0.addingTimeInterval(90))
        XCTAssertEqual(w.activeAgents.count, 3)
        XCTAssertEqual(w.agentsLine, "3 agents running")
        XCTAssertEqual(w.agents.first { $0.id == "toolu_P3" }?.agentId, "ccc333")   // from the launch result
        XCTAssertEqual(w.agents.first { $0.id == "toolu_P2" }?.title, "Explore · Map the parser")
    }

    func testLastWriteOnlyCountsFilesSinceTheAgentsStarted() {
        XCTAssertEqual(Subagents.lastWrite(transcript: main, since: t0), t0.addingTimeInterval(60))
        XCTAssertNil(Subagents.lastWrite(transcript: main, since: t0.addingTimeInterval(120)))
        XCTAssertNil(Subagents.lastWrite(transcript: dir.appendingPathComponent("other.jsonl"), since: t0))
    }

    func testFollowingSubagentsGivesStepsAndTokensOnce() {
        var p = ChatParser()
        for l in lines(main) { _ = p.consume(l) }
        var feeds = SubagentFeeds(transcript: main)
        feeds.poll(&p.work, now: t0.addingTimeInterval(90))
        var clean = p.work.live(now: t0.addingTimeInterval(90)).agents.first { $0.id == "toolu_P1" }
        XCTAssertEqual(clean?.agentId, "aaa111")
        XCTAssertEqual(clean?.step, "Ran rm -rf build")
        XCTAssertEqual(clean?.steps, 2)
        XCTAssertEqual(clean?.tokens, 1235)
        // A second reader of the same transcripts (the open chat seeded from the scanner) doesn't count them twice.
        var again = SubagentFeeds(transcript: main)
        again.poll(&p.work, now: t0.addingTimeInterval(95))
        clean = p.work.live(now: t0.addingTimeInterval(95)).agents.first { $0.id == "toolu_P1" }
        XCTAssertEqual(clean?.steps, 2)
    }

    func testWorkFromOlderMacsStillDecodes() throws {
        let old = #"{"id":"t","description":"d","status":"running","background":false,"steps":0,"startedAt":0}"#
        let a = try WireCoder.decoder.decode(AgentRun.self, from: Data(old.utf8))
        XCTAssertNil(a.agentId)
        XCTAssertNil(a.tokens)
        let p = #"{"id":"p","chatId":"c","profileId":"x","chatTitle":"t","toolName":"Bash","summary":"s","source":"desktop","kind":"permission","at":0,"canAllowAlways":false}"#
        XCTAssertNil(try WireCoder.decoder.decode(PendingPrompt.self, from: Data(p.utf8)).agent)
    }
}
