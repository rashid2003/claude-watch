import XCTest
@testable import WatchProtocol

final class ProfileOrderTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_790_600_000)
    let day: TimeInterval = 86400

    func account(_ id: String, running: Bool = false, state: AccountState? = nil, lastActive: TimeInterval? = nil,
                 uuid: String? = nil, members: [String]? = nil, sessionsAt: [TimeInterval] = []) -> AccountStatus {
        let p = Profile(id: id, name: id.uppercased(), dataDir: URL(fileURLWithPath: "/tmp/" + id))
        let sessions = sessionsAt.enumerated().map { i, ago in
            SessionStatus(info: SessionInfo(id: "\(id)-\(i)", cliSessionId: nil, priorCliSessionIds: [], profileId: id,
                                            accountUuid: uuid ?? "", title: "t", cwd: "/tmp", model: nil, permissionMode: nil,
                                            lastActivityAt: now.addingTimeInterval(-ago), isArchived: false, desktopError: nil,
                                            desktopErrorAt: nil, hasPendingPermission: false),
                          activity: .idle, tail: TranscriptTail(), tasks: [], tokens5h: 0, tokens7d: 0)
        }
        return AccountStatus(profile: p, memberProfileIds: members ?? [id], alsoOpenIn: [], accountUuid: uuid,
                             running: running, pid: nil, state: state ?? (running ? .free : .offline),
                             limitedUntil: nil, limitKind: nil, fiveHour: LimitForecast(), weekly: LimitForecast(),
                             tokens5h: 0, tokens7d: 0, tokensPerHourNow: 0, sessions: sessions, retryMode: .ui,
                             lastActiveAt: lastActive.map { now.addingTimeInterval(-$0) })
    }

    func ids(_ a: [AccountStatus]) -> [String] { a.map(\.id) }

    func testRunningFirstByRecencyThenStoppedThenLongIdle() {
        let input = [
            account("idle-old", lastActive: 90 * day),
            account("stopped-recent", lastActive: 2 * day),
            account("running-older", running: true, lastActive: 3600),
            account("never"),
            account("stopped-newer", lastActive: 600),
            account("running-newest", running: true, lastActive: 60),
            account("idle-older", lastActive: 200 * day),
        ]
        XCTAssertEqual(ids(ProfileOrder.sorted(input, now: now)),
                       ["running-newest", "running-older", "stopped-newer", "stopped-recent", "idle-old", "idle-older", "never"])
    }

    func testRunningAccountStaysFirstEvenWhenIdleForLong() {
        let input = [account("stopped", lastActive: 60), account("running-stale", running: true, lastActive: 60 * day)]
        XCTAssertEqual(ids(ProfileOrder.sorted(input, now: now)), ["running-stale", "stopped"])
    }

    func testWorkingCountsAsRunning() {
        let input = [account("stopped", lastActive: 10), account("working", state: .working, lastActive: 3600)]
        XCTAssertEqual(ProfileOrder.tier(input[1], now: now), 0)
        XCTAssertEqual(ids(ProfileOrder.sorted(input, now: now)), ["working", "stopped"])
    }

    func testIdleBoundaryIsThirtyDays() {
        XCTAssertEqual(ProfileOrder.tier(account("a", lastActive: 30 * day), now: now), 1)
        XCTAssertEqual(ProfileOrder.tier(account("b", lastActive: 30 * day + 1), now: now), 2)
        XCTAssertEqual(ProfileOrder.tier(account("c"), now: now), 2)
    }

    func testTiesKeepTheirOrder() {
        let input = [account("b"), account("a"), account("c")]
        XCTAssertEqual(ids(ProfileOrder.sorted(input, now: now)), ["b", "a", "c"])
        let running = [account("y", running: true), account("x", running: true)]
        XCTAssertEqual(ids(ProfileOrder.sorted(running, now: now)), ["y", "x"])
    }

    func testFallsBackToNewestListedChatFromOlderMacs() {
        let old = account("old-mac", sessionsAt: [5 * day, 600])
        XCTAssertEqual(ProfileOrder.lastActive(old), now.addingTimeInterval(-600))
        let input = [account("other", lastActive: 3600), old]
        XCTAssertEqual(ids(ProfileOrder.sorted(input, now: now)), ["old-mac", "other"])
    }

    func testProfilesAndLocationsFollowTheirAccounts() {
        let accounts = [account("b", running: true, lastActive: 60, members: ["b", "terminal:claude-2"]), account("a", lastActive: 60)]
        let profiles = ["a", "x", "terminal:claude-2", "b"].map { Profile(id: $0, name: $0, dataDir: URL(fileURLWithPath: "/tmp")) }
        XCTAssertEqual(ProfileOrder.sorted(profiles, profileId: \.id, like: accounts).map(\.id), ["terminal:claude-2", "b", "a", "x"])

        let locs = [ChatLocation(profileId: "a", accountUuid: "u", orgUuid: "o"), ChatLocation(profileId: "b", accountUuid: "v", orgUuid: "o")]
        let snap = Snapshot(at: now, accounts: accounts.reversed(), queue: [], engineOwner: true, scanning: false,
                            locations: locs, profiles: profiles).ordered()
        XCTAssertEqual(snap.accounts.map(\.id), ["b", "a"])
        XCTAssertEqual(snap.locations.map(\.profileId), ["b", "a"])
        XCTAssertEqual(snap.profiles.first?.id, "terminal:claude-2")
    }

    func testLiveLimitsUseTheSameOrder() {
        let snap = Snapshot(at: now, accounts: [account("stopped", lastActive: 60), account("running", running: true, lastActive: 3600)],
                            queue: [], engineOwner: true, scanning: false)
        XCTAssertEqual(LiveLimits(snap).accounts.map(\.id), ["running", "stopped"])
    }

    func testHideKeyPrefersTheSignedInAccount() {
        XCTAssertEqual(account("account-1", uuid: "acct/org").hideKey, "acct/org")
        XCTAssertEqual(account("terminal:claude-1").hideKey, "profile:terminal:claude-1")
    }

    func testNewFieldsRoundTripAndOldPayloadsDecode() throws {
        var snap = Snapshot(at: now, accounts: [account("a", lastActive: 60)], queue: [], engineOwner: true, scanning: false)
        snap.hiddenAccounts = [HiddenAccount(id: "acct/org", name: "Old", lastActiveAt: now)]
        let back = try WireCoder.decoder.decode(Snapshot.self, from: WireCoder.encoder.encode(snap))
        XCTAssertEqual(back.accounts.first?.lastActiveAt, now.addingTimeInterval(-60))
        XCTAssertEqual(back.hiddenAccounts, snap.hiddenAccounts)

        // An account from a Mac without `lastActiveAt` / `hiddenAccounts`.
        var json = try JSONSerialization.jsonObject(with: WireCoder.encoder.encode(snap)) as! [String: Any]
        json["hiddenAccounts"] = nil
        var accounts = json["accounts"] as! [[String: Any]]
        accounts[0]["lastActiveAt"] = nil
        json["accounts"] = accounts
        let old = try WireCoder.decoder.decode(Snapshot.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(old.accounts.first?.lastActiveAt)
        XCTAssertTrue(old.hiddenAccounts.isEmpty)
    }

    func testHidingLeavesTheAccountOutOfEveryList() {
        let hiddenAcct = account("account-2", lastActive: 600, uuid: "acct2/org", members: ["account-2", "terminal:claude-2"])
        let shown = account("account-1", running: true, lastActive: 60, uuid: "acct1/org")
        let profiles = ["account-1", "account-2", "terminal:claude-2"].map { Profile(id: $0, name: $0, dataDir: URL(fileURLWithPath: "/tmp")) }
        let prompt = { (id: String, profile: String) in
            PendingPrompt(id: id, chatId: "c", profileId: profile, chatTitle: "t", toolName: "Bash", summary: "s", source: .desktop, at: self.now)
        }
        let item = { (profile: String) in
            RetryItem(sessionId: profile, cliSessionId: nil, profileId: profile, title: "t", cwd: "/tmp", failedAt: self.now,
                      resetsAt: nil, status: .waiting, attempts: 0, lastAttemptAt: nil, lastMode: nil, note: nil)
        }
        let snap = Snapshot(at: now, accounts: [hiddenAcct, shown], queue: [item("terminal:claude-2"), item("account-1")],
                            engineOwner: true, scanning: false,
                            locations: [ChatLocation(profileId: "account-2", accountUuid: "acct2", orgUuid: "org"),
                                        ChatLocation(profileId: "account-1", accountUuid: "acct1", orgUuid: "org")],
                            profiles: profiles, prompts: [prompt("p1", "terminal:claude-2"), prompt("p2", "account-1")])
        let h = snap.hiding(["acct2/org"])
        XCTAssertEqual(h.accounts.map(\.id), ["account-1"])
        XCTAssertEqual(h.profiles.map(\.id), ["account-1"])
        XCTAssertEqual(h.locations.map(\.profileId), ["account-1"])
        XCTAssertEqual(h.prompts.map(\.id), ["p2"])
        XCTAssertEqual(h.queue.map(\.profileId), ["account-1"])
        XCTAssertEqual(h.hiddenAccounts, [HiddenAccount(id: "acct2/org", name: "ACCOUNT-2", lastActiveAt: now.addingTimeInterval(-600))])
        XCTAssertEqual(h.sessions.count, 0)

        // Nothing hidden, or a key no account has: unchanged.
        XCTAssertEqual(snap.hiding([]).accounts.count, 2)
        XCTAssertEqual(snap.hiding(["gone/org"]).accounts.count, 2)
        XCTAssertTrue(snap.hiding(["gone/org"]).hiddenAccounts.isEmpty)
    }

    func testVisibilityBodyRoundTrips() throws {
        let b = AccountVisibilityBody(requestId: "r", key: "acct/org", hidden: true)
        let back = try WireCoder.decoder.decode(AccountVisibilityBody.self, from: WireCoder.encoder.encode(b))
        XCTAssertEqual(back.key, "acct/org")
        XCTAssertTrue(back.hidden)
    }
}
