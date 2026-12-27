import CryptoKit
import XCTest
@testable import WatchBridge
import WatchProtocol

final class LiveActivityTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func limits(five: Int = 40, state: AccountState = .working, prompts: Int = 0) -> LiveLimits {
        LiveLimits(accounts: [.init(id: "default", name: "lajward.dev", state: state, five: five, week: 20)],
                   prompts: prompts, updated: t0.timeIntervalSince1970)
    }

    func device(wants: Bool? = true, token: String? = "tok", start: String? = "start", startedAt: Date? = nil) -> Device {
        var d = Device(id: "dev-1", name: "iPhone", tokenHash: "", createdAt: t0)
        d.liveActivity = wants; d.activityToken = token; d.activityStartToken = start; d.activityStartedAt = startedAt ?? t0
        return d
    }

    func testFirstSnapshotSendsAnUpdate() {
        let plan = LiveActivityDriver().plan(for: device(), limits(), macName: "Mac", now: t0)
        XCTAssertEqual(plan.map(\.push.event), [.update])
        XCTAssertEqual(plan.first?.token, "tok")
    }

    func testSmallChangesAreRationed() {
        let d = LiveActivityDriver(), dev = device()
        _ = d.plan(for: dev, limits(five: 40), macName: "Mac", now: t0)
        XCTAssertTrue(d.plan(for: dev, limits(five: 41), macName: "Mac", now: t0 + 30).isEmpty)
        let later = d.plan(for: dev, limits(five: 42), macName: "Mac", now: t0 + 130)
        XCTAssertEqual(later.first?.push.priority, 5)
    }

    func testStateChangesGoOutAtOnce() {
        let d = LiveActivityDriver(), dev = device()
        _ = d.plan(for: dev, limits(), macName: "Mac", now: t0)
        let p = d.plan(for: dev, limits(five: 100, state: .limited), macName: "Mac", now: t0 + 5)
        XCTAssertEqual(p.first?.push.priority, 10)
        XCTAssertEqual(d.plan(for: dev, limits(prompts: 1), macName: "Mac", now: t0 + 6).count, 1)
    }

    func testQuietActivityGetsAHeartbeat() {
        let d = LiveActivityDriver(), dev = device()
        _ = d.plan(for: dev, limits(), macName: "Mac", now: t0)
        XCTAssertTrue(d.plan(for: dev, limits(), macName: "Mac", now: t0 + LiveActivityDriver.heartbeat - 15).isEmpty)
        XCTAssertEqual(d.plan(for: dev, limits(), macName: "Mac", now: t0 + LiveActivityDriver.heartbeat + 1).count, 1)
    }

    func testHeartbeatKeepsAQuietActivityFreshWithinBudget() {
        let d = LiveActivityDriver(), dev = device()
        var sends: [ActivityPush] = []
        // An hour of unchanged snapshots at the Mac's 15 s poll.
        for i in 0...240 {
            sends += d.plan(for: dev, limits(), macName: "Mac", now: t0 + Double(i) * 15).map(\.push)
        }
        XCTAssertEqual(sends.count, 13, "the first update, then one every 5 minutes")
        XCTAssertTrue(sends.dropFirst().allSatisfy { $0.priority == 5 }, "heartbeats don't spend the push budget")
        // Each push's stale date lands after the next one arrives, with room for one to go missing.
        for (a, b) in zip(sends, sends.dropFirst()) {
            XCTAssertGreaterThan(a.staleDate!.timeIntervalSince(b.now), LiveActivityDriver.heartbeat)
        }
        XCTAssertGreaterThan(ActivityPush.staleAfter, 2 * LiveActivityDriver.heartbeat)
    }

    func testEveryPushCarriesAStaleDate() throws {
        func aps(_ e: ActivityPush.Event) throws -> [String: Any] {
            let push = ActivityPush(event: e, state: limits(), macName: "Mac", important: false, now: t0)
            let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: push.payload()) as? [String: Any])
            return try XCTUnwrap(obj["aps"] as? [String: Any])
        }
        let expected = Int(t0.timeIntervalSince1970 + ActivityPush.staleAfter)
        XCTAssertEqual(try aps(.start)["stale-date"] as? Int, expected)
        XCTAssertEqual(try aps(.update)["stale-date"] as? Int, expected)
        XCTAssertNil(try aps(.end)["stale-date"])
        XCTAssertEqual(ActivityPush.staleAfter, 12 * 60)
    }

    func testMacPushesLeaveConnectedOutAndOldContentDecodes() throws {
        let push = ActivityPush(event: .update, state: limits(), macName: "Mac", important: false, now: t0)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: push.payload()) as? [String: Any])
        let content = try XCTUnwrap((obj["aps"] as? [String: Any])?["content-state"] as? [String: Any])
        XCTAssertNil(content["connected"], "a push from the Mac clears the phone's offline mark")
        let old = #"{"accounts":[],"hidden":0,"prompts":0,"working":0,"updated":1800000000}"#
        let back = try JSONDecoder().decode(LiveLimits.self, from: Data(old.utf8))
        XCTAssertNil(back.connected)
        XCTAssertFalse(back.disconnected)
        var marked = limits()
        marked.connected = false
        XCTAssertTrue(try JSONDecoder().decode(LiveLimits.self, from: JSONEncoder().encode(marked)).disconnected)
    }

    // MARK: Going offline

    func content(_ push: ActivityPush) throws -> (aps: [String: Any], content: [String: Any]) {
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: push.payload()) as? [String: Any])
        let aps = try XCTUnwrap(obj["aps"] as? [String: Any])
        return (aps, try XCTUnwrap(aps["content-state"] as? [String: Any]))
    }

    func testOfflinePushIsUrgentStaleAtOnceAndMarked() throws {
        let push = ActivityPush.offline(limits(), reason: LiveLimits.Offline.sleep, macName: "Mac", now: t0)
        XCTAssertEqual(push.event, .update)
        XCTAssertEqual(push.priority, 10)
        let (aps, content) = try content(push)
        XCTAssertEqual(aps["event"] as? String, "update")
        XCTAssertEqual(aps["stale-date"] as? Int, Int(t0.timeIntervalSince1970), "old widgets show offline via isStale")
        XCTAssertEqual(aps["timestamp"] as? Int, Int(t0.timeIntervalSince1970))
        XCTAssertEqual(content["offline"] as? String, "sleep")
        XCTAssertEqual(content["connected"] as? Bool, false, "old widgets show offline via connected")
        XCTAssertEqual(content["updated"] as? Double, t0.timeIntervalSince1970, "last seen stays the snapshot's time")
        XCTAssertLessThan(push.wire().count, 4096)
    }

    func testOfflineFlagDecodesInTheContentState() throws {
        let push = ActivityPush.offline(limits(), reason: LiveLimits.Offline.quit, macName: "Mac", now: t0)
        let state = try JSONDecoder().decode(LiveLimits.self, from: JSONSerialization.data(withJSONObject: content(push).content))
        XCTAssertEqual(state.offline, "quit")
        XCTAssertTrue(state.disconnected)
        XCTAssertEqual(state.accounts, limits().accounts)
        // A reason this build doesn't know still decodes, and still reads as offline.
        var future = try content(push).content
        future["offline"] = "restart"
        XCTAssertTrue(try JSONDecoder().decode(LiveLimits.self, from: JSONSerialization.data(withJSONObject: future)).disconnected)
        // Ordinary pushes leave it out.
        let normal = ActivityPush(event: .update, state: limits(), macName: "Mac", important: true, now: t0)
        XCTAssertNil(try content(normal).content["offline"])
    }

    func testGoingOfflineTellsRunningActivitiesThenHoldsUntilWake() {
        let d = LiveActivityDriver()
        var off = device()
        off.id = "dev-off"
        off.liveActivity = false
        var noToken = device(token: nil)
        noToken.id = "dev-2"
        _ = d.plan(for: device(), limits(), macName: "Mac", now: t0)
        let sends = d.goingOffline([device(), off, noToken], limits(five: 50), reason: "sleep", macName: "Mac", now: t0 + 60)
        XCTAssertEqual(sends.map(\.deviceId), ["dev-1"])
        XCTAssertEqual(sends.first?.token, "tok")
        XCTAssertEqual(sends.first?.push.state.offline, "sleep")
        XCTAssertEqual(sends.first?.push.state.accounts.first?.five, 50)
        XCTAssertTrue(d.isSuspended)
        // Snapshots on the way down (or in a dark wake) don't undo it, not even a heartbeat or a state change.
        XCTAssertTrue(d.plan(for: device(), limits(five: 100, state: .limited), macName: "Mac", now: t0 + 61).isEmpty)
        XCTAssertTrue(d.plan(for: device(), limits(), macName: "Mac", now: t0 + 3600).isEmpty)
        // Awake: the very next snapshot goes out at once, urgent and online.
        d.resume()
        XCTAssertFalse(d.isSuspended)
        let back = d.plan(for: device(), limits(five: 50), macName: "Mac", now: t0 + 3601)
        XCTAssertEqual(back.count, 1)
        XCTAssertEqual(back.first?.push.priority, 10)
        XCTAssertNil(back.first?.push.state.offline)
        XCTAssertNil(back.first?.push.state.connected)
        XCTAssertEqual(back.first?.push.staleDate, t0 + 3601 + ActivityPush.staleAfter)
    }

    func testNothingGoesOutWithoutTheRelay() {
        let p = Pusher(), push = ActivityPush.offline(limits(), reason: "quit", macName: "Mac", now: t0)
        XCTAssertNil(p.request(push, token: "tok", to: device()))
        let got = expectation(description: "done")
        p.send(push, token: "tok", to: device(), gone: {}, done: { status in
            XCTAssertEqual(status, 0)
            got.fulfill()
        })
        wait(for: [got], timeout: 1)
    }

    func testThePushIsSealedForItsPhone() throws {
        let identity = RelayIdentity(macId: "room", macSecret: "secret", staticKey: "")
        let p = Pusher(endpoint: .init(relay: "wss://relay.example", identity: identity))
        var d = device()
        let push = ActivityPush.offline(limits(), reason: "sleep", macName: "Rashid's Mac", now: t0)
        XCTAssertNil(p.request(push, token: "tok", to: d), "an app without a push key gets none, rather than a readable one")
        d.pushKey = testKey
        let r = try XCTUnwrap(p.request(push, token: "tok", to: d))
        let b = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(r.httpBody)) as? [String: Any])
        XCTAssertEqual(b["type"] as? String, "liveactivity")
        XCTAssertEqual(b["priority"] as? Int, 10)
        XCTAssertEqual(b["token"] as? String, "tok")
        let content = try XCTUnwrap((b["aps"] as? [String: Any])?["content-state"] as? [String: Any])
        XCTAssertEqual(Set(content.keys), ["accounts", "hidden", "prompts", "working", "updated", "sealed"])
        XCTAssertEqual((content["accounts"] as? [Any])?.count, 0)
        XCTAssertFalse(String(decoding: try XCTUnwrap(r.httpBody), as: UTF8.self).contains("Rashid"))
        let state = try JSONDecoder().decode(LiveLimits.self, from: JSONSerialization.data(withJSONObject: content))
        let shown = state.opened(key: testKey)
        XCTAssertNil(shown.sealed)
        XCTAssertEqual(shown.mac, "Rashid's Mac")
        XCTAssertEqual(shown.offline, "sleep")
        XCTAssertEqual(shown.accounts, limits().accounts)
        XCTAssertNotNil(state.opened(key: PushSeal.newKey()).sealed, "another key leaves it sealed")
    }

    func testStartsRemotelyWhenWantedWithoutAnActivity() {
        let d = LiveActivityDriver(), dev = device(token: nil)
        XCTAssertEqual(d.plan(for: dev, limits(), macName: "Mac", now: t0).map(\.push.event), [.start])
        XCTAssertTrue(d.plan(for: dev, limits(), macName: "Mac", now: t0 + 60).isEmpty, "start is retried only every 10 min")
    }

    func testOnlyOneRemoteStartUntilItsActivityReports() {
        var dev = device(token: nil)
        dev.activityStartSentAt = t0
        // A fresh driver, as after the Mac app restarted.
        XCTAssertTrue(LiveActivityDriver().plan(for: dev, limits(), macName: "Mac", now: t0 + 3600).isEmpty)
        XCTAssertEqual(LiveActivityDriver().plan(for: dev, limits(), macName: "Mac", now: t0 + 8 * 3600 + 1).map(\.push.event), [.start])
    }

    func testAStartAsksForAnUpdateTokenAndUpdatesDont() throws {
        for (event, want) in [(ActivityPush.Event.start, 1), (.update, nil)] {
            let p = ActivityPush(event: event, state: limits(), macName: "Mac", important: true, now: t0)
            let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: p.payload()) as? [String: Any])
            XCTAssertEqual((obj["aps"] as? [String: Any])?["input-push-token"] as? Int, want)
        }
    }

    func testChatsStartingOrFinishingGoOutAtHighPriority() {
        let d = LiveActivityDriver(), dev = device()
        func working(_ n: Int) -> LiveLimits { var l = limits(); l.working = n; return l }
        _ = d.plan(for: dev, working(0), macName: "Mac", now: t0)
        XCTAssertTrue(d.plan(for: dev, working(1), macName: "Mac", now: t0 + 10).isEmpty)
        XCTAssertEqual(d.plan(for: dev, working(1), macName: "Mac", now: t0 + 31).first?.push.priority, 10)
    }

    func testRemoteStartNamesTheDeviceInItsAttributes() throws {
        let plan = LiveActivityDriver().plan(for: device(token: nil), limits(), macName: "Mac", now: t0)
        let push = try XCTUnwrap(plan.first?.push)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: push.payload()) as? [String: Any])
        let attrs = try XCTUnwrap((obj["aps"] as? [String: Any])?["attributes"] as? [String: String])
        XCTAssertEqual(attrs, ["macName": "Mac", "deviceId": "dev-1"])
    }

    func testDoesNotStartRemotelyWhileTheAppIsOpen() {
        var dev = device(token: nil)
        dev.lastSeenAt = t0 - 20
        XCTAssertTrue(LiveActivityDriver().plan(for: dev, limits(), macName: "Mac", now: t0).isEmpty)
    }

    func testRollsOverBeforeTheEightHourCap() {
        let dev = device(startedAt: t0)
        let plan = LiveActivityDriver().plan(for: dev, limits(), macName: "Mac", now: t0 + 8 * 3600)
        XCTAssertEqual(plan.map(\.push.event), [.end, .start])
        XCTAssertEqual(plan.map(\.token), ["tok", "start"])
    }

    func testTurnedOffEndsIt() {
        XCTAssertEqual(LiveActivityDriver().plan(for: device(wants: false), limits(), macName: "Mac", now: t0).map(\.push.event), [.end])
        XCTAssertTrue(LiveActivityDriver().plan(for: device(wants: false, token: nil), limits(), macName: "Mac", now: t0).isEmpty)
    }

    func testPayloadShape() throws {
        let push = ActivityPush(event: .start, state: limits(), macName: "Mac", important: true, now: t0)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: push.payload()) as? [String: Any])
        let aps = try XCTUnwrap(obj["aps"] as? [String: Any])
        XCTAssertEqual(aps["event"] as? String, "start")
        XCTAssertEqual(aps["attributes-type"] as? String, "LimitsActivityAttributes")
        XCTAssertEqual((aps["attributes"] as? [String: String])?["macName"], "Mac")
        XCTAssertNil(aps["alert"], "the relay adds its own words")
        let content = try XCTUnwrap(aps["content-state"] as? [String: Any])
        let back = try JSONDecoder().decode(LiveLimits.self, from: JSONSerialization.data(withJSONObject: content))
        var want = limits()
        want.mac = "Mac"
        XCTAssertEqual(back, want)
        XCTAssertLessThan(push.wire().count, 4096)
    }

    func testFourBusyAccountsFitInAPush() {
        let accounts = (0..<LiveLimits.maxAccounts).map {
            LiveLimits.Account(id: "account-\($0)", name: "some-long-domain-name-\($0).example.com", org: "An Organisation Name",
                               state: .limited, five: 100, week: 99, fiveResets: 1_800_000_000, weekResets: 1_800_000_000,
                               limitedUntil: 1_800_000_000, working: 3)
        }
        let push = ActivityPush(event: .start, state: LiveLimits(accounts: accounts, hidden: 3, prompts: 9, working: 9,
                                                                updated: 1_800_000_000), macName: "Rashid's MacBook Pro",
                                important: true, now: t0)
        XCTAssertLessThan(push.wire().count, 4096)
    }

    func testPushWithAsksFitsTheLimit() {
        let accounts = (0..<LiveLimits.maxAccounts).map {
            LiveLimits.Account(id: "account-\($0)", name: "some-long-domain-name-\($0).example.com", org: "An Organisation Name",
                               state: .limited, five: 100, week: 99, fiveResets: 1_800_000_000, weekResets: 1_800_000_000,
                               limitedUntil: 1_800_000_000, working: 3)
        }
        // As long as `LiveAsk` clips them, in a two-byte script.
        func wide(_ n: Int) -> String { String(repeating: "ب", count: n) }
        let asks = (0..<LiveAsk.maxCount).map {
            LiveAsk(id: "local_\(UUID().uuidString)/toolu_\($0)", chat: "local_\(UUID().uuidString)", title: wide(40), account: wide(24),
                    summary: wide(80), kind: .choice, options: [wide(24), wide(24), wide(24), wide(24)], question: wide(400))
        }
        let state = LiveLimits(accounts: accounts, hidden: 3, prompts: 9, working: 9, updated: 1_800_000_000, asks: asks).fitted()
        let push = ActivityPush(event: .start, state: state, macName: "Rashid's MacBook Pro", important: true, now: t0)
        XCTAssertLessThan(push.wire().count, 4096)
        XCTAssertFalse(state.asks?.isEmpty ?? true)
    }

    func testAnAskChangingIsImportant() {
        var a = limits(five: 40), b = limits(five: 40)
        a.prompts = 1; b.prompts = 1
        a.asks = [LiveAsk(id: "p1", chat: "c", title: "t", account: "w", summary: "s", kind: .permission)]
        b.asks = [LiveAsk(id: "p2", chat: "c", title: "t", account: "w", summary: "s", kind: .permission)]
        XCTAssertTrue(LiveActivityDriver.isImportant(from: a, to: b), "one prompt answered, the next one waiting")
        XCTAssertFalse(LiveActivityDriver.isImportant(from: a, to: a))
    }

    func testImportanceThresholds() {
        XCTAssertFalse(LiveActivityDriver.isImportant(from: limits(five: 40), to: limits(five: 45)))
        XCTAssertTrue(LiveActivityDriver.isImportant(from: limits(five: 88), to: limits(five: 91)))
        XCTAssertTrue(LiveActivityDriver.isImportant(from: limits(five: 70), to: limits(five: 2)), "a reset")
    }

    func testSplitName() {
        XCTAssertEqual(LiveLimits.split("rashid@lajward.dev (Hamagan)").title, "lajward.dev")
        XCTAssertEqual(LiveLimits.split("rashid@lajward.dev (Hamagan)").org, "Hamagan")
        XCTAssertEqual(LiveLimits.split("Work").title, "Work")
    }
}

private let testKey = PushSeal.newKey()

private extension ActivityPush {
    /// The payload as Apple gets it.
    func wire() -> Data { (try? JSONSerialization.data(withJSONObject: ["aps": aps(key: testKey) ?? [:]])) ?? Data() }

    /// The payload as the phone reads it, its state opened.
    func payload() -> Data {
        guard var aps = aps(key: testKey), let content = aps["content-state"],
              let d = try? JSONSerialization.data(withJSONObject: content),
              let state = try? JSONDecoder().decode(LiveLimits.self, from: d).opened(key: testKey),
              let open = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) else { return Data() }
        aps["content-state"] = open
        return (try? JSONSerialization.data(withJSONObject: ["aps": aps], options: [.sortedKeys])) ?? Data()
    }
}
