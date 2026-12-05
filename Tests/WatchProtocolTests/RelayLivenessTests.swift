import Foundation
import XCTest
@testable import WatchProtocol

final class ReconnectBackoffTests: XCTestCase {
    func testDoublesUpToTheCap() {
        var b = ReconnectBackoff(base: 1, cap: 60, jitter: 0.5)
        XCTAssertEqual((0..<9).map { _ in b.next(unit: 0) }, [1, 2, 4, 8, 16, 32, 60, 60, 60])
        XCTAssertEqual(b.attempt, 9)
    }

    func testJitterOnlyShortensTheWait() {
        var b = ReconnectBackoff(base: 1, cap: 60, jitter: 0.5)
        for _ in 0..<6 { _ = b.next() }
        var low = b, high = b
        XCTAssertEqual(low.next(unit: 0.999_999), 30, accuracy: 0.001)   // half the 60 s ceiling at most off
        XCTAssertEqual(high.next(unit: 0), 60)
        for _ in 0..<200 {
            var r = b
            XCTAssert((30...60).contains(r.next()))
        }
    }

    func testResetGoesBackToTheShortestWait() {
        var b = ReconnectBackoff(base: 1, cap: 60, jitter: 0)
        for _ in 0..<5 { _ = b.next() }
        b.reset()
        XCTAssertEqual(b.attempt, 0)
        XCTAssertEqual(b.next(), 1)
    }

    func testHugeAttemptCountsStayCapped() {
        var b = ReconnectBackoff(base: 1, cap: 60, jitter: 0)
        for _ in 0..<10_000 { XCTAssertLessThanOrEqual(b.next(), 60) }
    }
}

final class RelayLivenessTests: XCTestCase {
    private let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)
    private func at(_ s: TimeInterval) -> Date { t0 + s }

    private func fresh() -> RelayLiveness {
        var l = RelayLiveness(pingEvery: 20, connectTimeout: 15, silenceTimeout: 50, now: t0)
        l.opened(at: t0)
        return l
    }

    func testUpgradeThatNeverAnswersIsDropped() {
        var l = fresh()
        XCTAssertEqual(l.tick(now: at(5)), .wait)
        XCTAssertEqual(l.tick(now: at(10)), .wait)
        guard case .reconnect = l.tick(now: at(15)) else { return XCTFail("still waiting on a dead upgrade") }
    }

    func testPingsOnScheduleWhileAnswered() {
        var l = fresh()
        l.heard(at: at(1))                       // the first pong
        XCTAssertTrue(l.hasHeard)
        XCTAssertEqual(l.tick(now: at(15)), .wait)
        XCTAssertEqual(l.tick(now: at(20)), .ping)
        l.heard(at: at(20.1))
        XCTAssertEqual(l.tick(now: at(25)), .wait)
        XCTAssertEqual(l.tick(now: at(40)), .ping)
        l.heard(at: at(40.1))
        XCTAssertEqual(l.tick(now: at(60)), .ping)
        l.heard(at: at(60.1))
        XCTAssertEqual(l.tick(now: at(100)), .ping)   // 39.9 s of silence: still within the limit
    }

    /// The deploy case: the socket still looks open but pongs stopped coming.
    func testSilentSocketIsDroppedAfterMissedPongs() {
        var l = fresh()
        l.heard(at: at(1))
        XCTAssertEqual(l.tick(now: at(20)), .ping)
        XCTAssertEqual(l.tick(now: at(40)), .ping)
        XCTAssertEqual(l.tick(now: at(45)), .wait)
        guard case .reconnect(let why) = l.tick(now: at(51)) else { return XCTFail("silent socket kept") }
        XCTAssertTrue(why.contains("50 s"), why)
    }

    /// After a sleep the first tick sees the gap and reconnects instead of pinging a stale socket.
    func testWakeFromSleepReconnects() {
        var l = fresh()
        l.heard(at: at(1))
        guard case .reconnect = l.tick(now: at(3600)) else { return XCTFail("kept a socket from before sleep") }
    }

    func testOpeningANewSocketForgetsTheOldOne() {
        var l = fresh()
        l.heard(at: at(1))
        l.opened(at: at(100))
        XCTAssertFalse(l.hasHeard)
        XCTAssertEqual(l.tick(now: at(110)), .wait)   // judged by the connect timeout again, not old silence
        guard case .reconnect = l.tick(now: at(115)) else { return XCTFail() }
    }
}
