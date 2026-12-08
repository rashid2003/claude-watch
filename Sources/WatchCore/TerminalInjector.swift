import Foundation
import WatchProtocol

/// Types a reply into the terminal a chat is open in, so the phone can answer a live `claude` without a
/// second writer on the transcript. Tries tmux, then iTerm2, then Terminal.app, matching by the tty of
/// the chat's `claude` process. The text goes in as a bracketed paste (multi-line stays one message),
/// then Return.
public struct TerminalInjector: Sendable {
    public typealias Exec = @Sendable (_ launch: String, _ args: [String]) -> (status: Int32, out: String)

    public static let unsupportedMessage =
        "Can't type into this terminal. Use Terminal, iTerm2 or tmux for chats you want to reply to from the phone"
    public static let waitingMessage = "Claude is waiting on a prompt in the terminal. Answer it there first"

    public static let stopInTerminal = RetryError(message: "Stop this chat in the terminal on the Mac", permanent: true)

    private let exec: Exec
    private let tmuxPath: String?
    private let appRunning: @Sendable (String) -> Bool
    /// The Mac's screen (Terminal.app keys go through System Events, which needs it awake and unlocked).
    private let screen: @Sendable () -> MacScreen
    private let wake: @Sendable () -> Void
    private let pause: @Sendable (TimeInterval) -> Void

    public init(exec: @escaping Exec = Self.run, tmuxPath: String? = Self.findTmux(),
                appRunning: @escaping @Sendable (String) -> Bool = Self.isRunning,
                screen: @escaping @Sendable () -> MacScreen = MacScreen.probe,
                wake: @escaping @Sendable () -> Void = MacScreen.wake,
                pause: @escaping @Sendable (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) {
        self.exec = exec; self.tmuxPath = tmuxPath; self.appRunning = appRunning
        self.screen = screen; self.wake = wake; self.pause = pause
    }

    /// The success text of a key pressed through System Events (Terminal.app): only those depend on the screen.
    public static func pressedThroughSystemEvents(_ message: String) -> Bool { message.hasSuffix("in \(terminalApp.name)") }

    /// The live registry entry of the `claude` process holding this chat open.
    public static func entry(for session: SessionInfo, in dataDir: URL) -> RegistryEntry? {
        entry(for: session, in: dataDir, isAlive: TerminalSessionIndex.processAlive)
    }

    static func entry(for session: SessionInfo, in dataDir: URL, isAlive: (RegistryEntry) -> Bool) -> RegistryEntry? {
        let dir = dataDir.appendingPathComponent("sessions")
        let ids = Set([session.cliSessionId, session.id].compactMap { $0 })
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasSuffix(".json") }
            .compactMap { JSONFile.object(at: dir.appendingPathComponent($0)).flatMap(RegistryEntry.parse) }
            .filter { ids.contains($0.sessionId) && !$0.isDesktop && $0.isInteractive && isAlive($0) }
            .max { ($0.updatedAt ?? .distantPast) < ($1.updatedAt ?? .distantPast) }
    }

    public func send(_ text: String, session: SessionInfo, dataDir: URL) -> Result<String, RetryError> {
        deliver(Self.sanitize(text), bracketed: true, session: session, dataDir: dataDir)
    }

    /// Presses Esc in the chat's terminal: interrupts a turn Claude is working on.
    public func interrupt(session: SessionInfo, dataDir: URL) -> Result<String, RetryError> {
        deliver("\u{1B}", bracketed: false, session: session, dataDir: dataDir)
    }

    /// A key that answers the prompt Claude Code shows in a terminal.
    public enum PromptKey: Equatable, Sendable {
        case option(Int)   // 1-based: the digit picks that row of the prompt's list
        case escape        // declines (No / skip / keep planning)
        var text: String { switch self { case .option(let n): String(n); case .escape: "\u{1B}" } }
        var tmuxName: String { switch self { case .option(let n): String(n); case .escape: "Escape" } }
    }

    /// Answers the prompt showing in the chat's terminal by pressing one key, as you would.
    public func press(_ key: PromptKey, session: SessionInfo, dataDir: URL) -> Result<String, RetryError> {
        if case .option(let n) = key, !(1...9).contains(n) {
            return .failure(RetryError(message: "That option can't be picked by key", permanent: true))
        }
        guard let e = Self.entry(for: session, in: dataDir) else {
            return .failure(RetryError(message: DeliveryIssue.terminalClosed.reason, permanent: true))
        }
        guard let tty = tty(pid: e.pid) else {
            return .failure(RetryError(message: "Couldn't find that chat's terminal", permanent: true))
        }
        // Only press when the prompt is really on screen: a stray digit or Esc would type into the chat or stop it.
        let notShowing = RetryError(message: DeliveryIssue.promptNotOnScreen.reason, permanent: true)
        if let pane = tmuxPane(tty: tty), let tmux = tmuxPath {
            let screen = exec(tmux, ["capture-pane", "-p", "-t", pane])
            guard screen.status == 0, Self.showsPrompt(screen.out) else { return .failure(notShowing) }
            return self.key(tmux: pane, key.tmuxName)
        }
        for app in [Self.iTerm, Self.terminalApp] where appRunning(app.process) {
            let screen = exec("/usr/bin/osascript", ["-e", Self.contentsScript(app: app), tty])
            let text = screen.out.trimmingCharacters(in: .whitespacesAndNewlines)
            if screen.status != 0 {
                return .failure(RetryError(message: text.contains("-1743") || text.contains("not allowed")
                    ? "Allow Session Watch to control \(app.name) in System Settings → Privacy & Security → Automation"
                    : "\(app.name) refused: \(text)"))
            }
            if text == "none" { continue }
            guard Self.showsPrompt(screen.out) else { return .failure(notShowing) }
            // Terminal.app has no "write without Return": the key goes through System Events, into whatever is in
            // front. A locked or sleeping screen swallows it (or worse, the lock screen's password field gets it).
            if app == Self.terminalApp, let issue = uiGate() {
                return .failure(RetryError(message: issue.reason, permanent: issue != .terminalNotFront))
            }
            let arg = key == .escape ? "esc" : key.text
            let r = exec("/usr/bin/osascript", ["-e", Self.keyScript(app: app), tty, arg])
            let out = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
            if r.status == 0, out == "ok" { return .success("Pressed \(key == .escape ? "Esc" : key.text) in \(app.name)") }
            if r.status == 0, out == "notfront" { return .failure(RetryError(message: DeliveryIssue.terminalNotFront.reason)) }
            if r.status == 0, out == "none" { continue }
            return .failure(RetryError(message: out.contains("1002") || out.contains("not allowed to send keystrokes")
                ? DeliveryIssue.noAccessibility.reason
                : "\(app.name) refused the key: \(out)"))
        }
        return .failure(RetryError(message: Self.unsupportedMessage, permanent: true))
    }

    /// Nil when System Events can press a key now; wakes a sleeping (unlocked) display first.
    func uiGate() -> DeliveryIssue? {
        switch KeyGate.decide(screen()) {
        case .press: return nil
        case .refuse(let issue): return issue
        case .wakeFirst:
            wake()
            for _ in 0..<12 {   // up to ~3 s for the display to come on
                pause(0.25)
                switch KeyGate.decide(screen()) {
                case .press: pause(0.3); return nil
                case .refuse(let issue): return issue
                case .wakeFirst: continue
                }
            }
            return .macLocked
        }
    }

    /// Whether the chat's terminal still shows a choice prompt: false once it's gone (the key worked), nil when the
    /// screen can't be read.
    public func promptShowing(session: SessionInfo, dataDir: URL) -> Bool? {
        guard let e = Self.entry(for: session, in: dataDir), let tty = tty(pid: e.pid) else { return nil }
        if let pane = tmuxPane(tty: tty), let tmux = tmuxPath {
            let screen = exec(tmux, ["capture-pane", "-p", "-t", pane])
            return screen.status == 0 ? Self.showsPrompt(screen.out) : nil
        }
        for app in [Self.iTerm, Self.terminalApp] where appRunning(app.process) {
            let screen = exec("/usr/bin/osascript", ["-e", Self.contentsScript(app: app), tty])
            let text = screen.out.trimmingCharacters(in: .whitespacesAndNewlines)
            if screen.status != 0 { return nil }
            if text == "none" { continue }
            return Self.showsPrompt(screen.out)
        }
        return nil
    }

    /// Whether a terminal screen ends with one of Claude Code's choice prompts (permission, question,
    /// plan): a numbered row under the cursor mark and the "Esc to cancel" footer.
    static func showsPrompt(_ screen: String) -> Bool {
        let lines = screen.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.suffix(40)
        let footer = lines.suffix(6).contains { $0.contains("Esc to cancel") }
        let rows = lines.contains { $0.range(of: #"^(❯\s*)?1\.\s"#, options: .regularExpression) != nil }
        return footer && rows
    }

    /// The visible text of the tab/session on a tty ("none" when the app has no such tab).
    /// Index specifiers, not `repeat with t in tabs`: `contents of t` on a loop variable dereferences the
    /// variable and returns "tab 1 of window id …" instead of the screen text.
    static func contentsScript(app: App) -> String {
        if app == iTerm {
            return """
            on run argv
              set theTTY to item 1 of argv
              tell application "iTerm2"
                repeat with w in windows
                  repeat with i from 1 to (count tabs of w)
                    repeat with j from 1 to (count sessions of tab i of w)
                      if tty of session j of tab i of w is theTTY then return contents of session j of tab i of w
                    end repeat
                  end repeat
                end repeat
              end tell
              return "none"
            end run
            """
        }
        return """
        on run argv
          set theTTY to item 1 of argv
          tell application "Terminal"
            repeat with w in windows
              repeat with i from 1 to (count tabs of w)
                if tty of tab i of w is theTTY then return contents of tab i of w
              end repeat
            end repeat
          end tell
          return "none"
        end run
        """
    }

    /// Presses one key in the tab on a tty, without a Return: iTerm2 writes it to the session;
    /// Terminal.app (whose `do script` always adds Return) fronts the tab and types it through System Events.
    static func keyScript(app: App) -> String {
        if app == iTerm {
            return """
            on run argv
              set theTTY to item 1 of argv
              set k to item 2 of argv
              if k is "esc" then set k to (ASCII character 27)
              tell application "iTerm2"
                repeat with w in windows
                  repeat with t in tabs of w
                    repeat with s in sessions of t
                      if tty of s is theTTY then
                        tell s to write text k newline NO
                        return "ok"
                      end if
                    end repeat
                  end repeat
                end repeat
              end tell
              return "none"
            end run
            """
        }
        // Only types once Terminal is frontmost with this tty's tab selected ("notfront" otherwise): with another
        // app or Space in front, the key would land there.
        return """
        on run argv
          set theTTY to item 1 of argv
          set k to item 2 of argv
          set found to false
          tell application "Terminal"
            repeat with w in windows
              repeat with t in tabs of w
                if tty of t is theTTY then
                  set selected tab of w to t
                  set index of w to 1
                  set found to true
                  exit repeat
                end if
              end repeat
              if found then exit repeat
            end repeat
            if not found then return "none"
            activate
          end tell
          set frontApp to ""
          set frontTTY to ""
          repeat 10 times
            delay 0.2
            tell application "System Events" to set frontApp to name of first application process whose frontmost is true
            if frontApp is "Terminal" then
              tell application "Terminal" to set frontTTY to tty of selected tab of front window
              if frontTTY is theTTY then exit repeat
            end if
          end repeat
          if frontApp is not "Terminal" or frontTTY is not theTTY then return "notfront"
          tell application "System Events"
            if k is "esc" then
              key code 53
            else
              keystroke k
            end if
          end tell
          return "ok"
        end run
        """
    }

    /// The key that gives a decision on a terminal permission prompt: row 1 is always "Yes", Esc is
    /// always "No". Row 2 is only sometimes "don't ask again", so "always" needs the prompt hook.
    /// Questions: the chosen option's row; only one single-choice question can be answered by key.
    public static func key(for decision: PromptDecision, prompt: PendingPrompt, answers: [String: String]?) -> PromptKey? {
        if decision == .deny { return .escape }
        switch prompt.kind {
        case .permission: return decision == .allowAlways ? nil : .option(1)
        case .question:
            guard !prompt.isPlan, let qs = prompt.questions, qs.count == 1, let q = qs.first, !q.multiSelect,
                  let label = answers?[q.question], let i = q.options.firstIndex(where: { $0.label == label }) else { return nil }
            return .option(i + 1)
        }
    }

    private func deliver(_ body: String, bracketed: Bool, tmuxKey: String = "Escape",
                         session: SessionInfo, dataDir: URL) -> Result<String, RetryError> {
        guard let e = Self.entry(for: session, in: dataDir) else {
            return .failure(RetryError(message: "That terminal chat isn't running any more. Try again", permanent: false))
        }
        guard let tty = tty(pid: e.pid) else {
            return .failure(RetryError(message: "Couldn't find that chat's terminal", permanent: true))
        }
        if let pane = tmuxPane(tty: tty) {
            return bracketed ? paste(tmux: pane, body) : key(tmux: pane, tmuxKey)
        }
        for app in [Self.iTerm, Self.terminalApp] where appRunning(app.process) {
            switch type(app: app, tty: tty, body, bracketed: bracketed) {
            case .found: return .success("Typed into \(app.name)")
            case .failed(let why): return .failure(RetryError(message: why))
            case .notHere: continue
            }
        }
        return .failure(RetryError(message: Self.unsupportedMessage, permanent: true))
    }

    /// Types `text` and Return into the tab on `tty` as plain keystrokes (no bracketed paste): input for whatever
    /// runs there, such as a shell command's question.
    public func typeLine(_ text: String, tty: String) -> Result<String, RetryError> {
        let body = text.replacingOccurrences(of: "\u{1B}", with: "").replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        if let pane = tmuxPane(tty: tty), let tmux = tmuxPath {
            var r = body.isEmpty ? (status: Int32(0), out: "") : exec(tmux, ["send-keys", "-t", pane, "-l", body])
            if r.status == 0 { r = exec(tmux, ["send-keys", "-t", pane, "Enter"]) }
            return r.status == 0 ? .success("Typed into tmux") : .failure(RetryError(message: "tmux refused it: \(r.out)"))
        }
        for app in [Self.iTerm, Self.terminalApp] where appRunning(app.process) {
            switch type(app: app, tty: tty, body, bracketed: false, newline: true) {
            case .found: return .success("Typed into \(app.name)")
            case .failed(let why): return .failure(RetryError(message: why))
            case .notHere: continue
            }
        }
        return .failure(RetryError(message: "Its terminal window was closed", permanent: true))
    }

    // MARK: tty / tmux

    func tty(pid: Int32) -> String? {
        let r = exec("/bin/ps", ["-o", "tty=", "-p", String(pid)])
        let t = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        guard r.status == 0, !t.isEmpty, t != "??", t != "?" else { return nil }
        return t.hasPrefix("/dev/") ? t : "/dev/" + t
    }

    func tmuxPane(tty: String) -> String? {
        guard let tmux = tmuxPath else { return nil }
        let r = exec(tmux, ["list-panes", "-a", "-F", "#{pane_tty} #{pane_id}"])
        guard r.status == 0 else { return nil }
        return Self.pane(in: r.out, tty: tty)
    }

    static func pane(in listing: String, tty: String) -> String? {
        for line in listing.split(separator: "\n") {
            let f = line.split(separator: " ")
            if f.count == 2, f[0] == tty { return String(f[1]) }
        }
        return nil
    }

    func key(tmux pane: String, _ name: String) -> Result<String, RetryError> {
        guard let tmux = tmuxPath else { return .failure(RetryError(message: Self.unsupportedMessage, permanent: true)) }
        let r = exec(tmux, ["send-keys", "-t", pane, name])
        return r.status == 0 ? .success(name == "Escape" ? "Pressed Esc in tmux" : "Pressed \(name) in tmux")
                             : .failure(RetryError(message: "tmux refused: \(r.out)"))
    }

    private func paste(tmux pane: String, _ body: String) -> Result<String, RetryError> {
        guard let tmux = tmuxPath else { return .failure(RetryError(message: Self.unsupportedMessage, permanent: true)) }
        let buf = "claudewatch-\(UUID().uuidString.prefix(8))"
        var r = exec(tmux, ["set-buffer", "-b", buf, "--", body])
        if r.status == 0 { r = exec(tmux, ["paste-buffer", "-p", "-d", "-b", buf, "-t", pane]) }
        if r.status == 0 { r = exec(tmux, ["send-keys", "-t", pane, "Enter"]) }
        return r.status == 0 ? .success("Typed into tmux") : .failure(RetryError(message: "tmux refused the reply: \(r.out)"))
    }

    // MARK: iTerm2 / Terminal.app

    struct App: Equatable { var name: String; var process: String }
    static let iTerm = App(name: "iTerm2", process: "iTerm2")
    static let terminalApp = App(name: "Terminal", process: "Terminal")

    enum Typed: Equatable { case found, notHere, failed(String) }

    private func type(app: App, tty: String, _ body: String, bracketed: Bool, newline: Bool? = nil) -> Typed {
        let r = exec("/usr/bin/osascript", ["-e", Self.script(app: app, bracketed: bracketed, newline: newline), tty, body])
        let out = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        if r.status != 0 {
            return .failed(out.contains("-1743") || out.contains("not allowed")
                           ? "Allow Session Watch to control \(app.name) in System Settings → Privacy & Security → Automation"
                           : "\(app.name) refused the reply: \(out)")
        }
        return out == "ok" ? .found : .notHere
    }

    /// Finds the tab/session by tty and writes the bracketed paste. `write text` / `do script` add the Return.
    static func script(app: App, bracketed: Bool = true, newline: Bool? = nil) -> String {
        let newline = newline ?? bracketed
        let paste = bracketed ? """
            set esc to ASCII character 27
            set payload to esc & "[200~" & body & esc & "[201~"
            """ : "set payload to body"
        if app == iTerm {
            return """
            on run argv
              set theTTY to item 1 of argv
              set body to item 2 of argv
              \(paste)
              tell application "iTerm2"
                repeat with w in windows
                  repeat with t in tabs of w
                    repeat with s in sessions of t
                      if tty of s is theTTY then
                        tell s to write text payload\(newline ? "" : " newline NO")
                        return "ok"
                      end if
                    end repeat
                  end repeat
                end repeat
              end tell
              return "none"
            end run
            """
        }
        return """
        on run argv
          set theTTY to item 1 of argv
          set body to item 2 of argv
          \(paste)
          tell application "Terminal"
            repeat with w in windows
              repeat with t in tabs of w
                if tty of t is theTTY then
                  do script payload in t
                  return "ok"
                end if
              end repeat
            end repeat
          end tell
          return "none"
        end run
        """
    }

    /// A pasted escape would close the paste early and let the rest run as keystrokes.
    static func sanitize(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{1B}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: System

    public static func findTmux() -> String? {
        ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    @Sendable public static func isRunning(_ process: String) -> Bool {
        run("/usr/bin/pgrep", ["-x", process]).status == 0
    }

    @Sendable public static func run(_ launch: String, _ args: [String]) -> (status: Int32, out: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: launch)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe; p.standardError = pipe
        do { try p.run() } catch { return (-1, "\(error)") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
