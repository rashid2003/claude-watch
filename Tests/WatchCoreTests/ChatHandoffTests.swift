import XCTest
@testable import WatchCore
import WatchProtocol

final class ChatHandoffTests: XCTestCase {
    var root: URL!

    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("handoff-\(UUID().uuidString)")
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    func testCopiesUnderANewIdAndLeavesTheSourceAlone() throws {
        let fm = FileManager.default
        let folder = root.appendingPathComponent("from/projects/-tmp-x")
        try fm.createDirectory(at: folder.appendingPathComponent("old/subagents"), withIntermediateDirectories: true)
        try Data("agent".utf8).write(to: folder.appendingPathComponent("old/subagents/a.jsonl"))
        let lines = [
            #"{"type":"user","sessionId":"old","cwd":"/tmp/x","message":{"content":"hi"}}"#,
            #"{"type":"summary","summary":"no session id here"}"#,
            "not json",
            #"{"type":"assistant","sessionId":"someone-else"}"#,
            "",
        ]
        let source = folder.appendingPathComponent("old.jsonl")
        let original = Data(lines.joined(separator: "\n").utf8)
        try original.write(to: source)

        let dest = root.appendingPathComponent("to")
        guard case .success(let copy) = TranscriptCopier.copy(source: source, oldSessionId: "old", toConfigDir: dest, newSessionId: "new")
        else { return XCTFail("copy failed") }
        XCTAssertEqual(copy.target.path, dest.appendingPathComponent("projects/-tmp-x/new.jsonl").path)
        XCTAssertEqual(try Data(contentsOf: source), original, "source untouched")

        let out = try String(contentsOf: copy.target, encoding: .utf8).components(separatedBy: "\n")
        XCTAssertEqual(out.count, lines.count)
        let first = try JSONSerialization.jsonObject(with: Data(out[0].utf8)) as? [String: Any]
        XCTAssertEqual(first?["sessionId"] as? String, "new")
        XCTAssertEqual(first?["cwd"] as? String, "/tmp/x")
        XCTAssertEqual(Array(out[1...]), Array(lines[1...]), "other lines stay byte for byte")
        XCTAssertTrue(fm.fileExists(atPath: dest.appendingPathComponent("projects/-tmp-x/new/subagents/a.jsonl").path))

        // Never overwrites, and a missing source is an error.
        if case .success = TranscriptCopier.copy(source: source, oldSessionId: "old", toConfigDir: dest, newSessionId: "new") { XCTFail() }
        if case .success = TranscriptCopier.copy(source: folder.appendingPathComponent("gone.jsonl"), oldSessionId: "gone",
                                                 toConfigDir: dest) { XCTFail() }
    }

    func testTerminalCommandQuotes() {
        XCTAssertEqual(TerminalLaunch.command(binary: "/usr/local/bin/claude", cliSessionId: "abc", cwd: "/Users/me/it's here",
                                              configDir: "/Users/me/.claude-2"),
                       #"cd '/Users/me/it'\''s here' && CLAUDE_CONFIG_DIR='/Users/me/.claude-2' '/usr/local/bin/claude' --resume 'abc'"#)
        XCTAssertEqual(TerminalLaunch.command(binary: "claude", cliSessionId: "abc", cwd: "", configDir: nil), "'claude' --resume 'abc'")
    }

    func testNewChatAndFolderCommands() {
        XCTAssertEqual(TerminalLaunch.newChat(binary: "/bin/claude", cwd: "/p", configDir: "/h/.claude-1", prompt: " -fix 'it' "),
                       #"cd '/p' && CLAUDE_CONFIG_DIR='/h/.claude-1' '/bin/claude' -- '-fix '\''it'\'''"#)
        XCTAssertEqual(TerminalLaunch.newChat(binary: "claude", cwd: "/p", configDir: nil, prompt: "  "), "cd '/p' && 'claude'")
        XCTAssertEqual(TerminalLaunch.newChat(binary: "claude", cwd: "", configDir: nil, prompt: nil), "'claude'")
        // Attachments: their folders may be read without asking; `--` still ends the options before the prompt.
        XCTAssertEqual(TerminalLaunch.newChat(binary: "claude", cwd: "/p", configDir: nil, prompt: "look",
                                              addDirs: ["/u/Application Support/up/ab", "/u/x"]),
                       "cd '/p' && 'claude' --add-dir '/u/Application Support/up/ab' '/u/x' -- 'look'")
        XCTAssertEqual(TerminalLaunch.newChat(binary: "claude", cwd: "", configDir: nil, prompt: nil, addDirs: ["/a"]),
                       "'claude' --add-dir '/a'")
        XCTAssertEqual(TerminalLaunch.inFolder("/a b", " make test\n"), "cd '/a b' && make test")
        XCTAssertEqual(TerminalLaunch.inFolder("", "ls"), "ls")
    }

    func testPicksTheTerminalApp() {
        XCTAssertEqual(TerminalLaunch.pick(nil, itermRunning: true, tmuxRunning: true), .iterm2)
        XCTAssertEqual(TerminalLaunch.pick(nil, itermRunning: false, tmuxRunning: true), .terminal)
        XCTAssertEqual(TerminalLaunch.pick(.terminal, itermRunning: true, tmuxRunning: false), .terminal)
        XCTAssertEqual(TerminalLaunch.pick(.iterm2, itermRunning: false, tmuxRunning: false), .iterm2)
        XCTAssertEqual(TerminalLaunch.pick(.tmux, itermRunning: false, tmuxRunning: true), .tmux)
        XCTAssertEqual(TerminalLaunch.pick(.tmux, itermRunning: true, tmuxRunning: false), .iterm2, "no tmux server: fall back")
    }

    /// Records what would run; never opens a real window.
    final class Recorder: @unchecked Sendable {
        var calls: [[String]] = []
        var status: Int32 = 0
        var out = "%7\n"
        func exec(_ tool: String, _ args: [String]) -> (status: Int32, out: String) {
            calls.append([tool] + args); return (status, out)
        }
    }

    func testOpensTerminalItermAndTmuxThroughExec() {
        let r = Recorder()
        if case .failure(let e) = TerminalLaunch.open("ls", in: .terminal, exec: r.exec, tmuxPath: nil) { XCTFail(e.message) }
        XCTAssertEqual(r.calls.last?.first, "/usr/bin/osascript")
        XCTAssertTrue(r.calls.last?[2].contains(#"tell application "Terminal""#) == true)
        XCTAssertEqual(r.calls.last?.last, "ls")

        _ = TerminalLaunch.open("ls", in: .iterm2, exec: r.exec, tmuxPath: nil)
        XCTAssertTrue(r.calls.last?[2].contains(#"tell application "iTerm2""#) == true)

        r.calls = []
        guard case .success = TerminalLaunch.open("claude", in: .tmux, exec: r.exec, tmuxPath: "/opt/tmux") else { return XCTFail() }
        XCTAssertEqual(r.calls, [["/opt/tmux", "new-window", "-P", "-F", "#{pane_id}"],
                                 ["/opt/tmux", "send-keys", "-t", "%7", "-l", "claude"],
                                 ["/opt/tmux", "send-keys", "-t", "%7", "Enter"]])

        if case .success = TerminalLaunch.open("x", in: .tmux, exec: r.exec, tmuxPath: nil) { XCTFail("no tmux") }
        r.status = 1
        if case .success = TerminalLaunch.open("x", in: .terminal, exec: r.exec, tmuxPath: nil) { XCTFail("osascript failed") }
        if case .success = TerminalLaunch.open("x", in: .tmux, exec: r.exec, tmuxPath: "/opt/tmux") { XCTFail("tmux failed") }
    }

    func testConfigKeepsTerminalSettingsAndDefaultsRunCommandOff() throws {
        let fresh = try JSONDecoder().decode(Config.self, from: Data("{}".utf8))
        XCTAssertNil(fresh.terminalApp)
        XCTAssertFalse(fresh.remoteRunCommand)
        var c = Config()
        c.terminalApp = .tmux; c.remoteRunCommand = true
        let back = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(c))
        XCTAssertEqual(back.terminalApp, .tmux)
        XCTAssertTrue(back.remoteRunCommand)
        // An unknown app from a newer build falls back to auto.
        XCTAssertNil(try JSONDecoder().decode(Config.self, from: Data(#"{"terminalApp":"warp"}"#.utf8)).terminalApp)
    }
}
