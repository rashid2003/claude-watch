import XCTest
@testable import WatchProtocol

final class LiveAsksTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func account(_ id: String, name: String) -> AccountStatus {
        AccountStatus(profile: Profile(id: id, name: name, dataDir: URL(fileURLWithPath: "/tmp/" + id)), memberProfileIds: [id],
                      alsoOpenIn: [], accountUuid: nil, running: true, pid: nil, state: .working, limitedUntil: nil,
                      limitKind: nil, fiveHour: LimitForecast(), weekly: LimitForecast(), tokens5h: 0, tokens7d: 0,
                      tokensPerHourNow: 0, sessions: [], retryMode: .ui, lastActiveAt: nil)
    }

    func prompt(_ id: String, chat: String = "c1", tool: String = "Edit", kind: PendingPrompt.Kind = .permission,
                ago: TimeInterval = 0, viewOnly: Bool? = nil, questions: [PromptQuestion]? = nil,
                title: String = "Fix the bug") -> PendingPrompt {
        PendingPrompt(id: id, chatId: chat, profileId: "work", chatTitle: title, toolName: tool, summary: "Sources/App.swift",
                      source: .desktop, kind: kind, at: now.addingTimeInterval(-ago), viewOnly: viewOnly, questions: questions)
    }

    func question(_ n: Int, multi: Bool = false) -> [PromptQuestion] {
        [PromptQuestion(question: "Which database?", options: (0..<n).map { .init(label: "Option \($0)") }, multiSelect: multi)]
    }

    func snap(_ prompts: [PendingPrompt]) -> Snapshot {
        Snapshot(at: now, accounts: [account("work", name: "rashid@lajward.dev (Hamagan)")], queue: [], engineOwner: true,
                 scanning: false, prompts: prompts)
    }

    // MARK: Kinds

    func testKindFollowsWhatTheLockScreenCanAnswer() {
        XCTAssertEqual(LiveAsk(prompt("p"), account: "w").kind, .permission)
        XCTAssertEqual(LiveAsk(prompt("p"), account: "w").summary, "Edit: Sources/App.swift")
        XCTAssertEqual(LiveAsk(prompt("p", viewOnly: true), account: "w").kind, .open, "view-only terminal prompt")
        let plan = LiveAsk(prompt("p", tool: "ExitPlanMode", kind: .question, viewOnly: false), account: "w")
        XCTAssertEqual(plan.kind, .plan)
        XCTAssertEqual(plan.summary, "Plan ready")
        let choice = LiveAsk(prompt("p", tool: "AskUserQuestion", kind: .question, viewOnly: false, questions: question(3)), account: "w")
        XCTAssertEqual(choice.kind, .choice)
        XCTAssertEqual(choice.options, ["Option 0", "Option 1", "Option 2"])
        XCTAssertEqual(choice.question, "Which database?")
        XCTAssertEqual(LiveAsk(prompt("p", tool: "AskUserQuestion", kind: .question, viewOnly: false,
                                      questions: question(3, multi: true)), account: "w").kind, .open, "multi-select")
        XCTAssertEqual(LiveAsk(prompt("p", tool: "AskUserQuestion", kind: .question, viewOnly: false,
                                      questions: question(5)), account: "w").kind, .open, "too many options")
        XCTAssertEqual(LiveAsk(prompt("p", tool: "AskUserQuestion", kind: .question, viewOnly: false,
                                      questions: question(2) + question(2)), account: "w").kind, .open, "two questions")
        XCTAssertEqual(LiveAsk(prompt("p", tool: "AskUserQuestion", kind: .question, questions: question(2)), account: "w").kind,
                       .open, "older Macs: questions only on the Mac")
        XCTAssertNil(LiveAsk(prompt("p", tool: "AskUserQuestion", kind: .question, viewOnly: false, questions: question(3, multi: true)),
                             account: "w").options)
    }

    func testListPutsAnswerableFirstOnePerChatAndCapsAtThree() {
        let ps = [prompt("old-view", chat: "a", ago: 500, viewOnly: true),
                  prompt("b1", chat: "b", ago: 300), prompt("b2", chat: "b", ago: 10),
                  prompt("c", chat: "c", ago: 200), prompt("d", chat: "d", ago: 100), prompt("e", chat: "e", ago: 50)]
        let asks = LiveAsk.list(snap(ps))
        XCTAssertEqual(asks.map(\.id), ["b1", "c", "d"])
        XCTAssertEqual(asks.first?.account, "lajward.dev")
        XCTAssertEqual(LiveAsk.list(snap([prompt("v", viewOnly: true)])).map(\.kind), [.open])
    }

    func testLiveLimitsCarryAsksAndOmitThemWhenNone() throws {
        XCTAssertEqual(LiveLimits(snap([prompt("p")])).asks?.map(\.id), ["p"])
        let empty = LiveLimits(snap([]))
        XCTAssertNil(empty.asks)
        let json = String(decoding: try JSONEncoder().encode(empty), as: UTF8.self)
        XCTAssertFalse(json.contains("asks"))
    }

    func testOldContentStateAndUnknownKindsDecode() throws {
        let old = #"{"accounts":[],"hidden":0,"prompts":1,"working":0,"updated":1800000000}"#
        XCTAssertNil(try JSONDecoder().decode(LiveLimits.self, from: Data(old.utf8)).asks)
        let future = #"{"id":"p","chat":"c","title":"t","account":"a","summary":"s","kind":"somethingNew"}"#
        XCTAssertEqual(try JSONDecoder().decode(LiveAsk.self, from: Data(future.utf8)).kind, .open)
    }

    func testStringsAreClippedToOneLine() {
        let long = String(repeating: "x", count: 200)
        let a = LiveAsk(prompt("p", title: "line one\nline two " + long), account: long)
        XCTAssertTrue(a.title.hasPrefix("line one line two"))
        XCTAssertEqual(a.title.count, 40)
        XCTAssertEqual(a.account.count, 24)
        XCTAssertLessThanOrEqual(a.summary.count, 80)
    }

    func testAnsweringTakesThePromptOff() {
        let l = LiveLimits(snap([prompt("a", chat: "a"), prompt("b", chat: "b")]))
        XCTAssertEqual(l.prompts, 2)
        let one = l.answered("a")
        XCTAssertEqual(one.asks?.map(\.id), ["b"])
        XCTAssertEqual(one.prompts, 1)
        XCTAssertEqual(one.answered("zzz"), one, "unknown prompt: unchanged")
        let none = one.answered("b")
        XCTAssertNil(none.asks)
        XCTAssertEqual(none.prompts, 0)
    }

    // MARK: Size

    /// Worst case: four accounts and three four-option questions in a two-byte script, with long questions.
    func testWorstCaseFitsTheActivityLimit() throws {
        let wide = String(repeating: "پ", count: 300)
        let qs = [PromptQuestion(question: wide, options: (0..<4).map { .init(label: wide + "\($0)") })]
        let prompts = (0..<5).map {
            PendingPrompt(id: "chat-\($0)/toolu_01ABCDEFGHIJKLMNOPQRSTUV", chatId: "local_\(UUID().uuidString)", profileId: "work",
                          chatTitle: wide, toolName: "AskUserQuestion", summary: wide, source: .desktop, kind: .question,
                          at: now, viewOnly: false, questions: qs)
        }
        let accounts = (0..<6).map { account("acct-\($0)", name: "someone@some-long-domain-name-\($0).example.com (An Organisation)") }
        var s = Snapshot(at: now, accounts: accounts, queue: [], engineOwner: true, scanning: false, prompts: prompts)
        s.prompts = prompts.map { var p = $0; p.profileId = "acct-0"; return p }
        let l = LiveLimits(s)
        let size = try JSONEncoder().encode(l).count
        XCTAssertLessThanOrEqual(size, LiveLimits.maxStateBytes)
        XCTAssertFalse(l.asks?.isEmpty ?? true, "still lists something")
    }

    func testFittingDropsQuestionTextsBeforeAsks() throws {
        let q = [PromptQuestion(question: String(repeating: "q", count: 900), options: [.init(label: "A"), .init(label: "B")])]
        let ps = (0..<3).map { prompt("p\($0)", chat: "c\($0)", tool: "AskUserQuestion", kind: .question, viewOnly: false, questions: q) }
        let l = LiveLimits(snap(ps))
        XCTAssertEqual(l.asks?.count, 3)
        XCTAssertTrue(l.asks!.contains { $0.question == nil })
        XCTAssertEqual(l.asks?.first?.question?.count, 900, "the first keeps its text when there's room")
        XCTAssertEqual(l.asks?.allSatisfy { $0.kind == .choice }, true)
    }

    func testEightAccountsFitWhenNothingIsWaiting() throws {
        let accounts = (0..<10).map { account("acct-\($0)", name: "someone@some-long-domain-name-\($0).example.com (An Organisation)") }
        let l = LiveLimits(Snapshot(at: now, accounts: accounts, queue: [], engineOwner: true, scanning: false, prompts: []))
        XCTAssertEqual(l.accounts.count, LiveLimits.maxAccounts)
        XCTAssertEqual(l.hidden, 10 - LiveLimits.maxAccounts)
        XCTAssertLessThanOrEqual(try JSONEncoder().encode(l).count, LiveLimits.maxStateBytes)
    }

    func testFittingDropsExtraAccountsBeforeAsks() throws {
        let wide = String(repeating: "پ", count: 300)
        let accounts = (0..<8).map { account("acct-\($0)-" + UUID().uuidString, name: "someone@\(wide.prefix(90))-\($0).com (\(wide.prefix(60)))") }
        let ps = (0..<3).map { i -> PendingPrompt in
            var p = prompt("chat-\(i)/toolu_01ABCDEFGHIJKLMNOPQRSTUV", chat: "local_\(UUID().uuidString)", title: wide)
            p.profileId = accounts[0].id
            return p
        }
        let l = LiveLimits(Snapshot(at: now, accounts: accounts, queue: [], engineOwner: true, scanning: false, prompts: ps))
        XCTAssertLessThanOrEqual(try JSONEncoder().encode(l).count, LiveLimits.maxStateBytes)
        XCTAssertEqual(l.accounts.count, LiveLimits.fitAccounts)
        XCTAssertEqual(l.hidden, 8 - LiveLimits.fitAccounts)
        XCTAssertEqual(l.asks?.count, 3, "every prompt stays answerable")
    }

    // MARK: Push categories

    func testPushCategories() {
        XCTAssertEqual(PushCategory.of(prompt("p")), PushCategory.prompt)
        XCTAssertEqual(PushCategory.of(prompt("p", viewOnly: true)), PushCategory.promptOpen)
        XCTAssertEqual(PushCategory.of(prompt("p", tool: "ExitPlanMode", kind: .question, viewOnly: false)), PushCategory.plan)
        XCTAssertEqual(PushCategory.of(prompt("p", tool: "ExitPlanMode", kind: .question)), PushCategory.promptOpen)
        XCTAssertEqual(PushCategory.of(prompt("p", tool: "AskUserQuestion", kind: .question, viewOnly: false, questions: question(4))),
                       PushCategory.choice)
        XCTAssertEqual(PushCategory.of(prompt("p", tool: "AskUserQuestion", kind: .question, viewOnly: false, questions: question(5))),
                       PushCategory.promptOpen)
        XCTAssertEqual(PushCategory.of(prompt("p", tool: "AskUserQuestion", kind: .question, viewOnly: false,
                                              questions: question(2, multi: true))), PushCategory.promptOpen)
        XCTAssertEqual(PushCategory.of(prompt("p", tool: "AskUserQuestion", kind: .question, viewOnly: false)), PushCategory.promptOpen,
                       "typed answer: no options known")
    }
}
