import XCTest
@testable import WatchCore
import WatchProtocol

final class ChatModelsTests: XCTestCase {
    private var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("models-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func testNames() {
        XCTAssertEqual(ModelCatalog.name("claude-opus-5-6"), "Opus 5.6")
        XCTAssertEqual(ModelCatalog.name("claude-haiku-4-5-20251001"), "Haiku 4.5")
        XCTAssertEqual(ModelCatalog.name("claude-opus-4-8[1m]"), "Opus 4.8 1M")
        XCTAssertEqual(ModelCatalog.name("claude-sonnet-5"), "Sonnet 5")
        XCTAssertEqual(ModelCatalog.name("opus"), "Opus")
        XCTAssertEqual(ModelCatalog.name("gpt-x"), "gpt-x")
        XCTAssertEqual(ModelCatalog.alias("claude-opus-5-6"), "opus")
        XCTAssertNil(ModelCatalog.alias("claude-opusish-1"))
    }

    func testOnlySafeChoicesPass() {
        XCTAssertNotNil(ModelChoice(model: "claude-opus-4-8[1m]", effort: "xhigh").checked)
        for bad in ["--dangerously-skip-permissions", "opus\n/exit", "opus high", "", "$(id)", "a;b"] {
            XCTAssertNil(ModelChoice(model: bad).checked, bad)
        }
        XCTAssertNil(ModelChoice(effort: "ultra").checked)
    }

    func testArgumentsReachEveryRun() {
        let c = ModelChoice(model: "opus", effort: "high")
        XCTAssertEqual(HeadlessRunner.arguments(cli: "c", text: "t", permissionMode: nil, model: c, promptTool: nil).suffix(4),
                       ["--model", "opus", "--effort", "high"])
        let new = HeadlessRunner.newChatArguments(prompt: "p", sid: "s", promptTool: nil, addDirs: ["/a"], model: c)
        XCTAssertEqual(new.suffix(6), ["--model", "opus", "--effort", "high", "--add-dir", "/a"])
        XCTAssertEqual(TerminalLaunch.newChat(binary: "claude", cwd: "/w", configDir: nil, prompt: "hi", model: ModelChoice(model: "claude-opus-4-8[1m]")),
                       "cd '/w' && 'claude' '--model' 'claude-opus-4-8[1m]' -- 'hi'")
        XCTAssertEqual(TerminalLaunch.command(binary: "claude", cliSessionId: "a", cwd: "", configDir: nil, model: c),
                       "'claude' --resume 'a' '--model' 'opus' '--effort' 'high'")
    }

    func testStoreMergesPersistsAndGivesWayToTheMac() {
        let url = dir.appendingPathComponent("m.json"), t = Date(timeIntervalSince1970: 1_000_000)
        let s = ChatModelStore(url: url)
        s.set(ModelChoice(model: "opus"), for: "a", toType: true, now: t)
        let first = s.entry("a")!
        s.set(ModelChoice(effort: "high"), for: "a", toType: true, now: t.addingTimeInterval(1))
        s.typed("a", first)   // an older pick finishing doesn't clear the newer one
        XCTAssertEqual(s.toType, ["a"])
        s.typed("a", s.entry("a")!, now: t.addingTimeInterval(10))
        XCTAssertEqual(ChatModelStore(url: url).entry("a")?.choice, ModelChoice(model: "opus", effort: "high"))
        XCTAssertNotNil(s.current("a", changedAt: t.addingTimeInterval(9)))
        XCTAssertNil(s.current("a", changedAt: t.addingTimeInterval(60)))
        XCTAssertNil(s.entry("a"))
    }

    private func say(_ text: String, _ url: URL) {
        let line = try! JSONSerialization.data(withJSONObject: ["type": "user", "message": ["role": "user", "content": "<local-command-stdout>\(text)</local-command-stdout>"]])
        let h = try! FileHandle(forWritingTo: url)
        h.seekToEndOfFile(); h.write(line + Data("\n".utf8)); try? h.close()
    }

    func testTypingPutsTheDefaultBack() throws {
        let settings = dir.appendingPathComponent("settings.json"), log = dir.appendingPathComponent("t.jsonl")
        let mine = Data("{\n  \"theme\": \"dark\",\n  \"model\": \"sonnet\",\n  \"effortLevel\": \"medium\"\n}\n".utf8)
        try mine.write(to: settings); try Data().write(to: log)
        var typed: [String] = []
        let sw = TerminalModelSwitch(settings: settings, transcript: log, timeout: 1) { line in
            typed.append(line)
            try! Data("{\"theme\":\"dark\",\"model\":\"opus\",\"effortLevel\":\"high\"}".utf8).write(to: settings)
            self.say(line.hasPrefix("/model") ? "Set model to \u{1B}[1mOpus 5.6\u{1B}[22m and saved as your default" : "Set effort level to high", log)
            return .success("ok")
        }
        guard case .success = sw.run(ModelChoice(model: "opus", effort: "high")) else { return XCTFail() }
        XCTAssertEqual(typed, ["/model opus", "/effort high"])
        XCTAssertEqual(try Data(contentsOf: settings), mine)

        // Something else changed in the file meanwhile: that stays, the default still goes back.
        let other = TerminalModelSwitch(settings: settings, transcript: log, timeout: 1) { _ in
            try! Data("{\"theme\":\"light\",\"model\":\"opus\",\"modelSettings\":{}}".utf8).write(to: settings)
            self.say("Set model to Opus 5.6", log); return .success("ok")
        }
        _ = other.run(ModelChoice(model: "opus"))
        let d = try JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as! NSDictionary
        XCTAssertEqual(d, ["theme": "light", "model": "sonnet", "effortLevel": "medium"])
    }

    func testRefusalAndSilenceFail() throws {
        let settings = dir.appendingPathComponent("settings.json"), log = dir.appendingPathComponent("t.jsonl")
        try Data("{}".utf8).write(to: settings); try Data().write(to: log)
        let no = TerminalModelSwitch(settings: settings, transcript: log, timeout: 0.3) { _ in self.say("Model 'x' not found", log); return .success("") }
        guard case .failure(let e) = no.run(ModelChoice(model: "x")) else { return XCTFail() }
        XCTAssertTrue(e.message.contains("not found"))
        let silent = TerminalModelSwitch(settings: settings, transcript: log, timeout: 0.3) { _ in .success("") }
        guard case .failure = silent.run(ModelChoice(model: "opus")) else { return XCTFail() }
    }

    func testScannerReadsModelAndEffort() throws {
        let lines = [
            #"{"type":"assistant","timestamp":"2026-12-28T01:00:00.000Z","effort":"high","message":{"id":"m1","role":"assistant","model":"claude-opus-5-6","content":[],"stop_reason":"end_turn"}}"#,
            #"{"type":"user","timestamp":"2026-12-28T01:01:00.000Z","message":{"role":"user","content":"<local-command-stdout>Set model to Sonnet 5.6</local-command-stdout>"}}"#,
            #"{"type":"assistant","timestamp":"2026-12-28T01:02:00.000Z","message":{"id":"m2","role":"assistant","model":"<synthetic>","content":[],"stop_reason":"end_turn"}}"#]
        var st = FileScanState(), b = TokenBuckets()
        let scanner = TranscriptScanner(cacheURL: dir.appendingPathComponent("c.json"), projectsDir: dir)
        for l in lines { scanner.processLine(Data(l.utf8), state: &st, buckets: &b, horizon: .distantPast) }
        XCTAssertEqual(st.model, "claude-opus-5-6"); XCTAssertEqual(st.effort, "high")
        XCTAssertEqual(st.modelSetAt?.timeIntervalSince(st.modelAt!), 60)
    }

    /// Against the real `claude` in tmux (SW_LIVE_MODEL=<config dir>|<transcript>|<tmux socket>): it takes the commands,
    /// writes what the switch reads, and the settings file ends up as it was.
    func testLiveTerminalSwitch() throws {
        guard let v = ProcessInfo.processInfo.environment["SW_LIVE_MODEL"] else { throw XCTSkip("set SW_LIVE_MODEL") }
        let p = v.split(separator: "|").map(String.init), settings = URL(fileURLWithPath: p[0] + "/settings.json")
        let before = try Data(contentsOf: settings)
        func tmux(_ a: [String]) { _ = Shell.run("/opt/homebrew/bin/tmux", ["-L", p[2]] + a) }
        let r = TerminalModelSwitch(settings: settings, transcript: URL(fileURLWithPath: p[1])) { line in
            tmux(["set-buffer", line]); tmux(["paste-buffer", "-p", "-t", "s"]); Thread.sleep(forTimeInterval: 0.5)
            tmux(["send-keys", "-t", "s", "Enter"]); return .success("")
        }.run(ModelChoice(model: "opus", effort: "high"))
        print("LIVE", r)
        guard case .success = r else { return XCTFail("\(r)") }
        XCTAssertEqual(try Data(contentsOf: settings), before)
    }
}
