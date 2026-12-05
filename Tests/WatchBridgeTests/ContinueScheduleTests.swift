import XCTest
@testable import WatchBridge
import WatchProtocol

final class ContinueScheduleTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_790_600_000)

    func item(_ chat: String, in s: TimeInterval) -> ScheduledContinue {
        ScheduledContinue(chatId: chat, profileId: "account-1", title: chat, fireAt: now.addingTimeInterval(s), createdAt: now)
    }

    func testOnePerChatDueItemsLeaveAndPostponeReturns() {
        let s = ContinueSchedule(url: nil)
        s.set(item("a", in: 60))
        s.set(item("a", in: 10))   // replaces
        s.set(item("b", in: -5))
        XCTAssertEqual(s.all.map(\.chatId), ["b", "a"])
        XCTAssertEqual(s.item(chatId: "a")?.fireAt, now.addingTimeInterval(10))
        XCTAssertEqual(s.takeDue(now: now).map(\.chatId), ["b"])
        XCTAssertEqual(s.all.map(\.chatId), ["a"])
        s.postpone(item("b", in: 0), to: now.addingTimeInterval(300), note: "Waiting")
        XCTAssertEqual(s.item(chatId: "b")?.note, "Waiting")
        s.postpone(item("a", in: 0), to: now, note: nil)   // already scheduled again: the newer one stays
        XCTAssertEqual(s.item(chatId: "a")?.fireAt, now.addingTimeInterval(10))
        XCTAssertTrue(s.cancel(chatId: "a"))
        XCTAssertFalse(s.cancel(chatId: "a"))
    }

    func testPersists() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sched-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        ContinueSchedule(url: url).set(item("a", in: 60))
        XCTAssertEqual(ContinueSchedule(url: url).all.map(\.chatId), ["a"])
    }

    func testDecide() {
        let info = SessionInfo(id: "a", cliSessionId: "c", priorCliSessionIds: [], profileId: "account-1", accountUuid: "u",
                               title: "a", cwd: "/tmp", model: nil, permissionMode: nil, lastActivityAt: now, isArchived: false,
                               desktopError: nil, desktopErrorAt: nil, hasPendingPermission: false)
        let hit = RateLimitHit(at: now, kind: .fiveHour, text: "limit")
        let limited = SessionStatus(info: info, activity: .failed, tail: TranscriptTail(last: .rateLimited, lastAt: now, lastRateLimit: hit),
                                    tasks: [], tokens5h: 0, tokens7d: 0)
        var movedOn = limited; movedOn.activity = .idle; movedOn.tail.last = .assistantDone
        func acct(_ state: AccountState, _ until: Date?) -> AccountStatus {
            AccountStatus(profile: Profile(id: "account-1", name: "W", dataDir: URL(fileURLWithPath: "/tmp")), memberProfileIds: ["account-1"],
                          alsoOpenIn: [], accountUuid: "u", running: true, pid: nil, state: state, limitedUntil: until, limitKind: nil,
                          fiveHour: LimitForecast(), weekly: LimitForecast(), tokens5h: 0, tokens7d: 0, tokensPerHourNow: 0,
                          sessions: [], retryMode: .off)
        }
        let c = item("a", in: 0)
        XCTAssertEqual(ContinueSchedule.decide(c, session: limited, account: acct(.free, nil), now: now), .send)
        XCTAssertEqual(ContinueSchedule.decide(c, session: limited, account: nil, now: now), .send)
        XCTAssertEqual(ContinueSchedule.decide(c, session: limited, account: acct(.limited, now.addingTimeInterval(100)), now: now),
                       .postpone(now.addingTimeInterval(100 + LimitPolicy.resetGrace)))
        XCTAssertEqual(ContinueSchedule.decide(c, session: limited, account: acct(.limited, nil), now: now), .postpone(now.addingTimeInterval(600)))
        XCTAssertEqual(ContinueSchedule.decide(c, session: limited, account: acct(.limited, now.addingTimeInterval(-1)), now: now), .send)
        if case .drop = ContinueSchedule.decide(c, session: movedOn, account: nil, now: now) {} else { XCTFail("moved on") }
        if case .drop = ContinueSchedule.decide(c, session: nil, account: nil, now: now) {} else { XCTFail("gone") }
    }
}
