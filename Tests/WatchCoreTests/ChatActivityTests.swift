import XCTest
import WatchProtocol
@testable import WatchCore

/// "A chat is done but it shows working": a finished turn must read as idle, whatever Claude Code
/// writes after it or says in its session registry.
final class ChatActivityTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_796_509_000)

    private func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: d)
    }

    private func tail(_ lines: [String]) -> TranscriptTail {
        let scanner = TranscriptScanner(cacheURL: URL(fileURLWithPath: "/dev/null"), projectsDir: URL(fileURLWithPath: "/nonexistent"))
        var st = FileScanState()
        var b = TokenBuckets()
        for l in lines { scanner.processLine(Data(l.utf8), state: &st, buckets: &b, horizon: .distantPast) }
        return st.tail
    }

    private func prompt(_ text: String, at: Date) -> String {
        #"{"parentUuid":null,"isSidechain":false,"type":"user","message":{"role":"user","content":"\#(text)"},"uuid":"u1","timestamp":"\#(iso(at))"}"#
    }
    private func toolUse(at: Date) -> String {
        #"{"parentUuid":"u1","isSidechain":false,"type":"assistant","message":{"model":"claude-opus-5-5","id":"msg_1","role":"assistant","content":[{"type":"tool_use","id":"toolu_1","name":"Bash","input":{"command":"ls"}}],"stop_reason":"tool_use","usage":{"input_tokens":1,"output_tokens":1}},"uuid":"a1","timestamp":"\#(iso(at))"}"#
    }
    private func answer(at: Date) -> String {
        #"{"parentUuid":"u1","isSidechain":false,"type":"assistant","message":{"model":"claude-opus-5-5","id":"msg_2","role":"assistant","content":[{"type":"text","text":"Started two agents; I'll report back."}],"stop_reason":"end_turn","usage":{"input_tokens":1,"output_tokens":1}},"uuid":"a2","timestamp":"\#(iso(at))"}"#
    }
    /// A background agent's notice that Claude Code records after the turn without starting a new one
    /// (as in ~/.claude-3/projects/-Users-rashid-Development-tubre/5596c276-….jsonl).
    private func transcriptOnlyNotification(at: Date) -> String {
        #"{"parentUuid":"a2","isSidechain":false,"type":"user","message":{"role":"user","content":"<task-notification>\n<task-id>ac35c18efb544e90a</task-id>\n<status>completed</status>\n</task-notification>"},"uuid":"u2","timestamp":"\#(iso(at))","origin":{"kind":"task-notification"},"promptSource":"system","queueTranscriptOnly":true,"entrypoint":"cli"}"#
    }
    /// A notification that does start a turn (no `queueTranscriptOnly`).
    private func notificationTurn(at: Date) -> String {
        #"{"parentUuid":"a2","isSidechain":false,"type":"user","message":{"role":"user","content":"<task-notification>\n<task-id>ac35c18efb544e90a</task-id>\n<status>completed</status>\n</task-notification>"},"uuid":"u3","timestamp":"\#(iso(at))","origin":{"kind":"task-notification"},"promptSource":"system","turnOrigin":"task_notification"}"#
    }
    private func interrupt(_ text: String, at: Date) -> String {
        #"{"parentUuid":"a1","isSidechain":false,"type":"user","message":{"role":"user","content":[{"type":"text","text":"\#(text)"}]},"uuid":"u4","timestamp":"\#(iso(at))"}"#
    }

    private func session() -> SessionInfo {
        SessionInfo(id: "c1", cliSessionId: "c1", priorCliSessionIds: [], profileId: "cli", accountUuid: "a",
                    title: "tubre", cwd: "/tmp", model: nil, permissionMode: nil, lastActivityAt: t0, isArchived: false,
                    desktopError: nil, desktopErrorAt: nil, hasPendingPermission: false)
    }

    // MARK: transcript tail

    func testTranscriptOnlyNotificationAfterTheAnswerLeavesTheTurnDone() {
        let t = tail([prompt("build it", at: t0), answer(at: t0 + 60), transcriptOnlyNotification(at: t0 + 120)])
        XCTAssertEqual(t.last, .assistantDone)
        XCTAssertEqual(Monitor.activity(session: session(), tail: t, transcriptMtime: t0 + 120, now: t0 + 200), .idle)
    }

    func testNotificationThatStartsATurnIsWorking() {
        let t = tail([prompt("build it", at: t0), answer(at: t0 + 60), notificationTurn(at: t0 + 120)])
        XCTAssertEqual(t.last, .userPrompt)
        XCTAssertEqual(Monitor.activity(session: session(), tail: t, transcriptMtime: t0 + 120, now: t0 + 200), .working)
    }

    func testEscInterruptEndsTheTurn() {
        for text in ["[Request interrupted by user]", "[Request interrupted by user for tool use]"] {
            let t = tail([prompt("build it", at: t0), toolUse(at: t0 + 5), interrupt(text, at: t0 + 10)])
            XCTAssertEqual(t.last, .assistantDone, text)
            XCTAssertEqual(Monitor.activity(session: session(), tail: t, transcriptMtime: t0 + 10, now: t0 + 60), .idle, text)
        }
    }

    func testPromptAfterInterruptIsWorkingAgain() {
        let t = tail([toolUse(at: t0), interrupt("[Request interrupted by user]", at: t0 + 10), prompt("go on", at: t0 + 20)])
        XCTAssertEqual(t.last, .userPrompt)
    }

    // MARK: process and registry on top of the transcript

    func testBusyRegistryAfterTheAnswerIsIdle() {
        // Claude Code keeps the registry "busy" while background agents run after end_turn.
        let done = TranscriptTail(last: .assistantDone, lastAt: t0)
        XCTAssertEqual(Monitor.liveActivity(.idle, tail: done, live: true, registryIdle: false, registryBusy: true, now: t0 + 2400), .idle)
        XCTAssertEqual(Monitor.liveActivity(.idle, tail: done, live: true, registryIdle: false, registryBusy: true, now: t0 + 60), .idle)
    }

    func testBusyRegistryMidTurnIsWorking() {
        // A long tool call: the transcript is quiet, the registry says busy.
        let tool = TranscriptTail(last: .assistantTool, lastAt: t0)
        XCTAssertEqual(Monitor.liveActivity(.idle, tail: tool, live: true, registryIdle: false, registryBusy: true, now: t0 + 3600), .working)
        XCTAssertEqual(Monitor.liveActivity(.idle, tail: TranscriptTail(), live: true, registryIdle: false, registryBusy: true, now: t0), .working)
    }

    func testLiveProcessAfterAnApiErrorIsIdle() {
        let err = TranscriptTail(last: .apiError, lastAt: t0)
        XCTAssertEqual(Monitor.liveActivity(.idle, tail: err, live: true, registryIdle: false, registryBusy: false, now: t0 + 700), .idle)
        XCTAssertEqual(Monitor.liveActivity(.idle, tail: err, live: true, registryIdle: false, registryBusy: true, now: t0 + 700), .idle)
    }

    func testLiveProcessMidTurnStaysWorking() {
        let tool = TranscriptTail(last: .toolResult, lastAt: t0)
        XCTAssertEqual(Monitor.liveActivity(.idle, tail: tool, live: true, registryIdle: false, registryBusy: false, now: t0 + 900), .working)
        XCTAssertEqual(Monitor.liveActivity(.idle, tail: tool, live: true, registryIdle: true, registryBusy: false, now: t0 + 900), .idle,
                       "the registry says idle")
        XCTAssertEqual(Monitor.liveActivity(.idle, tail: tool, live: false, registryIdle: false, registryBusy: false, now: t0 + 900), .idle)
        XCTAssertEqual(Monitor.liveActivity(.waiting, tail: tool, live: true, registryIdle: false, registryBusy: true, now: t0), .waiting)
    }

    func testLastUsedIsTheNewestMessageNotTheFilesDate() {
        let opened = Date(timeIntervalSince1970: 10_000), message = Date(timeIntervalSince1970: 1_000)
        var s = session()
        s.lastActivityAt = opened
        s.isTerminal = true
        XCTAssertEqual(Monitor.lastUsed(s, lastMessageAt: message), message)
        XCTAssertEqual(Monitor.lastUsed(s, lastMessageAt: nil), opened)
        // A desktop chat's record says when it was used; a newer turn run from the phone still counts.
        s.isTerminal = nil
        XCTAssertEqual(Monitor.lastUsed(s, lastMessageAt: message), opened)
        XCTAssertEqual(Monitor.lastUsed(s, lastMessageAt: opened + 60), opened + 60)
    }
}
