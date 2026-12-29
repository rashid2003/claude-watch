import Foundation
import Network
import XCTest
@testable import WatchBridge
import WatchProtocol

/// The Mac's control socket against a fake relay acting out what a relay deploy does to it.
final class RelayReconnectTests: XCTestCase {
    private var relay: FakeRelay!
    private var connector: RelayConnector!
    private let lock = NSLock()
    private var statuses: [RelayConnector.Status] = []

    override func tearDown() {
        connector?.stop()
        relay?.stop()
        super.tearDown()
    }

    private func fast() -> RelayConnector.Timing {
        var t = RelayConnector.Timing()
        t.pingEvery = 0.2
        t.connectTimeout = 1.5   // roomy: a loaded test machine can stall a healthy socket for ~1 s
        t.silenceTimeout = 1.5
        t.tick = 0.05
        t.backoffBase = 0.05
        t.backoffCap = 0.2
        t.replacedDelay = 30
        return t
    }

    private func start(_ modes: @escaping @Sendable (Int) -> FakeRelay.Mode) throws {
        relay = try FakeRelay(modeFor: modes)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("relay-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        connector = try RelayConnector(url: relay.url, identity: RelayIdentity.loadOrCreate(at: file),
                                       localPort: 1, timing: fast())
        connector.onStatus = { [weak self] s in
            guard let self else { return }
            lock.lock(); statuses.append(s); lock.unlock()
        }
        connector.start()
    }

    private var connectedCount: Int { lock.lock(); defer { lock.unlock() }; return statuses.filter { $0 == .connected }.count }

    private func waitFor(_ what: String, timeout: TimeInterval = 15, _ cond: () -> Bool) {
        let end = Date() + timeout
        while !cond(), Date() < end { RunLoop.current.run(until: Date() + 0.02) }
        XCTAssertTrue(cond(), "timed out waiting for \(what); statuses: \(statuses)")
    }

    /// The bug: pongs stop but the socket never fails. Before the watchdog the Mac sat "connected" forever.
    func testSilentSocketIsReplaced() throws {
        try start { $0 == 0 ? .answerOnceThenSilent : .answer }
        waitFor("a second connection that answers") { connectedCount >= 2 }
        XCTAssertGreaterThanOrEqual(relay.connectionCount, 2)
        XCTAssertTrue(statuses.contains { if case .failed(let why) = $0 { why.contains("No answer") } else { false } })
    }

    /// An upgrade the relay never answers (mid-deploy) is abandoned and retried. Before the watchdog
    /// the Mac sat "connecting" on it for good: the session's request timeout doesn't cover it.
    func testUnansweredUpgradeIsRetried() throws {
        let blackhole = try NWListener(using: .tcp, on: .any)
        let accepted = Counter()
        blackhole.newConnectionHandler = { c in
            accepted.add()
            c.start(queue: .global())
            c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { _, _, _, _ in }   // read, never answer
        }
        let ready = expectation(description: "listening")
        blackhole.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        blackhole.start(queue: .global())
        wait(for: [ready], timeout: 5)
        defer { blackhole.cancel() }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("relay-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        connector = try RelayConnector(url: "ws://127.0.0.1:\(blackhole.port!.rawValue)",
                                       identity: RelayIdentity.loadOrCreate(at: file), localPort: 1, timing: fast())
        connector.onStatus = { [weak self] s in
            guard let self else { return }
            lock.lock(); statuses.append(s); lock.unlock()
        }
        connector.start()
        waitFor("a second dial") { accepted.value >= 2 }
        XCTAssertTrue(statuses.contains { if case .failed(let why) = $0 { why.contains("didn't answer") } else { false } },
                      "\(statuses)")
    }

    /// An upgraded socket that never answers a ping is abandoned too.
    func testSilentFromTheStartIsRetried() throws {
        try start { $0 == 0 ? .silent : .answer }
        waitFor("connected on the second socket") { connectedCount >= 1 }
        XCTAssertEqual(relay.connectionCount, 2)
    }

    /// The relay closes the socket (a deploy resets the Durable Object).
    func testClosedSocketReconnects() throws {
        try start { $0 == 0 ? .answerOnceThenClose(1012, "restarting") : .answer }
        waitFor("connected again") { connectedCount >= 2 }
    }

    /// The connection drops without a close frame.
    func testDroppedSocketReconnects() throws {
        try start { $0 == 0 ? .answerOnceThenDrop : .answer }
        waitFor("connected again") { connectedCount >= 2 }
    }

    /// Keeps reconnecting through several failures in a row, then stays up.
    func testRecoversAfterRepeatedFailures() throws {
        try start { $0 < 3 ? .silent : .answer }
        waitFor("connected on the fourth socket", timeout: 8) { connectedCount >= 1 }
        XCTAssertEqual(relay.connectionCount, 4)
        RunLoop.current.run(until: Date() + 1)   // several silence timeouts: pongs keep it up
        XCTAssertEqual(relay.connectionCount, 4)
        XCTAssertEqual(connector.status, .connected)
    }

    /// The network came back (a wake, another Wi-Fi): the old socket is replaced at once, not after its silence timeout.
    func testNetworkChangeRedialsAtOnce() throws {
        try start { _ in .answer }
        waitFor("connected") { connectedCount >= 1 }
        let began = Date()
        connector.redial()
        waitFor("connected on a new socket", timeout: 5) { relay.connectionCount >= 2 && connector.status == .connected }
        XCTAssertLessThan(Date().timeIntervalSince(began), 1.4)
        RunLoop.current.run(until: Date() + 0.5)   // the dropped socket's end doesn't start a third
        XCTAssertEqual(relay.connectionCount, 2)
    }

    /// Another copy of this Mac took the room: wait the long delay instead of fighting over it.
    func testReplacedBacksOff() throws {
        try start { _ in .close(4409, "replaced") }
        waitFor("the replaced close") { statuses.contains(.failed("replaced")) }
        RunLoop.current.run(until: Date() + 1)
        XCTAssertEqual(relay.connectionCount, 1)
    }

    /// Before sleep the Mac says why on the control socket, then stays off the relay until started again.
    func testGoAwayTellsTheRelayAndStaysOff() throws {
        try start { _ in .answer }
        waitFor("connected") { connectedCount >= 1 }
        let sent = expectation(description: "away sent")
        connector.goAway("sleep") { sent.fulfill() }
        wait(for: [sent], timeout: 5)
        waitFor("the away frame") { !relay.received.isEmpty }
        let frame = try XCTUnwrap(relay.received.first)
        let obj = try XCTUnwrapJSON(frame)
        XCTAssertEqual(obj["t"], "away")
        XCTAssertEqual(obj["why"], "sleep")
        XCTAssertEqual(connector.status, .off)
        let count = relay.connectionCount
        RunLoop.current.run(until: Date() + 0.5)   // several backoffs' worth: no redial while away
        XCTAssertEqual(relay.connectionCount, count)

        connector.start()
        waitFor("reconnected after wake") { connectedCount >= 2 }
    }

    private func XCTUnwrapJSON(_ s: String) throws -> [String: String] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: String])
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
    func add() { lock.lock(); n += 1; lock.unlock() }

}
