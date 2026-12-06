import XCTest
import WatchProtocol
@testable import WatchBridge
@testable import WatchCore

/// Questions, plans and "always" answered from the phone, end to end through the hook.
final class PromptAnswerTests: XCTestCase {
    let questionInput: [String: Any] = ["questions": [[
        "question": "Which database?", "header": "DB", "multiSelect": false,
        "options": [["label": "Postgres", "description": "Relational"], ["label": "SQLite"]],
    ]]]

    func testQuestionAnswerEchoesInputWithAnswers() throws {
        let r = try PromptBroker.reply(tool: "AskUserQuestion", input: questionInput, suggestions: nil,
                                       decision: .allow, answers: ["Which database?": "SQLite"]).get()
        XCTAssertEqual(r["decision"] as? String, "allow")
        let u = try XCTUnwrap(r["updatedInput"] as? [String: Any])
        XCTAssertEqual(u["answers"] as? [String: String], ["Which database?": "SQLite"])
        XCTAssertNotNil(u["questions"])
    }

    func testQuestionWithoutAnswersOrInputFails() {
        XCTAssertEqual(PromptBroker.reply(tool: "AskUserQuestion", input: questionInput, suggestions: nil,
                                          decision: .allow, answers: nil).failureValue, .noAnswers)
        XCTAssertEqual(PromptBroker.reply(tool: "AskUserQuestion", input: nil, suggestions: nil,
                                          decision: .allow, answers: ["q": "a"]).failureValue, .notAnswerable)
    }

    func testPlanApprovalAndKeepPlanning() throws {
        let ok = try PromptBroker.reply(tool: "ExitPlanMode", input: ["plan": "do it"], suggestions: nil,
                                        decision: .allow, answers: nil).get()
        XCTAssertEqual((ok["updatedInput"] as? [String: Any])?["plan"] as? String, "do it")
        let no = try PromptBroker.reply(tool: "ExitPlanMode", input: ["plan": "do it"], suggestions: nil,
                                        decision: .deny, answers: nil).get()
        XCTAssertEqual(no["decision"] as? String, "deny")
        XCTAssertTrue((no["message"] as? String)?.contains("keep planning") == true)
    }

    func testAlwaysAddsClaudesSuggestions() throws {
        let s: [Any] = [["type": "addRules", "rules": [["toolName": "Bash", "ruleContent": "make:*"]], "behavior": "allow"]]
        let r = try PromptBroker.reply(tool: "Bash", input: nil, suggestions: s, decision: .allowAlways, answers: nil).get()
        XCTAssertEqual((r["updatedPermissions"] as? [Any])?.count, 1)
        let once = try PromptBroker.reply(tool: "Bash", input: nil, suggestions: s, decision: .allow, answers: nil).get()
        XCTAssertNil(once["updatedPermissions"])
    }

    func testHookAnswersAQuestionFromThePhone() throws {
        let path = NSTemporaryDirectory() + "pa-\(UUID().uuidString.prefix(6)).sock"
        let broker = PromptBroker(path: path)
        broker.holdHook = { _ in .hold }
        try broker.start()
        defer { broker.stop() }
        let stdin = try JSONSerialization.data(withJSONObject: [
            "hook_event_name": "PermissionRequest", "session_id": "term-1", "tool_name": "AskUserQuestion",
            "tool_input": questionInput, "tool_use_id": "toolu_q", "cwd": "/tmp",
        ])
        let appeared = expectation(description: "prompt appears")
        broker.onChange = { list in if !list.isEmpty { appeared.fulfill() } }
        var out: Data?
        let done = expectation(description: "hook returned")
        DispatchQueue.global().async {
            out = PromptHook.run(stdin: stdin, socketPath: path, wait: 30, env: [:])
            done.fulfill()
        }
        wait(for: [appeared], timeout: 3)
        broker.onChange = nil
        let p = try XCTUnwrap(broker.prompts.first)
        XCTAssertEqual(p.kind, .question)
        XCTAssertTrue(p.isAnswerable)
        XCTAssertEqual(p.summary, "Which database?")
        XCTAssertEqual(p.questions?.first?.options.map(\.label), ["Postgres", "SQLite"])
        XCTAssertEqual(broker.answer(id: p.id, decision: .allow, answers: nil).failureValue, .noAnswers, "still pending")
        XCTAssertNoThrow(try broker.answer(id: p.id, decision: .allow, answers: ["Which database?": "Postgres"]).get())
        wait(for: [done], timeout: 3)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(out)) as? [String: Any])
        let d = try XCTUnwrap((obj["hookSpecificOutput"] as? [String: Any])?["decision"] as? [String: Any])
        XCTAssertEqual(d["behavior"] as? String, "allow")
        XCTAssertEqual((d["updatedInput"] as? [String: Any])?["answers"] as? [String: String], ["Which database?": "Postgres"])
    }
}

extension Result {
    var failureValue: Failure? { if case .failure(let e) = self { return e }; return nil }
}
