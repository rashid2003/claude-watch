import XCTest
import WatchProtocol
@testable import WatchCore

final class AnswerEverywhereTests: XCTestCase {
    let q1 = PromptQuestion(question: "Color?", options: [.init(label: "Red"), .init(label: "Blue")])

    func prompt(_ tool: String, kind: PendingPrompt.Kind = .permission, questions: [PromptQuestion]? = nil) -> PendingPrompt {
        PendingPrompt(id: "p", chatId: "c", profileId: "x", chatTitle: "t", toolName: tool, summary: "s",
                      source: .desktop, kind: kind, at: Date(), questions: questions)
    }

    func session(terminal: Bool, live: Bool = true) -> SessionInfo {
        var i = SessionInfo(id: "c", cliSessionId: "c", priorCliSessionIds: [], profileId: terminal ? "terminal" : "default",
                            accountUuid: "a", title: "t", cwd: "/tmp", model: nil, permissionMode: nil, lastActivityAt: Date(),
                            isArchived: false, desktopError: nil, desktopErrorAt: nil, hasPendingPermission: false)
        i.isTerminal = terminal
        i.openInTerminal = terminal && live ? true : nil
        return i
    }

    func testParseQuestions() {
        let qs = PromptQuestion.parse(["questions": [["question": "A?", "header": "H", "multiSelect": true,
                                                       "options": [["label": "x", "description": "d"], ["label": "y"]]]]])
        XCTAssertEqual(qs, [PromptQuestion(question: "A?", header: "H", options: [.init(label: "x", description: "d"), .init(label: "y")],
                                           multiSelect: true)])
        XCTAssertNil(PromptQuestion.parse(["questions": []]))
    }

    func testOpenToolUseCarriesQuestions() {
        let t = OpenToolUse(id: "1", name: "AskUserQuestion",
                            input: ["questions": [["question": "Color?", "options": [["label": "Red"], ["label": "Blue"]]]]], at: Date())
        XCTAssertEqual(t.fields["question"], "Color?")
        let p = PromptDetector.prompt(for: session(terminal: false), tool: t)
        XCTAssertEqual(p.kind, .question)
        XCTAssertEqual(p.questions?.first?.options.count, 2)
    }

    func testWhoCanAnswerWhat() {
        let term = session(terminal: true), desk = session(terminal: false)
        XCTAssertEqual(PromptDetector.viewOnly(prompt("Bash"), session: term), false, "terminal permission: by key")
        XCTAssertEqual(PromptDetector.viewOnly(prompt("Bash"), session: session(terminal: true, live: false)), true)
        XCTAssertEqual(PromptDetector.viewOnly(prompt("AskUserQuestion", kind: .question, questions: [q1]), session: term), false)
        XCTAssertEqual(PromptDetector.viewOnly(prompt("AskUserQuestion", kind: .question, questions: [q1, q1]), session: term), true,
                       "several questions need the hook")
        XCTAssertEqual(PromptDetector.viewOnly(prompt("ExitPlanMode", kind: .question), session: term), true, "plans need the hook")
        XCTAssertNil(PromptDetector.viewOnly(prompt("Bash"), session: desk))
        XCTAssertEqual(PromptDetector.viewOnly(prompt("ExitPlanMode", kind: .question), session: desk), false)
        XCTAssertEqual(PromptDetector.viewOnly(prompt("AskUserQuestion", kind: .question), session: desk), true, "no options known")
    }

    func testWhyThePhoneCanOnlyLook() {
        let term = session(terminal: true), desk = session(terminal: false)
        func reason(_ p: PendingPrompt, _ s: SessionInfo) -> String? {
            var p = p
            p.viewOnly = PromptDetector.viewOnly(p, session: s)
            return PromptDetector.viewOnlyReason(p, session: s)
        }
        XCTAssertNil(reason(prompt("Bash"), term), "answerable: nothing to explain")
        XCTAssertNil(reason(prompt("AskUserQuestion", kind: .question, questions: [q1]), term))
        XCTAssertEqual(reason(prompt("Bash"), session(terminal: true, live: false)), ViewOnlyReason.terminalClosed)
        XCTAssertEqual(reason(prompt("ExitPlanMode", kind: .question), session(terminal: true, live: false)), ViewOnlyReason.terminalClosed)
        XCTAssertEqual(reason(prompt("AskUserQuestion", kind: .question, questions: [q1, q1]), term), ViewOnlyReason.terminalKeys)
        let several = PromptQuestion(question: "Colors?", options: q1.options, multiSelect: true)
        XCTAssertEqual(reason(prompt("AskUserQuestion", kind: .question, questions: [several]), term), ViewOnlyReason.terminalKeys)
        XCTAssertEqual(reason(prompt("ExitPlanMode", kind: .question), term), ViewOnlyReason.terminalPlan)
        XCTAssertNil(reason(prompt("Bash"), desk))
        XCTAssertNil(reason(prompt("ExitPlanMode", kind: .question), desk))
        XCTAssertEqual(reason(prompt("AskUserQuestion", kind: .question), desk), ViewOnlyReason.unreadQuestion)
    }

    func testTerminalKeys() {
        XCTAssertEqual(TerminalInjector.key(for: .allow, prompt: prompt("Bash"), answers: nil), .option(1))
        XCTAssertEqual(TerminalInjector.key(for: .deny, prompt: prompt("Bash"), answers: nil), .escape)
        XCTAssertNil(TerminalInjector.key(for: .allowAlways, prompt: prompt("Bash"), answers: nil), "row 2 isn't always 'always'")
        let q = prompt("AskUserQuestion", kind: .question, questions: [q1])
        XCTAssertEqual(TerminalInjector.key(for: .allow, prompt: q, answers: ["Color?": "Blue"]), .option(2))
        XCTAssertNil(TerminalInjector.key(for: .allow, prompt: q, answers: ["Color?": "Green"]), "typed answers need the hook")
    }

    func testPressSendsTheDigitToTmux() {
        var calls: [[String]] = []
        let lock = NSLock()
        let inj = TerminalInjector(exec: { launch, args in
            lock.withLock { calls.append([launch] + args) }
            if launch == "/bin/ps" { return (0, "ttys007\n") }
            if args.first == "list-panes" { return (0, "/dev/ttys007 %4\n") }
            return (0, "")
        }, tmuxPath: "/usr/bin/tmux", appRunning: { _ in false })
        // No registry entry on disk: it reports the chat isn't running rather than typing anywhere.
        let r = inj.press(.option(1), session: session(terminal: true), dataDir: URL(fileURLWithPath: "/nonexistent"))
        guard case .failure = r else { return XCTFail("no live chat, nothing pressed") }
        XCTAssertFalse(calls.contains { $0.contains("send-keys") })
    }

    func testDesktopQuestionPicks() {
        let multi = PromptQuestion(question: "Which?", options: [.init(label: "A"), .init(label: "B")], multiSelect: true)
        XCTAssertEqual(DesktopActions.questionPicks(["Color?": "Red", "Which?": "A, B"], questions: [q1, multi]), ["Red", "A", "B"])
        XCTAssertEqual(DesktopActions.questionPicks(["Color?": "my own"], questions: [q1]), [])
        XCTAssertTrue(DesktopActions.optionMatches("Red\nThe warm one", label: "Red"))
        XCTAssertFalse(DesktopActions.optionMatches("Redder", label: "Red"))
    }

    // Screens captured from Claude Code 2.1.337 in tmux.
    func testShowsPromptOnlyForRealPrompts() {
        let permission = """
         Bash command
         touch keyprobe.txt
         Do you want to proceed?
         ❯ 1. Yes
           2. Yes, and always allow access to /tmp/keytest from this project
           3. Yes, and switch to auto mode · auto mode handles these prompts for you
           4. No
         Esc to cancel · Tab to amend · ctrl+x r to report unwanted prompt
        """
        let question = """
         ☐ Color
        Pick a color
        ❯ 1. Red
             Choose red
          2. Blue
             Choose blue
          3. Type something.
          4. Chat about this
        Enter to select · ↑/↓ to navigate · Esc to cancel
        """
        let idle = """
        ⏺ Created keyprobe.txt in the working directory.
        ✻ Brewed for 2s · done 2:20 AM
        ❯ 1. remember to say hi
          Haiku 5.5 ⚡medium │ keytest │ ctx █░░░░ 15%
          ⏸ manual mode on
        """
        XCTAssertTrue(TerminalInjector.showsPrompt(permission))
        XCTAssertTrue(TerminalInjector.showsPrompt(question))
        XCTAssertFalse(TerminalInjector.showsPrompt(idle), "a typed '1.' in the input box is not a prompt")
    }

    /// `contents of t` on a `repeat with t in tabs` variable returns "tab 1 of window id …", not the
    /// screen, so every terminal answer failed with "The prompt isn't showing" (2026-12-05).
    func testScreenScriptsReadTextNotTheTabReference() {
        for app in [TerminalInjector.iTerm, TerminalInjector.terminalApp] {
            let script = TerminalInjector.contentsScript(app: app)
            XCTAssertFalse(script.contains("contents of t\n") || script.contains("contents of s\n"), app.name)
            XCTAssertTrue(script.contains(" of tab i of w"), app.name)
        }
    }

    func testRealTerminalScreenWhenAvailable() throws {
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        probe.arguments = ["-x", "Terminal"]
        try probe.run(); probe.waitUntilExit()
        try XCTSkipIf(probe.terminationStatus != 0 || ProcessInfo.processInfo.environment["CI"] != nil, "Terminal not running")
        let tty = Process(), ttyOut = Pipe()
        tty.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        tty.arguments = ["-e", "tell application \"Terminal\" to get tty of tab 1 of window 1"]
        tty.standardOutput = ttyOut; tty.standardError = Pipe()
        try tty.run(); tty.waitUntilExit()
        let name = String(decoding: ttyOut.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try XCTSkipIf(tty.terminationStatus != 0 || name.isEmpty, "no Terminal window / no Automation permission")
        let run = Process(), out = Pipe()
        run.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        run.arguments = ["-e", TerminalInjector.contentsScript(app: TerminalInjector.terminalApp), name]
        run.standardOutput = out; run.standardError = Pipe()
        try run.run(); run.waitUntilExit()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertFalse(text.hasPrefix("tab "), "got the tab reference instead of its text: \(text.prefix(40))")
    }

    func testNoKeyWhenThePromptIsGone() {
        var sent = false
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("inj-\(UUID().uuidString.prefix(6))")
        let sessions = dir.appendingPathComponent("sessions")
        try? FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let pid = ProcessInfo.processInfo.processIdentifier
        let reg: [String: Any] = ["pid": Int(pid), "sessionId": "c", "kind": "interactive", "entrypoint": "cli", "updatedAt": 1]
        try? JSONSerialization.data(withJSONObject: reg).write(to: sessions.appendingPathComponent("\(pid).json"))
        defer { try? FileManager.default.removeItem(at: dir) }
        let inj = TerminalInjector(exec: { launch, args in
            if launch == "/bin/ps" { return (0, "ttys007\n") }
            if args.first == "list-panes" { return (0, "/dev/ttys007 %4\n") }
            if args.first == "capture-pane" { return (0, "❯ \n  ⏸ manual mode on\n") }
            if args.first == "send-keys" { sent = true }
            return (0, "")
        }, tmuxPath: "/usr/bin/tmux", appRunning: { _ in false })
        _ = inj.press(.option(1), session: session(terminal: true), dataDir: dir)
        XCTAssertFalse(sent)
    }
}
