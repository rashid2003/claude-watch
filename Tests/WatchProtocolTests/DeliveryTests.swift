import XCTest
@testable import WatchProtocol

/// What the phone tells the user about an action that didn't take effect, and which other ways it offers.
final class DeliveryTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_796_000_000)

    func prompt(_ id: String, chat: String = "c1", tool: String = "Bash", kind: PendingPrompt.Kind = .permission,
                source: PendingPrompt.Source = .desktop) -> PendingPrompt {
        PendingPrompt(id: id, chatId: chat, profileId: "terminal:claude", chatTitle: "t", toolName: tool, summary: "swift build",
                      source: source, kind: kind, at: t0)
    }

    func testEveryIssueIsFoundAgainFromItsReasonWithOrWithoutDetail() {
        for issue in DeliveryIssue.allCases {
            XCTAssertEqual(DeliveryIssue(reason: issue.reason), issue, "\(issue)")
            XCTAssertEqual(DeliveryIssue(reason: issue.reason(detail: "iTerm2 said: no")), issue, "\(issue) with detail")
            XCTAssertFalse(issue.reason.isEmpty)
            XCTAssertFalse(issue.advice.isEmpty, "\(issue) says what to do now")
        }
        XCTAssertNil(DeliveryIssue(reason: "Pressed the key, but the prompt is still showing in the terminal"), "older Macs' text: shown as is")
        XCTAssertNil(DeliveryIssue(reason: nil))
        XCTAssertNil(DeliveryIssue(reason: ""))
    }

    func testReasonsAreDistinctAndNoneIsAPrefixOfAnother() {
        let all = DeliveryIssue.allCases
        XCTAssertEqual(Set(all.map(\.reason)).count, all.count)
        for a in all { for b in all where a != b { XCTAssertFalse(b.reason.hasPrefix(a.reason), "\(a) / \(b)") } }
    }

    func testLockedMacOffersTakeOverFirstAndOnlyForTerminals() {
        XCTAssertEqual(DeliveryIssue.macLocked.fallbacks(terminal: true), [.takeOver, .retry])
        XCTAssertEqual(DeliveryIssue.macLocked.fallbacks(terminal: false), [.retry], "a desktop chat can't be taken over")
        XCTAssertEqual(DeliveryIssue.noAccessibility.fallbacks(terminal: true).first, .takeOver)
        XCTAssertEqual(DeliveryIssue.terminalClosed.fallbacks(terminal: true).first, .takeOver)
    }

    func testTransientIssuesRetryFirst() {
        XCTAssertEqual(DeliveryIssue.terminalNotFront.fallbacks(terminal: true), [.retry, .takeOver])
        XCTAssertEqual(DeliveryIssue.notConfirmed.fallbacks(terminal: true), [.retry, .takeOver])
        XCTAssertEqual(DeliveryIssue.desktopUnreachable.fallbacks(terminal: false), [.retry, .openOnMac])
        XCTAssertEqual(DeliveryIssue.newChatNoMessageBox.fallbacks(terminal: false), [.startInBackground, .retry])
    }

    func testStopFallsBackToEndingClaude() {
        XCTAssertEqual(DeliveryIssue.stopFailed.fallbacks(terminal: true), [.retry, .endInTerminal])
        XCTAssertEqual(DeliveryIssue.stopFailed.fallbacks(terminal: false), [.retry])
    }

    func testNothingToOfferWhenNothingFailed() {
        XCTAssertTrue(DeliveryIssue.alreadyAnswered.isBenign)
        XCTAssertEqual(DeliveryIssue.alreadyAnswered.fallbacks(terminal: true), [])
        XCTAssertEqual(DeliveryIssue.alreadyAnswered.fullText, DeliveryIssue.alreadyAnswered.reason)
        XCTAssertEqual(DeliveryIssue.promptChanged.fallbacks(terminal: true), [], "answer the new one instead")
        XCTAssertTrue(DeliveryIssue.macLocked.fullText.hasPrefix(DeliveryIssue.macLocked.reason))
        XCTAssertTrue(DeliveryIssue.macLocked.fullText.hasSuffix(DeliveryIssue.macLocked.advice))
    }

    func testFallbackLabelsAreLowercaseAndExplained() {
        for f in DeliveryFallback.allCases {
            XCTAssertEqual(f.label, f.label.lowercased())
            XCTAssertFalse(f.explanation.isEmpty)
        }
    }

    // MARK: Which prompt an answer is for

    func testAnswerFindsItsOwnPrompt() {
        let p = prompt("c1/toolu_1")
        XCTAssertEqual(PromptMatch.resolve(promptId: "c1/toolu_1", chatId: "c1", prompts: [p], toolUse: { _ in nil }, answeredToolUse: nil),
                       .found(p))
    }

    func testTranscriptIdAnswersTheHookCopyOfTheSameToolCall() {
        // The phone tapped the transcript copy; the prompt hook now holds the same tool call under its own id.
        let hook = prompt("k-1234", source: .headless)
        let tools = ["k-1234": "toolu_1"]
        XCTAssertEqual(PromptMatch.resolve(promptId: "c1/toolu_1", chatId: "c1", prompts: [hook], toolUse: { tools[$0.id] },
                                           answeredToolUse: nil), .found(hook))
    }

    func testHookIdAnswersTheTranscriptCopyAfterTheHookHandedItBack() {
        let copy = prompt("c1/toolu_1")
        XCTAssertEqual(PromptMatch.resolve(promptId: "k-1234", chatId: "c1", prompts: [copy],
                                           toolUse: { PromptMatch.transcriptToolUse($0.id, chatId: $0.chatId) },
                                           answeredToolUse: "toolu_1"), .found(copy))
    }

    func testGonePromptIsAnsweredOrChanged() {
        XCTAssertEqual(PromptMatch.resolve(promptId: "c1/toolu_1", chatId: "c1", prompts: [prompt("c2/toolu_9", chat: "c2")],
                                           toolUse: { _ in nil }, answeredToolUse: nil), .alreadyAnswered, "nothing waits in this chat")
        XCTAssertEqual(PromptMatch.resolve(promptId: "c1/toolu_1", chatId: "c1", prompts: [prompt("c1/toolu_2")],
                                           toolUse: { PromptMatch.transcriptToolUse($0.id, chatId: $0.chatId) }, answeredToolUse: nil),
                       .changed, "a different tool call waits now: this answer isn't for it")
    }

    func testTranscriptToolUse() {
        XCTAssertEqual(PromptMatch.transcriptToolUse("c1/toolu_1", chatId: "c1"), "toolu_1")
        XCTAssertEqual(PromptMatch.transcriptToolUse("c1:toolu_1", chatId: "c1"), "toolu_1")
        XCTAssertNil(PromptMatch.transcriptToolUse("k-1234", chatId: "c1"))
        XCTAssertNil(PromptMatch.transcriptToolUse("c1/", chatId: "c1"))
    }

    // MARK: Take-over

    func testTakeOverPlan() {
        XCTAssertEqual(TakeOverPlan.decide(isTerminalChat: true, runningInBackground: false, terminalPid: 42, text: " go "),
                       .endThenRun(pid: 42, text: "go"))
        XCTAssertEqual(TakeOverPlan.decide(isTerminalChat: true, runningInBackground: false, terminalPid: 42, text: nil),
                       .endThenRun(pid: 42, text: nil), "no text: only end it (a hard stop)")
        XCTAssertEqual(TakeOverPlan.decide(isTerminalChat: true, runningInBackground: false, terminalPid: nil, text: "go"),
                       .endThenRun(pid: nil, text: "go"), "terminal already closed: just continue in the background")
        guard case .refuse = TakeOverPlan.decide(isTerminalChat: true, runningInBackground: false, terminalPid: nil, text: "  ") else {
            return XCTFail("nothing to end, nothing to send")
        }
        guard case .refuse = TakeOverPlan.decide(isTerminalChat: false, runningInBackground: false, terminalPid: nil, text: "go") else {
            return XCTFail("desktop chats aren't taken over")
        }
        guard case .refuse = TakeOverPlan.decide(isTerminalChat: true, runningInBackground: true, terminalPid: nil, text: "go") else {
            return XCTFail("two writers")
        }
    }

    func testTakeOverMessageSaysTheAnswerInWords() {
        let bash = prompt("c1/t")
        XCTAssertTrue(TakeOverMessage.text(for: bash, decision: .allow, answers: nil).contains("Yes: run Bash (swift build)"))
        XCTAssertTrue(TakeOverMessage.text(for: bash, decision: .deny, answers: nil).contains("No: don't run Bash"))
        let plan = prompt("c1/p", tool: "ExitPlanMode", kind: .question)
        XCTAssertTrue(TakeOverMessage.text(for: plan, decision: .allow, answers: nil).contains("approve the plan"))
        XCTAssertTrue(TakeOverMessage.text(for: plan, decision: .deny, answers: nil).contains("Keep planning"))
        let q = prompt("c1/q", tool: "AskUserQuestion", kind: .question)
        XCTAssertTrue(TakeOverMessage.text(for: q, decision: .allow, answers: ["DB?": "Postgres"]).contains("DB? → Postgres"))
        XCTAssertTrue(TakeOverMessage.text(for: q, decision: .allow, answers: nil).hasPrefix(TakeOverMessage.lead))
    }

    // MARK: The phone's outbox

    func testAlreadyAnsweredRefusalCountsAsDone() throws {
        var o = Outbox()
        let cid = LiveID.make()
        let cmd = try LiveCommand(cid: cid, path: "/v1/chats/c1/prompt", body: PromptAnswerBody(requestId: cid, promptId: "c1/t", decision: .allow))
        o.add(cmd, effect: .answer(chatId: "c1", promptId: "c1/t", toolUseId: "t"), online: true, now: t0)
        o.markSent(cid, now: t0)
        o.apply(ack: LiveAck(cid: cid, st: .failed, reason: DeliveryIssue.alreadyAnswered.reason), now: t0)
        XCTAssertEqual(o[cid]?.state, .done, "the prompt is closed: that's what the tap was for")
    }

    func testExplainedRefusalKeepsItsReason() throws {
        var o = Outbox()
        let cid = LiveID.make()
        let cmd = try LiveCommand(cid: cid, path: "/v1/chats/c1/prompt", body: PromptAnswerBody(requestId: cid, promptId: "c1/t", decision: .allow))
        o.add(cmd, effect: .answer(chatId: "c1", promptId: "c1/t", toolUseId: "t"), online: true, now: t0)
        o.markSent(cid, now: t0)
        o.apply(ack: LiveAck(cid: cid, st: .failed, reason: DeliveryIssue.macLocked.reason), now: t0)
        XCTAssertEqual(o[cid]?.state, .failed)
        XCTAssertEqual(DeliveryIssue(reason: o[cid]?.reason), .macLocked)
    }

    func testPhoneWaitsLongerThanTheMacChecks() {
        // The Mac presses (up to ~3 s), waits 15 s for the prompt to close, then reads the terminal: the phone's own
        // "not confirmed" must not fire first, or it calls answers that went through failed.
        XCTAssertGreaterThan(Outbox.answerTimeout, 25)
        XCTAssertEqual(DeliveryIssue(reason: Outbox.reasonStillOpen), .notConfirmed)
    }
}
