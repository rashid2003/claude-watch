import XCTest
@testable import WatchBridge
import WatchCore

final class PromptBrokerTests: XCTestCase {
    func testRoundTripThroughTheSocket() throws {
        // sun_path is short: keep the socket path small.
        let path = "/tmp/cwpb-\(UUID().uuidString.prefix(6)).sock"
        let broker = PromptBroker(path: path)
        broker.describe = { id in id == "local_1" ? ("Fix bug", "account-1") : nil }
        let appeared = expectation(description: "prompt appears")
        broker.onChange = { list in if !list.isEmpty { appeared.fulfill() } }
        try broker.start()
        defer { broker.stop() }

        var answer: PromptTool.Answer?
        let done = expectation(description: "tool got an answer")
        DispatchQueue.global().async {
            answer = PromptTool.ask(socketPath: path, sessionId: "local_1", tool: "Bash",
                                    input: ["command": "swift build"], toolUseId: "t1")
            done.fulfill()
        }
        wait(for: [appeared], timeout: 3)
        let p = try XCTUnwrap(broker.prompts.first)
        XCTAssertEqual(p.chatTitle, "Fix bug")
        XCTAssertEqual(p.profileId, "account-1")
        XCTAssertEqual(p.source, .headless)
        XCTAssertEqual(p.summary, "swift build")
        broker.onChange = nil
        XCTAssertTrue(broker.answer(id: p.id, allow: true))
        wait(for: [done], timeout: 3)
        XCTAssertEqual(answer, PromptTool.Answer(allow: true, message: nil))
        XCTAssertTrue(broker.prompts.isEmpty)
        XCTAssertFalse(broker.answer(id: p.id, allow: false), "already answered")
    }

    func testNoBrokerMeansDeny() {
        let a = PromptTool.ask(socketPath: "/tmp/nothing-here-\(UUID().uuidString.prefix(4)).sock", sessionId: "s",
                               tool: "Bash", input: [:], toolUseId: nil)
        XCTAssertFalse(a.allow)
    }

    // MARK: Terminal prompt hook

    let hookInput = Data(#"{"hook_event_name":"PermissionRequest","session_id":"term-1","tool_name":"Bash","tool_input":{"command":"make"}}"#.utf8)

    func startBroker(hold: Bool) throws -> (PromptBroker, String) {
        try startBroker { _ in hold ? .hold : .release }
    }

    func startBroker(holdHook: @escaping (String) -> PromptBroker.HookHold) throws -> (PromptBroker, String) {
        let path = "/tmp/cwpb-\(UUID().uuidString.prefix(6)).sock"
        let broker = PromptBroker(path: path)
        broker.describe = { _ in ("Terminal chat", "terminal") }
        broker.holdHook = holdHook
        try broker.start()
        return (broker, path)
    }

    func testHookDefersAtOnceWithoutAPhone() throws {
        let (broker, path) = try startBroker(hold: false)
        defer { broker.stop() }
        let start = Date()
        XCTAssertNil(PromptHook.run(stdin: hookInput, socketPath: path, wait: 60, env: [:]))
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        XCTAssertTrue(broker.prompts.isEmpty)
    }

    func testHookHoldDecision() {
        typealias H = PromptBroker.HookHold
        XCTAssertEqual(H.decide(paired: false, reachable: false, terminalChat: true), .release, "nothing paired: defer at once")
        XCTAssertEqual(H.decide(paired: false, reachable: false, terminalChat: nil), .release)
        XCTAssertEqual(H.decide(paired: true, reachable: true, terminalChat: true), .hold)
        XCTAssertEqual(H.decide(paired: true, reachable: false, terminalChat: true), .hold, "paired, out of reach for now: the push reaches it, and only a held request takes its answer without keys")
        XCTAssertEqual(H.decide(paired: true, reachable: true, terminalChat: nil), .grace, "chat not listed yet")
        XCTAssertEqual(H.decide(paired: true, reachable: false, terminalChat: nil), .grace)
        XCTAssertEqual(H.decide(paired: true, reachable: true, terminalChat: false), .release, "desktop chats ask in their window")
    }

    /// Runs the hook on another thread; `done` is fulfilled with its output.
    func runHook(_ path: String, input: Data? = nil, wait: TimeInterval = 60, done: XCTestExpectation,
                 out: @escaping (Data?) -> Void) {
        let stdin = input ?? hookInput
        DispatchQueue.global().async {
            out(PromptHook.run(stdin: stdin, socketPath: path, wait: wait, env: [:]))
            done.fulfill()
        }
    }

    func testGraceHandsBackToTheTerminalWhenNoPhoneComes() throws {
        let (broker, path) = try startBroker { _ in .grace }
        broker.hookGrace = 1
        defer { broker.stop() }
        let appeared = expectation(description: "prompt shown while it waits")
        appeared.assertForOverFulfill = false
        broker.onChange = { list in if !list.isEmpty { appeared.fulfill() } }
        let done = expectation(description: "hook returned")
        var out: Data? = Data("unset".utf8)
        let start = Date()
        runHook(path, done: done) { out = $0 }
        wait(for: [appeared, done], timeout: 5, enforceOrder: true)
        XCTAssertNil(out, "no decision: the terminal's prompt decides")
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 0.9)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3, "held only for the grace, not the 60 s wait")
        XCTAssertTrue(broker.prompts.isEmpty)
        XCTAssertTrue(broker.tombstones().isEmpty, "handed back, not answered: the transcript copy shows")
    }

    func testPhoneThatComesBackDuringTheGraceAnswers() throws {
        let reachable = NSLock()
        var state = PromptBroker.HookHold.grace
        let (broker, path) = try startBroker { _ in reachable.withLock { state } }
        broker.hookGrace = 30
        var title = "Chat"
        broker.describe = { _ in reachable.withLock { (title, "terminal") } }
        defer { broker.stop() }
        let appeared = expectation(description: "prompt shown")
        appeared.assertForOverFulfill = false
        broker.onChange = { list in if !list.isEmpty { appeared.fulfill() } }
        let done = expectation(description: "hook returned")
        var out: Data?
        runHook(path, done: done) { out = $0 }
        wait(for: [appeared], timeout: 3)
        XCTAssertEqual(broker.prompts.first?.chatTitle, "Chat")
        // The phone reconnects and the chat gets listed.
        let relabeled = expectation(description: "prompt gets the chat's title")
        relabeled.assertForOverFulfill = false
        broker.onChange = { list in if list.first?.chatTitle == "Fix the build" { relabeled.fulfill() } }
        reachable.withLock { state = .hold; title = "Fix the build" }
        wait(for: [relabeled], timeout: 3)
        broker.onChange = nil
        XCTAssertTrue(broker.answer(id: try XCTUnwrap(broker.prompts.first).id, allow: true))
        wait(for: [done], timeout: 3)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(out)) as? [String: Any])
        XCTAssertEqual(((obj["hookSpecificOutput"] as? [String: Any])?["decision"] as? [String: Any])?["behavior"] as? String, "allow")
    }

    func testHeldPromptOutlivesTheGrace() throws {
        let (broker, path) = try startBroker(hold: true)
        broker.hookGrace = 0.2
        defer { broker.stop() }
        let appeared = expectation(description: "prompt shown")
        broker.onChange = { list in if !list.isEmpty { appeared.fulfill() } }
        let done = expectation(description: "hook returned")
        done.isInverted = true
        runHook(path, done: done) { _ in }
        wait(for: [appeared], timeout: 3)
        broker.onChange = nil
        wait(for: [done], timeout: 1)
        XCTAssertEqual(broker.prompts.count, 1, "a reachable phone keeps it for the whole wait")
    }

    func testGraceEndsAtOnceWhenThePhoneIsUnpaired() throws {
        let lock = NSLock()
        var state = PromptBroker.HookHold.grace
        let (broker, path) = try startBroker { _ in lock.withLock { state } }
        broker.hookGrace = 30
        defer { broker.stop() }
        let appeared = expectation(description: "prompt shown")
        appeared.assertForOverFulfill = false
        broker.onChange = { list in if !list.isEmpty { appeared.fulfill() } }
        let done = expectation(description: "hook returned")
        runHook(path, done: done) { _ in }
        wait(for: [appeared], timeout: 3)
        broker.onChange = nil
        lock.withLock { state = .release }
        wait(for: [done], timeout: 3)
        XCTAssertTrue(broker.prompts.isEmpty)
    }

    func testUnlistedChatGoesByItsFolder() throws {
        let (broker, path) = try startBroker(hold: true)
        broker.describe = { _ in nil }
        defer { broker.stop() }
        let appeared = expectation(description: "prompt shown")
        broker.onChange = { list in if !list.isEmpty { appeared.fulfill() } }
        let input = Data(#"{"hook_event_name":"PermissionRequest","session_id":"term-9","cwd":"/Users/me/Development/claude-watch","tool_name":"Bash","tool_input":{"command":"make"}}"#.utf8)
        let done = expectation(description: "hook returned")
        runHook(path, input: input, done: done) { _ in }
        wait(for: [appeared], timeout: 3)
        broker.onChange = nil
        XCTAssertEqual(broker.prompts.first?.chatTitle, "claude-watch")
        XCTAssertTrue(broker.release(id: try XCTUnwrap(broker.prompts.first).id))
        wait(for: [done], timeout: 3)
    }

    /// A permission asked inside a sub-agent: shown on the parent chat, named after the sub-agent, answerable as usual.
    func testSubagentPromptIsLabelledAndAnswerable() throws {
        let (broker, path) = try startBroker(hold: true)
        broker.describe = { _ in (title: "watch", profileId: "cli") }
        defer { broker.stop() }
        let appeared = expectation(description: "prompt shown")
        broker.onChange = { list in if !list.isEmpty { appeared.fulfill() } }
        let input = Data(#"{"hook_event_name":"PermissionRequest","session_id":"term-9","cwd":"/tmp","tool_name":"Bash","tool_input":{"command":"rm -rf build"},"agent_id":"a1","agent_type":"Explore"}"#.utf8)
        let done = expectation(description: "hook returned")
        var out: Data?
        runHook(path, input: input, done: done) { out = $0 }
        wait(for: [appeared], timeout: 3)
        broker.onChange = nil
        let p = try XCTUnwrap(broker.prompts.first)
        XCTAssertEqual(p.chatId, "term-9")
        XCTAssertEqual(p.agent, "Explore")
        XCTAssertTrue(p.isAnswerable)
        XCTAssertTrue(broker.answer(id: p.id, allow: true))
        wait(for: [done], timeout: 3)
        XCTAssertTrue(String(decoding: out ?? Data(), as: UTF8.self).contains("allow"))
    }

    // MARK: Why a transcript copy can't be answered

    func testHookReason() {
        typealias B = PromptBroker
        XCTAssertEqual(B.hookReason(outcome: .noPhone, hookInstalled: true, age: 1), ViewOnlyReason.noPhone)
        XCTAssertEqual(B.hookReason(outcome: .timedOut, hookInstalled: true, age: 400), ViewOnlyReason.timedOut)
        XCTAssertNil(B.hookReason(outcome: .held, hookInstalled: true, age: 60), "the hook's own prompt replaces the copy")
        XCTAssertNil(B.hookReason(outcome: .handedBack, hookInstalled: true, age: 60))
        XCTAssertNil(B.hookReason(outcome: nil, hookInstalled: true, age: 1), "the hook may still be on its way")
        XCTAssertEqual(B.hookReason(outcome: nil, hookInstalled: true, age: 10), ViewOnlyReason.beforeHook)
        XCTAssertEqual(B.hookReason(outcome: nil, hookInstalled: false, age: 10), ViewOnlyReason.hookOff)
    }

    let questionInput = Data(#"{"hook_event_name":"PermissionRequest","session_id":"term-1","tool_name":"ExitPlanMode","tool_use_id":"toolu_p","tool_input":{"plan":"x"}}"#.utf8)

    func testHookOutcomeIsRemembered() throws {
        // Deferred at once: no phone.
        var (broker, path) = try startBroker(hold: false)
        XCTAssertNil(PromptHook.run(stdin: questionInput, socketPath: path, wait: 60, env: [:]))
        XCTAssertEqual(broker.hookOutcome(chatId: "term-1", toolUseId: "toolu_p"), .noPhone)
        XCTAssertNil(broker.hookOutcome(chatId: "term-1", toolUseId: "toolu_other"))
        XCTAssertNil(broker.hookOutcome(chatId: "term-1", toolUseId: "toolu_p", now: Date().addingTimeInterval(PromptBroker.tombstoneLife + 1)))
        broker.stop()

        // The grace ran out.
        (broker, path) = try startBroker { _ in .grace }
        broker.hookGrace = 0.3
        XCTAssertNil(PromptHook.run(stdin: questionInput, socketPath: path, wait: 60, env: [:]))
        XCTAssertEqual(broker.hookOutcome(chatId: "term-1", toolUseId: "toolu_p"), .noPhone)
        broker.stop()

        // The wait ran out.
        (broker, path) = try startBroker(hold: true)
        XCTAssertNil(PromptHook.run(stdin: questionInput, socketPath: path, wait: 1, env: [:]))
        XCTAssertEqual(broker.hookOutcome(chatId: "term-1", toolUseId: "toolu_p"), .timedOut)
        broker.stop()

        // Held, then answered on the phone.
        (broker, path) = try startBroker(hold: true)
        defer { broker.stop() }
        let appeared = expectation(description: "prompt shown")
        broker.onChange = { list in if !list.isEmpty { appeared.fulfill() } }
        let done = expectation(description: "hook returned")
        runHook(path, input: questionInput, done: done) { _ in }
        wait(for: [appeared], timeout: 3)
        broker.onChange = nil
        XCTAssertEqual(broker.hookOutcome(chatId: "term-1", toolUseId: "toolu_p"), .held)
        XCTAssertTrue(broker.answer(id: try XCTUnwrap(broker.prompts.first).id, allow: true))
        wait(for: [done], timeout: 3)
        XCTAssertEqual(broker.hookOutcome(chatId: "term-1", toolUseId: "toolu_p"), .answered)
    }

    func testHookGetsThePhonesAnswer() throws {
        let (broker, path) = try startBroker(hold: true)
        defer { broker.stop() }
        let appeared = expectation(description: "prompt appears")
        broker.onChange = { list in if !list.isEmpty { appeared.fulfill() } }
        var out: Data?
        let done = expectation(description: "hook returned")
        DispatchQueue.global().async {
            out = PromptHook.run(stdin: self.hookInput, socketPath: path, wait: 60, env: [:])
            done.fulfill()
        }
        wait(for: [appeared], timeout: 3)
        broker.onChange = nil
        let p = try XCTUnwrap(broker.prompts.first)
        XCTAssertTrue(PromptBroker.isHook(p.id))
        XCTAssertEqual(p.chatId, "term-1")
        XCTAssertEqual(p.source, .headless)
        XCTAssertEqual(p.summary, "make")
        XCTAssertTrue(broker.answer(id: p.id, allow: false, message: "nope"))
        wait(for: [done], timeout: 3)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(out)) as? [String: Any])
        let d = (obj["hookSpecificOutput"] as? [String: Any])?["decision"] as? [String: Any]
        XCTAssertEqual(d?["behavior"] as? String, "deny")
        XCTAssertEqual(d?["message"] as? String, "nope")
    }

    func testHookTimesOutToNoDecision() throws {
        let (broker, path) = try startBroker(hold: true)
        defer { broker.stop() }
        let start = Date()
        XCTAssertNil(PromptHook.run(stdin: hookInput, socketPath: path, wait: 1, env: [:]))
        XCTAssertLessThan(Date().timeIntervalSince(start), 4)
        XCTAssertTrue(broker.prompts.isEmpty)
    }

    func testReleasedHookPromptFallsThrough() throws {
        let (broker, path) = try startBroker(hold: true)
        defer { broker.stop() }
        let appeared = expectation(description: "prompt appears")
        broker.onChange = { list in if !list.isEmpty { appeared.fulfill() } }
        var out: Data? = Data("unset".utf8)
        let done = expectation(description: "hook returned")
        DispatchQueue.global().async {
            out = PromptHook.run(stdin: self.hookInput, socketPath: path, wait: 60, env: [:])
            done.fulfill()
        }
        wait(for: [appeared], timeout: 3)
        broker.onChange = nil
        XCTAssertTrue(broker.release(id: try XCTUnwrap(broker.prompts.first).id))
        wait(for: [done], timeout: 3)
        XCTAssertNil(out, "answered in the terminal: no decision")
    }

    func testAskerHangingUpDropsThePrompt() throws {
        let (broker, path) = try startBroker(hold: true)
        defer { broker.stop() }
        let appeared = expectation(description: "prompt appears")
        let gone = expectation(description: "prompt dropped")
        gone.assertForOverFulfill = false
        appeared.assertForOverFulfill = false
        broker.onChange = { list in if list.isEmpty { gone.fulfill() } else { appeared.fulfill() } }
        let body = try JSONSerialization.data(withJSONObject: ["sessionId": "term-1", "hook": true, "wait": 60])
        // A raw client that sends its request and then closes the connection.
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, b) in Array(path.utf8).enumerated() { buf[i] = b }
        }
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        XCTAssertEqual(ok, 0)
        let line = body + Data([0x0A])
        _ = line.withUnsafeBytes { write(fd, $0.baseAddress, line.count) }
        wait(for: [appeared], timeout: 3)
        close(fd)
        wait(for: [gone], timeout: 3)
        XCTAssertTrue(broker.prompts.isEmpty)
    }

    // MARK: One identity per prompt (tombstones)

    func detectorCopy(_ chat: String, _ useId: String, at: Date = Date()) -> PendingPrompt {
        PendingPrompt(id: chat + "/" + useId, chatId: chat, profileId: "terminal", chatTitle: "Terminal chat",
                      toolName: "AskUserQuestion", summary: "Which one?", detail: nil, source: .desktop, kind: .question,
                      at: at, canAllowAlways: false)
    }

    func testAnsweredHookPromptTombstonesItsTranscriptCopy() throws {
        let (broker, path) = try startBroker(hold: true)
        defer { broker.stop() }
        let appeared = expectation(description: "prompt appears")
        broker.onChange = { list in if !list.isEmpty { appeared.fulfill() } }
        let input = Data(#"{"hook_event_name":"PermissionRequest","session_id":"term-1","tool_name":"Bash","tool_use_id":"toolu_7","tool_input":{"command":"make"}}"#.utf8)
        let done = expectation(description: "hook returned")
        DispatchQueue.global().async {
            _ = PromptHook.run(stdin: input, socketPath: path, wait: 60, env: [:])
            done.fulfill()
        }
        wait(for: [appeared], timeout: 3)
        broker.onChange = nil
        let copy = detectorCopy("term-1", "toolu_7"), other = detectorCopy("term-1", "toolu_8"),
            elsewhere = detectorCopy("term-2", "toolu_7")
        XCTAssertFalse(broker.isAnswered(copy), "not answered yet")
        XCTAssertTrue(broker.answer(id: try XCTUnwrap(broker.prompts.first).id, allow: true))
        wait(for: [done], timeout: 3)
        XCTAssertTrue(broker.isAnswered(copy), "the transcript's copy of the answered call stays hidden")
        XCTAssertFalse(broker.isAnswered(other), "another call of the same chat still shows")
        XCTAssertFalse(broker.isAnswered(elsewhere))
        XCTAssertEqual(broker.removingAnswered([copy, other, elsewhere]).map(\.id), [other.id, elsewhere.id])
        XCTAssertTrue(broker.tombstones(now: Date().addingTimeInterval(PromptBroker.tombstoneLife + 1)).isEmpty, "expires")
    }

    func testReleasedHookPromptLeavesItsCopyVisible() throws {
        let (broker, path) = try startBroker(hold: true)
        defer { broker.stop() }
        let appeared = expectation(description: "prompt appears")
        broker.onChange = { list in if !list.isEmpty { appeared.fulfill() } }
        let done = expectation(description: "hook returned")
        DispatchQueue.global().async {
            _ = PromptHook.run(stdin: self.hookInput, socketPath: path, wait: 60, env: [:])
            done.fulfill()
        }
        wait(for: [appeared], timeout: 3)
        broker.onChange = nil
        XCTAssertTrue(broker.release(id: try XCTUnwrap(broker.prompts.first).id))
        wait(for: [done], timeout: 3)
        XCTAssertTrue(broker.tombstones().isEmpty, "handed back to the terminal: its own prompt decides")
    }

    func testTombstoneWithoutToolUseIdCoversOlderPromptsOfTheChat() {
        let t = PromptBroker.Tombstone(chatId: "c", toolUseId: nil, at: Date(timeIntervalSince1970: 1000), promptId: "k-1")
        XCTAssertTrue(t.covers(detectorCopy("c", "a", at: Date(timeIntervalSince1970: 990))))
        XCTAssertFalse(t.covers(detectorCopy("c", "b", at: Date(timeIntervalSince1970: 1010))), "a newer prompt shows")
        var headless = detectorCopy("c", "a", at: Date(timeIntervalSince1970: 990))
        headless.source = .headless
        XCTAssertFalse(t.covers(headless), "only transcript copies are hidden")
    }
}
