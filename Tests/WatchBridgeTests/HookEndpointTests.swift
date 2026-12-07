import XCTest
@testable import WatchBridge
import WatchCore
import WatchProtocol

/// `POST /v1/hook`: Claude Code lifecycle hooks forwarded by `claude-watch hook-event`.
extension ServerTests {
    func testHookEndpointNeedsTheToken() throws {
        let got = expectation(description: "hook delivered")
        var bodies: [Data] = []
        server.hookToken = "0123456789abcdef0123"
        server.onHook = { bodies.append($0); got.fulfill() }
        let body = Data(#"{"session_id":"abc","hook_event_name":"Stop"}"#.utf8)
        XCTAssertEqual(HookForwarder.post(body, port: Int(port), token: "wrong-token-wrong-token"), 404)
        let start = Date()
        XCTAssertEqual(HookForwarder.post(body, port: Int(port), token: "0123456789abcdef0123"), 204)
        let took = Date().timeIntervalSince(start)
        wait(for: [got], timeout: 2)
        XCTAssertEqual(bodies, [body])
        XCTAssertLessThan(took, 0.5, "the hook gets its answer at once")
        XCTAssertEqual(HookSignal(hookInput: bodies[0])?.kind, .stop)
        server.hookToken = nil
        XCTAssertEqual(HookForwarder.post(body, port: Int(port), token: "0123456789abcdef0123"), 404, "off without a token")
    }

    func testHookForwarderReadsPortAndTokenFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var cfg = Config()
        cfg.bridgePort = Int(port)
        try cfg.save(to: dir.appendingPathComponent("config.json"))
        let token = HookToken.loadOrCreate(at: dir.appendingPathComponent("hook-token"))
        server.hookToken = token
        let got = expectation(description: "hook delivered")
        server.onHook = { _ in got.fulfill() }
        HookForwarder.run(stdin: Data(#"{"session_id":"abc","hook_event_name":"UserPromptSubmit"}"#.utf8),
                          configURL: dir.appendingPathComponent("config.json"), tokenURL: dir.appendingPathComponent("hook-token"))
        wait(for: [got], timeout: 2)
    }
}
