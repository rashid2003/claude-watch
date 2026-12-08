import XCTest
import WatchProtocol
@testable import WatchBridge

/// The remote log says what went wrong and what to do, not only the Mac's one-line reason.
final class AuditIssueTests: XCTestCase {
    func testFailedExplainedCommandLogsIssueAndAdvice() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("audit-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let log = AuditLog(url: url)
        log.append(device: "iPhone", command: "prompt", target: "c1", result: "failed", reason: DeliveryIssue.macLocked.reason)
        log.append(device: "iPhone", command: "prompt", target: "c1", result: "done", reason: DeliveryIssue.alreadyAnswered.reason)
        log.append(device: "iPhone", command: "reply", target: "c1", result: "failed", reason: "something else")
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
            .map { try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any] }
        XCTAssertEqual(lines[0]["issue"] as? String, "macLocked")
        XCTAssertEqual(lines[0]["advice"] as? String, DeliveryIssue.macLocked.advice)
        XCTAssertNil(lines[1]["issue"], "done isn't a failure")
        XCTAssertNil(lines[2]["issue"], "unexplained text stays as it is")
    }
}
