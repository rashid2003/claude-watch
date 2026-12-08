import XCTest
import WatchProtocol
@testable import WatchCore

/// How the Mac decides to press, and whether a pressed answer worked.
final class AnswerDeliveryTests: XCTestCase {
    let awake = MacScreen(locked: false, displayAsleep: false, accessibility: true)

    func prompt(_ tool: String = "Bash", kind: PendingPrompt.Kind = .permission, source: PendingPrompt.Source = .desktop,
                questions: [PromptQuestion]? = nil) -> PendingPrompt {
        PendingPrompt(id: "c1/t", chatId: "c1", profileId: "terminal:claude", chatTitle: "t", toolName: tool, summary: "x",
                      source: source, kind: kind, at: Date(), viewOnly: kind == .question ? false : nil, questions: questions)
    }

    func testKeyGate() {
        XCTAssertEqual(KeyGate.decide(awake), .press)
        XCTAssertEqual(KeyGate.decide(MacScreen(locked: true, displayAsleep: true, accessibility: true)), .refuse(.macLocked),
                       "never type into the lock screen's password field")
        XCTAssertEqual(KeyGate.decide(MacScreen(locked: false, displayAsleep: true, accessibility: true)), .wakeFirst)
        XCTAssertEqual(KeyGate.decide(MacScreen(locked: false, displayAsleep: false, accessibility: false)), .refuse(.noAccessibility))
    }

    func testVerdictClosedWhenTheTerminalNoLongerShowsTheDialog() {
        // The 12-09 false failures: the key worked, the tool ran on, the transcript still listed its call.
        XCTAssertEqual(AnswerVerdict.decide(listed: true, onScreen: false, terminal: true, viaSystemEvents: true, screen: awake), .closed)
        XCTAssertEqual(AnswerVerdict.decide(listed: false, onScreen: nil, terminal: true, viaSystemEvents: false, screen: awake), .closed)
    }

    func testVerdictOpenSaysWhy() {
        let locked = MacScreen(locked: true, displayAsleep: false, accessibility: true)
        XCTAssertEqual(AnswerVerdict.decide(listed: true, onScreen: true, terminal: true, viaSystemEvents: true, screen: locked),
                       .open(.macLocked))
        XCTAssertEqual(AnswerVerdict.decide(listed: true, onScreen: true, terminal: true, viaSystemEvents: false, screen: locked),
                       .open(.keyIgnored), "iTerm2 and tmux take keys while locked: something else held it")
        XCTAssertEqual(AnswerVerdict.decide(listed: true, onScreen: nil, terminal: true, viaSystemEvents: true, screen: awake),
                       .open(.keyIgnored))
        XCTAssertEqual(AnswerVerdict.decide(listed: true, onScreen: nil, terminal: false, viaSystemEvents: false, screen: locked),
                       .open(.desktopUnreachable))
        XCTAssertEqual(AnswerVerdict.decide(listed: true, onScreen: nil, terminal: false, viaSystemEvents: false, screen: awake),
                       .open(.desktopStillOpen))
    }

    func testRoute() {
        XCTAssertEqual(AnswerRoute.decide(prompt: prompt(source: .headless), terminal: true, openInTerminal: true, decision: .allow,
                                          answers: nil), .broker, "the hook or prompt tool holds it: no keys at all")
        XCTAssertEqual(AnswerRoute.decide(prompt: prompt(), terminal: true, openInTerminal: true, decision: .allow, answers: nil),
                       .terminalKey(.option(1)))
        XCTAssertEqual(AnswerRoute.decide(prompt: prompt(), terminal: true, openInTerminal: true, decision: .deny, answers: nil),
                       .terminalKey(.escape))
        XCTAssertEqual(AnswerRoute.decide(prompt: prompt(), terminal: true, openInTerminal: false, decision: .allow, answers: nil),
                       .refuse(DeliveryIssue.terminalClosed.reason))
        XCTAssertEqual(AnswerRoute.decide(prompt: prompt(), terminal: true, openInTerminal: true, decision: .allowAlways, answers: nil),
                       .refuse(DeliveryIssue.alwaysNeedsHook.reason))
        XCTAssertEqual(AnswerRoute.decide(prompt: prompt(), terminal: false, openInTerminal: false, decision: .allow, answers: nil),
                       .desktopButton)
        let q = prompt("AskUserQuestion", kind: .question, questions: [PromptQuestion(question: "Q?", options: [.init(label: "A")])])
        XCTAssertEqual(AnswerRoute.decide(prompt: q, terminal: false, openInTerminal: false, decision: .allow, answers: ["Q?": "A"]),
                       .desktopQuestion)
    }

    func testUIGateWakesASleepingDisplayThenPresses() {
        let state = Screens([MacScreen(locked: false, displayAsleep: true, accessibility: true), awake])
        let woke = Flag()
        let inj = TerminalInjector(exec: { _, _ in (0, "") }, tmuxPath: nil, appRunning: { _ in false },
                                   screen: { state.next() }, wake: { woke.set() }, pause: { _ in })
        XCTAssertNil(inj.uiGate())
        XCTAssertTrue(woke.value)
    }

    func testUIGateRefusesLockedAndStaysAsleep() {
        let locked = TerminalInjector(exec: { _, _ in (0, "") }, tmuxPath: nil, appRunning: { _ in false },
                                      screen: { MacScreen(locked: true, displayAsleep: false, accessibility: true) },
                                      wake: {}, pause: { _ in })
        XCTAssertEqual(locked.uiGate(), .macLocked)
        let asleep = TerminalInjector(exec: { _, _ in (0, "") }, tmuxPath: nil, appRunning: { _ in false },
                                      screen: { MacScreen(locked: false, displayAsleep: true, accessibility: true) },
                                      wake: {}, pause: { _ in })
        XCTAssertEqual(asleep.uiGate(), .macLocked, "a display that won't wake: say so instead of typing into nothing")
    }

    func testOnlyTerminalAppKeysDependOnTheScreen() {
        XCTAssertTrue(TerminalInjector.pressedThroughSystemEvents("Pressed 1 in Terminal"))
        XCTAssertFalse(TerminalInjector.pressedThroughSystemEvents("Pressed 1 in iTerm2"))
        XCTAssertFalse(TerminalInjector.pressedThroughSystemEvents("Pressed 1 in tmux"))
    }

    func testTerminalKeyScriptOnlyTypesWhenTheTabIsInFront() {
        let s = TerminalInjector.keyScript(app: TerminalInjector.terminalApp)
        XCTAssertTrue(s.contains("\"notfront\""))
        XCTAssertTrue(s.contains("frontmost is true"))
    }
}

private final class Screens: @unchecked Sendable {
    private var list: [MacScreen]
    private let lock = NSLock()
    init(_ l: [MacScreen]) { list = l }
    func next() -> MacScreen { lock.withLock { list.count > 1 ? list.removeFirst() : list[0] } }
}

private final class Flag: @unchecked Sendable {
    private var v = false
    private let lock = NSLock()
    func set() { lock.withLock { v = true } }
    var value: Bool { lock.withLock { v } }
}
