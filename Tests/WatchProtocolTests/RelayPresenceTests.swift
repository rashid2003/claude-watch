import XCTest
@testable import WatchProtocol

final class RelayPresenceTests: XCTestCase {
    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    private let gb = Locale(identifier: "en_GB")
    /// 2026-12-05 23:40 UTC.
    private let now = Date(timeIntervalSince1970: 1_796_514_000)
    private var at2313: Date { now.addingTimeInterval(-27 * 60) }

    func testParsesTheLongReason() {
        let r = RelayOffline(reason: "mac offline;since=1796512380;why=sleep")
        XCTAssertEqual(r?.why, .sleep)
        XCTAssertEqual(r?.since, Date(timeIntervalSince1970: 1_796_512_380))
        XCTAssertEqual(RelayOffline(reason: "mac offline;since=5;why=gone")?.why, .gone)
    }

    func testBareAndUnknownReasons() {
        let bare = RelayOffline(reason: "mac offline")
        XCTAssertNotNil(bare)
        XCTAssertNil(bare?.why)
        XCTAssertNil(bare?.since)
        XCTAssertNil(RelayOffline(reason: "mac did not answer"))
        XCTAssertEqual(RelayOffline(reason: "mac offline;why=nap;since=x;junk")?.why, nil)
    }

    func testReasonRoundTripsAndFitsACloseFrame() {
        let r = RelayOffline(why: .sleep, since: Date(timeIntervalSince1970: 1_796_512_380))
        XCTAssertEqual(r.reason, "mac offline;since=1796512380;why=sleep")
        XCTAssertEqual(RelayOffline(reason: r.reason), r)
        XCTAssertLessThanOrEqual(r.reason.utf8.count, 123)
    }

    func testMessages() {
        let sleep = RelayOffline(why: .sleep, since: at2313)
        XCTAssertEqual(sleep.message(now: now, calendar: cal, locale: gb),
                       "Your Mac is asleep since 23:13. Wake it, or turn on Keep awake in Session Watch settings.")
        XCTAssertEqual(RelayOffline(why: .gone, since: at2313).message(now: now, calendar: cal, locale: gb),
                       "Your Mac went offline at 23:13.")
        let yesterday = at2313.addingTimeInterval(-86_400)
        XCTAssertEqual(RelayOffline(why: .gone, since: yesterday).message(now: now, calendar: cal, locale: gb),
                       "Your Mac went offline yesterday at 23:13.")
        let older = at2313.addingTimeInterval(-3 * 86_400)
        XCTAssertTrue(RelayOffline(why: .sleep, since: older).message(now: now, calendar: cal, locale: gb)
            .hasPrefix("Your Mac is asleep since 2 Dec, 23:13."))
        XCTAssertEqual(RelayOffline(why: nil, since: nil).message(now: now, calendar: cal, locale: gb),
                       "Your Mac isn't connected to the relay. Is Session Watch running with the relay on?")
    }

    func testPhoneAsksForTheLongReason() {
        let info = RelayInfo(url: "wss://relay.example/", macId: "abc", macKey: "k")
        XCTAssertEqual(info.phonePresenceURL?.absoluteString, "wss://relay.example/v1/phone/abc?presence=1")
    }
}
