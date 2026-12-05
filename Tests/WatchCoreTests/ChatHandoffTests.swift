import XCTest
@testable import WatchCore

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
}
