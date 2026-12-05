import XCTest
@testable import WatchProtocol

final class QuickAnswerTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func prompt(_ tool: String = "Edit", kind: PendingPrompt.Kind = .permission, viewOnly: Bool? = nil,
                questions: [PromptQuestion]? = nil) -> PendingPrompt {
        PendingPrompt(id: "p", chatId: "c", profileId: "w", chatTitle: "t", toolName: tool, summary: "s", source: .desktop,
                      kind: kind, at: now, viewOnly: viewOnly, questions: questions)
    }

    func choice(_ labels: [String], multi: Bool = false) -> PendingPrompt {
        prompt("AskUserQuestion", kind: .question, viewOnly: false,
               questions: [PromptQuestion(question: "Which database?", options: labels.map { .init(label: $0) }, multiSelect: multi)])
    }

    func testIdentifiersRoundTrip() {
        for a in [QuickAnswer.allow, .deny, .option(0), .option(3)] {
            XCTAssertEqual(QuickAnswer(actionId: a.actionId), a)
            XCTAssertEqual(QuickAnswer(token: a.token), a)
        }
        XCTAssertEqual(QuickAnswer.option(2).actionId, "OPTION_2")
        XCTAssertEqual(QuickAnswer.allow.actionId, "ALLOW", "the existing Allow action")
        XCTAssertNil(QuickAnswer(actionId: "OPTION_4"))
        XCTAssertNil(QuickAnswer(actionId: "OPTION_x"))
        XCTAssertNil(QuickAnswer(actionId: "ALWAYS"), "Always Allow stays the app's own action")
        XCTAssertNil(QuickAnswer(token: "option:-1"))
        XCTAssertNil(QuickAnswer(token: "open"))
    }

    func testChoiceCategoryIsStablePerOptionSet() {
        let a = QuickAnswer.choiceCategory(options: ["Yes", "No"])
        XCTAssertTrue(a.hasPrefix(PushCategory.choice + "."))
        XCTAssertEqual(a, QuickAnswer.choiceCategory(options: ["Yes", "No"]))
        XCTAssertNotEqual(a, QuickAnswer.choiceCategory(options: ["No", "Yes"]))
        XCTAssertNotEqual(QuickAnswer.choiceCategory(options: ["a", "bc"]), QuickAnswer.choiceCategory(options: ["ab", "c"]))
    }

    func testBodyForPrompts() throws {
        XCTAssertEqual(QuickAnswer.allow.body(for: prompt())?.decision, .allow)
        XCTAssertEqual(QuickAnswer.deny.body(for: prompt())?.decision, .deny)
        XCTAssertNil(QuickAnswer.allow.body(for: prompt(viewOnly: true)), "view-only")
        XCTAssertNil(QuickAnswer.option(0).body(for: prompt()))
        let plan = prompt("ExitPlanMode", kind: .question, viewOnly: false)
        XCTAssertEqual(QuickAnswer.deny.body(for: plan)?.decision, .deny, "keep planning")
        XCTAssertNil(QuickAnswer.allow.body(for: prompt("ExitPlanMode", kind: .question)), "older Mac: plans only on the Mac")
        let q = try XCTUnwrap(QuickAnswer.option(1).body(for: choice(["Postgres", "SQLite"])))
        XCTAssertEqual(q.decision, .allow)
        XCTAssertEqual(q.answers, ["Which database?": "SQLite"])
        XCTAssertNil(QuickAnswer.option(2).body(for: choice(["Postgres", "SQLite"])), "no such option")
        XCTAssertNil(QuickAnswer.option(0).body(for: choice(["Postgres", "SQLite"], multi: true)), "multi-select opens the app")
        XCTAssertNil(QuickAnswer.allow.body(for: choice(["Postgres", "SQLite"])), "a question isn't allowed blind")
    }

    func testLongOptionsAreLeftToTheApp() {
        XCTAssertNotNil(choice(["short"]).singleChoice)
        XCTAssertNil(choice([String(repeating: "x", count: 151)]).singleChoice)
        XCTAssertEqual(PushCategory.of(choice([String(repeating: "x", count: 151)])), PushCategory.promptOpen)
    }

    func testBodyForLiveAsks() throws {
        let full = LiveAsk(choice(["Postgres", "SQLite"]), account: "w")
        XCTAssertEqual(QuickAnswer.option(0).body(for: full)?.answers, ["Which database?": "Postgres"])
        var trimmed = full
        trimmed.question = nil
        XCTAssertNil(QuickAnswer.option(0).body(for: trimmed), "question dropped to fit: read it from the Mac")
        let clipped = LiveAsk(choice([String(repeating: "x", count: 60), "B"]), account: "w")
        XCTAssertNil(QuickAnswer.option(1).body(for: clipped), "a clipped label isn't the real answer")
        let perm = LiveAsk(prompt(), account: "w")
        XCTAssertEqual(QuickAnswer.deny.body(for: perm)?.decision, .deny)
        XCTAssertNil(QuickAnswer.option(0).body(for: perm))
        XCTAssertNil(QuickAnswer.allow.body(for: LiveAsk(prompt(viewOnly: true), account: "w")), "open-only")
    }
}
