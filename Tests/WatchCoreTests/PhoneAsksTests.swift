import XCTest
@testable import WatchCore
import WatchProtocol

final class PhoneAsksTests: XCTestCase {
    private var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("asks-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("projects/p"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sessions"), withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func write(_ id: String, _ lines: [String]) throws {
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: dir.appendingPathComponent("projects/p/\(id).jsonl"))
    }
    private func user(_ text: String, uuid: String = "u1", meta: Bool = false) -> String {
        #"{"type":"user","uuid":"\#(uuid)","isMeta":\#(meta),"entrypoint":"cli","cwd":"/w","timestamp":"2026-12-28T01:00:00.000Z","message":{"role":"user","content":"\#(text)"}}"#
    }
    private let answer = #"{"type":"assistant","timestamp":"2026-12-28T01:00:01.000Z","message":{"role":"assistant","model":"claude-opus-5-6","content":[],"stop_reason":"end_turn"}}"#
    private let clear = "<command-name>/clear</command-name>"

    func testSessionsWithOnlyCommandsAreNotListed() throws {
        let empty = UUID().uuidString.lowercased(), asked = UUID().uuidString.lowercased(), skill = UUID().uuidString.lowercased()
        try write(empty, [user("caveat", meta: true), user(clear), user("<local-command-stdout></local-command-stdout>")])
        try write(asked, [user(clear), user("fix it", uuid: "u2")])
        try write(skill, [user("<command-name>/review</command-name>"), answer])
        let index = TerminalSessionIndex(registryDir: dir.appendingPathComponent("sessions"), projectsDir: dir.appendingPathComponent("projects"), isAlive: { _ in true })
        XCTAssertEqual(Set(index.sessions(excluding: [], live: [], accountUuid: "a").map(\.id)), [asked, skill])
        XCTAssertEqual(index.origin(asked), "u1")
    }

    private func entry(_ id: String) throws -> RegistryEntry {
        try XCTUnwrap(RegistryEntry.parse(["pid": 4242, "sessionId": id, "cwd": "/w", "kind": "interactive", "entrypoint": "cli", "status": "idle"]))
    }

    func testClearedChatIsReportedOnceAndSwitchedOneIsNot() throws {
        let a = UUID().uuidString.lowercased(), b = UUID().uuidString.lowercased(), c = UUID().uuidString.lowercased()
        try write(a, [user("hi"), answer]); try write(b, [user(clear)]); try write(c, [user("other"), answer])
        let index = TerminalSessionIndex(registryDir: dir.appendingPathComponent("sessions"), projectsDir: dir.appendingPathComponent("projects"), isAlive: { _ in true })
        func pass(_ id: String) throws -> [String] { _ = index.sessions(excluding: [], live: [try entry(id)], accountUuid: "a"); return index.takeCleared() }
        XCTAssertEqual(try pass(a), [])
        XCTAssertEqual(try pass(b), [a], "/clear left it")
        XCTAssertEqual(try pass(b), [])
        XCTAssertEqual(try pass(c), [], "/resume of another chat isn't a clear")
    }

    func testOnlyClosedLimitedCopiesAreSuperseded() {
        func s(_ id: String, _ t: Double) -> SessionInfo {
            SessionInfo(id: id, cliSessionId: id, priorCliSessionIds: [], profileId: "terminal", accountUuid: "a", title: "", cwd: "", model: nil,
                        permissionMode: nil, lastActivityAt: Date(timeIntervalSince1970: t), isArchived: false, desktopError: nil,
                        desktopErrorAt: nil, hasPendingPermission: false)
        }
        let chats = [s("old", 1), s("branch", 2), s("open", 3), s("new", 4), s("alone", 1)]
        let out = Monitor.superseded(chats, origin: { $0 == "alone" ? "y" : "x" }, open: ["open"], limited: { $0 != "branch" })
        XCTAssertEqual(out, ["old"])
    }

    func testRecapShowsUntilSomethingFollows() {
        var st = FileScanState(), b = TokenBuckets()
        let scanner = TranscriptScanner(cacheURL: dir.appendingPathComponent("c.json"), projectsDir: dir)
        func feed(_ l: String) { scanner.processLine(Data(l.utf8), state: &st, buckets: &b, horizon: .distantPast) }
        let recap = #"{"type":"system","subtype":"away_summary","isSidechain":false,"content":"It is live. Next, check it. (turn off recaps in /config)"}"#
        feed(answer); feed(recap)
        XCTAssertEqual(st.recap, "It is live. Next, check it.")
        feed(user("<command-name>/model</command-name>")); XCTAssertNotNil(st.recap)
        feed(user("go on")); XCTAssertNil(st.recap)
        feed(recap); feed(answer); XCTAssertNil(st.recap)
    }
}
