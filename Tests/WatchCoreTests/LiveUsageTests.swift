import XCTest
@testable import WatchCore

final class LiveUsageTests: XCTestCase {
    func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/usage"))
        return try Data(contentsOf: url)
    }

    let home = URL(fileURLWithPath: "/Users/someone")
    var dir2: CLIConfigDir {
        CLIConfigDir(dir: home.appendingPathComponent(".claude-2"), isDefault: false, home: home,
                     account: CLIAccount(accountUuid: "acct", orgUuid: "org-1", email: nil))
    }

    // MARK: Parsing

    func testUsageAPIPayload() throws {
        let at = Date(timeIntervalSince1970: 1_796_466_000)
        let r = try UsageAPI.parse(try fixture("api-usage"), at: at)
        XCTAssertEqual(r.source, .api)
        XCTAssertEqual(r.at, at)
        XCTAssertEqual(r.fiveHour, 12)
        XCTAssertEqual(r.weekly, 33)
        // Six fraction digits and an offset, as the endpoint sends them.
        let five = try XCTUnwrap(r.fiveHourResetsAt).timeIntervalSince1970
        XCTAssertEqual(five, ISO8601DateFormatter().date(from: "2026-12-05T18:00:00Z")!.timeIntervalSince1970 + 0.442017,
                       accuracy: 0.001)
        XCTAssertNotNil(r.weeklyResetsAt)
    }

    func testUsageAPILimitsListShape() throws {
        let r = try UsageAPI.parse(try fixture("api-usage-limits"), at: Date())
        XCTAssertEqual(r.fiveHour, 65.5)
        XCTAssertEqual(r.weekly, 11)
        XCTAssertEqual(r.fiveHourResetsAt, ISO8601DateFormatter().date(from: "2026-12-05T17:30:00Z"))
        XCTAssertEqual(r.weeklyResetsAt, Date(timeIntervalSince1970: 1_796_795_400))
    }

    func testUsageAPIErrorAndUnknownShapeSaySo() throws {
        XCTAssertThrowsError(try UsageAPI.parse(try fixture("api-error"), at: Date())) { e in
            XCTAssertEqual(e as? UsageFetchError, .badPayload("OAuth token does not meet scope requirement user:profile"))
        }
        XCTAssertThrowsError(try UsageAPI.parse(Data(#"{"something_else": 1}"#.utf8), at: Date())) { e in
            XCTAssertEqual("\(e)", "unreadable answer: no five_hour / seven_day (keys: something_else)")
        }
        XCTAssertThrowsError(try UsageAPI.parse(Data("<html>".utf8), at: Date()))
    }

    func testStatuslineCacheAsWrittenOnThisMac() throws {
        let r = try StatuslineCache.parse(try fixture("statusline-usage-cache"), modified: nil)
        XCTAssertEqual(r.source, .statusline)
        XCTAssertEqual(r.at, Date(timeIntervalSince1970: 1_796_466_522))
        XCTAssertEqual(r.fiveHour, 7)
        XCTAssertEqual(r.fiveHourResetsAt, Date(timeIntervalSince1970: 1_796_479_800))
        XCTAssertEqual(r.weekly, 19)
        XCTAssertNil(r.weeklyResetsAt)
    }

    func testStatuslineRawRateLimitsShape() throws {
        let r = try StatuslineCache.parse(try fixture("statusline-rate-limits"), modified: nil)
        XCTAssertEqual(r.fiveHour, 65)
        XCTAssertEqual(r.weekly, 11)
        XCTAssertEqual(r.weeklyResetsAt, Date(timeIntervalSince1970: 1_796_795_400))
        XCTAssertEqual(r.at, Date(timeIntervalSince1970: 1_796_466_427))
    }

    func testStatuslineReadFromDisk() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let d = CLIConfigDir(dir: tmp, isDefault: false, home: home)
        XCTAssertEqual(try? StatuslineCache.read(d).get(), nil)
        if case .failure(let e) = StatuslineCache.read(d) { XCTAssertEqual(e, .noFile) }

        try fixture("statusline-usage-cache").write(to: tmp.appendingPathComponent(".usage-cache.json"))
        let now = Date(timeIntervalSince1970: 1_796_466_600)
        XCTAssertEqual(try StatuslineCache.read(d, now: now).get().fiveHour, 7)
        // Weeks old: says nothing about now.
        guard case .failure(.stale) = StatuslineCache.read(d, now: now.addingTimeInterval(30 * 86400)) else {
            return XCTFail("expected stale")
        }
    }

    func testCredentials() throws {
        let t = try ClaudeCredentials.parse(try fixture("credentials"))
        XCTAssertEqual(t.accessToken, "sk-ant-oat01-REDACTED")
        XCTAssertEqual(t.expiresAt, Date(timeIntervalSince1970: 1_796_480_000))
        XCTAssertTrue(t.scopes?.contains("user:profile") ?? false)
        // Stored hex-encoded.
        let hex = try fixture("credentials").map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(try ClaudeCredentials.parse(Data(hex.utf8)), t)
        XCTAssertThrowsError(try ClaudeCredentials.parse(try fixture("credentials-sealed"))) { e in
            XCTAssertEqual(e as? UsageFetchError, .sealedLogin)
        }
        XCTAssertThrowsError(try ClaudeCredentials.parse(Data(#"{"primaryApiKey":"x"}"#.utf8)))
    }

    func testKeychainServiceNames() {
        let def = CLIConfigDir(dir: home.appendingPathComponent(".claude"), isDefault: true, home: home)
        XCTAssertEqual(ClaudeCredentials.keychainServices(for: def).first, "Claude Code-credentials")
        // sha256("/Users/someone/.claude-2") starts 9e433002.
        let s = ClaudeCredentials.keychainServices(for: dir2)
        XCTAssertEqual(s.first, "Claude Code-credentials-9e433002")
        XCTAssertEqual(Set(s).count, s.count)
    }

    // MARK: Fetching

    func http(_ code: Int, _ body: Data, headers: [String: String] = [:]) -> Result<(Data, HTTPURLResponse), Error> {
        .success((body, HTTPURLResponse(url: UsageAPI.url, statusCode: code, httpVersion: nil, headerFields: headers)!))
    }

    /// A store whose token comes from `.credentials.json` (no Keychain); the Keychain reader must never run.
    func fileStore(_ token: Result<OAuthToken, UsageFetchError>,
                   transport: @escaping LiveUsageStore.Transport) -> LiveUsageStore {
        LiveUsageStore(file: { _ in token }, keychain: { _ in XCTFail("Keychain read on a poll"); return .failure(.noLogin("")) },
                       transport: transport)
    }

    func testFetchSuccessSendsTokenAndKeepsReading() throws {
        let now = Date(timeIntervalSince1970: 1_796_466_000)
        let body = try fixture("api-usage")
        var sent: URLRequest?
        let store = fileStore(.success(OAuthToken(accessToken: "tok", expiresAt: now.addingTimeInterval(3600),
                                                  scopes: ["user:profile"])),
                              transport: { req in sent = req; return self.http(200, body) })
        let s = store.fetchNow(dir2, access: .onRequest, now: now)
        XCTAssertEqual(sent?.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        XCTAssertEqual(sent?.value(forHTTPHeaderField: "anthropic-beta"), "oauth-2025-04-20")
        XCTAssertEqual(sent?.url, UsageAPI.url)
        XCTAssertNil(s.error)
        XCTAssertEqual(s.reading?.fiveHour, 12)
        XCTAssertEqual(s.nextFetch, now.addingTimeInterval(300))

        // A later 401 keeps the last reading and says why.
        let failing = fileStore(.success(OAuthToken(accessToken: "tok")),
                                transport: { _ in self.http(401, Data(#"{"error":{"message":"Invalid bearer token"}}"#.utf8)) })
        let f = failing.fetchNow(dir2, access: .onRequest, now: now)
        XCTAssertEqual(f.error, .http(401, "Invalid bearer token"))
        XCTAssertEqual("\(f.error!)", "HTTP 401 token rejected: Invalid bearer token")
    }

    func testFetchFailureReasons() {
        let now = Date(timeIntervalSince1970: 1_796_466_000)
        var calls = 0
        let expired = fileStore(.success(OAuthToken(accessToken: "t", expiresAt: now.addingTimeInterval(-7200))),
                                transport: { _ in calls += 1; return self.http(200, Data()) })
        XCTAssertEqual(expired.fetchNow(dir2, access: .onRequest, now: now).error, .needsLogin)
        XCTAssertEqual(calls, 0, "an expired token is never sent")

        let noScope = fileStore(.success(OAuthToken(accessToken: "t", scopes: ["user:inference"])),
                                transport: { _ in calls += 1; return self.http(200, Data()) })
        XCTAssertEqual(noScope.fetchNow(dir2, access: .onRequest, now: now).error, .missingScope("user:profile"))
        XCTAssertEqual(calls, 0)

        let limited = fileStore(.success(OAuthToken(accessToken: "t")),
                                transport: { _ in self.http(429, Data(), headers: ["Retry-After": "600"]) })
        let l = limited.fetchNow(dir2, access: .onRequest, now: now)
        XCTAssertEqual(l.error, .rateLimited(now.addingTimeInterval(600)))
        XCTAssertEqual(l.nextFetch, now.addingTimeInterval(600))

        let offline = fileStore(.success(OAuthToken(accessToken: "t")),
                                transport: { _ in .failure(URLError(.notConnectedToInternet)) })
        guard case .network = offline.fetchNow(dir2, access: .onRequest, now: now).error else { return XCTFail("expected network error") }
    }

    func testStatusStartsOneBackgroundFetch() {
        let done = expectation(description: "fetched")
        let store = fileStore(.failure(.noLogin("none")), transport: { _ in self.http(200, Data()) })
        store.interval = 300
        XCTAssertNil(store.status(for: dir2, access: .onRequest).error)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { done.fulfill() }
        wait(for: [done], timeout: 2)
        XCTAssertEqual(store.status(for: dir2, access: .onRequest).error, .needsLogin)
    }

    // MARK: When Claude Code's Keychain item may be read

    func testPolicyReadsTheKeychainOnlyOnAClickWhenOptedIn() {
        let now = Date(timeIntervalSince1970: 1_796_466_000)
        let valid = OAuthToken(accessToken: "t", expiresAt: now.addingTimeInterval(3600))
        let expired = OAuthToken(accessToken: "t", expiresAt: now.addingTimeInterval(-60))
        func steps(_ a: UsageAccess, _ t: UsageLoginPolicy.Trigger, _ held: OAuthToken?, sideBySide: Bool = false) -> [UsageLoginPolicy.Step] {
            UsageLoginPolicy.steps(access: a, trigger: t, held: held, now: now, sideBySide: sideBySide)
        }
        // Off: nothing, whatever happens.
        for t in [UsageLoginPolicy.Trigger.poll, .userAction] {
            for h in [nil, valid, expired] { XCTAssertEqual(steps(.off, t, h), [.off]) }
        }
        // A poll never reads the Keychain: not at first, not after expiry.
        XCTAssertEqual(steps(.onRequest, .poll, nil), [.readFile])
        XCTAssertEqual(steps(.onRequest, .poll, expired), [.readFile])
        XCTAssertEqual(steps(.onRequest, .poll, valid), [.useHeld])
        // A click does, unless a valid token is held already or this is the side-by-side build.
        XCTAssertEqual(steps(.onRequest, .userAction, nil), [.readFile, .readKeychain])
        XCTAssertEqual(steps(.onRequest, .userAction, expired), [.readFile, .readKeychain])
        XCTAssertEqual(steps(.onRequest, .userAction, valid), [.useHeld])
        XCTAssertEqual(steps(.onRequest, .userAction, nil, sideBySide: true), [.readFile])
    }

    func testPollsNeverReadTheKeychainOneClickReadsItOnce() throws {
        var now = Date(timeIntervalSince1970: 1_796_466_000)
        var reads = 0, sent = 0
        let body = try fixture("api-usage")
        let store = LiveUsageStore(file: { _ in .failure(.noLogin("no file")) },
                                   keychain: { _ in reads += 1
                                       return .success(OAuthToken(accessToken: "kc", expiresAt: now.addingTimeInterval(4 * 3600))) },
                                   transport: { _ in sent += 1; return self.http(200, body) })
        // Default (off) and on-request polls: no read, no request, and the reason says so.
        XCTAssertEqual(store.fetchNow(dir2, access: .off, now: now).error, .usageOff)
        XCTAssertEqual(store.fetchNow(dir2, access: .onRequest, now: now).error, .needsLogin)
        XCTAssertEqual(reads, 0); XCTAssertEqual(sent, 0)

        // The click: one read, then polls use the held token without reading again.
        let clicked = store.readLogin(dir2, access: .onRequest, now: now)
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(clicked.reading?.fiveHour, 12)
        XCTAssertEqual(clicked.keychainTokenExpires, now.addingTimeInterval(4 * 3600))
        for _ in 0..<20 {
            now = now.addingTimeInterval(600)
            _ = store.fetchNow(dir2, access: .onRequest, now: now)
        }
        XCTAssertEqual(reads, 1, "polls reuse the token read on the click")
        XCTAssertGreaterThan(sent, 1)

        // Expired: polls stop and say so, still without reading.
        now = now.addingTimeInterval(4 * 3600)
        let after = store.fetchNow(dir2, access: .onRequest, now: now)
        guard case .loginExpired = after.error else { return XCTFail("expected loginExpired, got \(String(describing: after.error))") }
        _ = store.fetchNow(dir2, access: .onRequest, now: now.addingTimeInterval(3600))
        XCTAssertEqual(reads, 1)
        XCTAssertTrue(store.peek(dir2, access: .onRequest).wantsClick(access: .onRequest))

        // Switching off forgets the token.
        XCTAssertEqual(store.status(for: dir2, access: .off, now: now).error, .usageOff)
        XCTAssertEqual(store.peek(dir2, access: .onRequest).error, nil)
    }

    func testADenyIsNeverRetriedOnItsOwn() {
        let now = Date(timeIntervalSince1970: 1_796_466_000)
        var reads = 0
        let store = LiveUsageStore(file: { _ in .failure(.noLogin("no file")) },
                                   keychain: { _ in reads += 1; return .failure(.keychainDenied(errSecUserCanceled)) },
                                   transport: { _ in XCTFail("nothing to send"); return self.http(500, Data()) })
        let d = store.readLogin(dir2, access: .onRequest, now: now)
        XCTAssertEqual(d.error, .keychainDenied(errSecUserCanceled))
        for i in 1...50 { _ = store.fetchNow(dir2, access: .onRequest, now: now.addingTimeInterval(Double(i) * 3600)) }
        XCTAssertEqual(reads, 1, "a Deny stays a Deny until the next click")
        let later = store.peek(dir2, access: .onRequest)
        XCTAssertEqual(later.error, .keychainDenied(errSecUserCanceled))
        XCTAssertTrue(later.wantsClick(access: .onRequest))
        XCTAssertTrue(later.explain(access: .onRequest).hasPrefix("You chose Deny"))
        // Another click asks again: that's the user's choice.
        _ = store.readLogin(dir2, access: .onRequest, now: now)
        XCTAssertEqual(reads, 2)
    }

    func testARejectedTokenWaitsForAClick() {
        let now = Date(timeIntervalSince1970: 1_796_466_000)
        var reads = 0
        let store = LiveUsageStore(file: { _ in .failure(.noLogin("no file")) },
                                   keychain: { _ in reads += 1; return .success(OAuthToken(accessToken: "kc")) },
                                   transport: { _ in self.http(401, Data()) })
        XCTAssertEqual(store.readLogin(dir2, access: .onRequest, now: now).error, .http(401, nil))
        for i in 1...10 { _ = store.fetchNow(dir2, access: .onRequest, now: now.addingTimeInterval(Double(i) * 600)) }
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(store.peek(dir2, access: .onRequest).error, .http(401, nil))
    }

    func testOffAndOnRequestExplainThemselves() {
        let off = LiveUsageStore.offStatus
        XCTAssertTrue(off.explain(access: .off).hasPrefix("Off. Session Watch never reads Claude Code's login"))
        XCTAssertFalse(off.wantsClick(access: .off))
        var waiting = LiveUsageStore.Status(); waiting.error = .needsLogin
        XCTAssertTrue(waiting.explain(access: .onRequest).contains("Click Read Claude Code login"))
        XCTAssertTrue(waiting.wantsClick(access: .onRequest))
    }

    func testUsageAccessIsOffUnlessChosen() throws {
        XCTAssertEqual(Config().usageAccess(for: "terminal:claude-2"), .off)
        let cfg = try JSONCoder.decoder.decode(Config.self, from: Data(#"{"usageAccess":{"terminal:claude-2":"onRequest"}}"#.utf8))
        XCTAssertEqual(cfg.usageAccess(for: "terminal:claude-2"), .onRequest)
        XCTAssertEqual(cfg.usageAccess(for: "terminal"), .off)
        // An unknown value from a newer build doesn't break the config.
        let odd = try JSONCoder.decoder.decode(Config.self, from: Data(#"{"usageAccess":{"terminal":"always"},"pollSeconds":20}"#.utf8))
        XCTAssertEqual(odd.usageAccess(for: "terminal"), .off)
        XCTAssertEqual(odd.pollSeconds, 20)
    }

    // MARK: Session Watch's own Keychain items

    func testKeychainMemoAsksOnceAndRemembersADeny() {
        let memo = KeychainMemo()
        var reads = 0
        XCTAssertEqual(memo.read("a") { reads += 1; return .denied(errSecUserCanceled) }, .denied(errSecUserCanceled))
        XCTAssertEqual(memo.read("a") { reads += 1; return .found(Data("x".utf8)) }, .denied(errSecUserCanceled))
        XCTAssertEqual(reads, 1)
        _ = memo.read("b") { reads += 1; return .found(Data("tok".utf8)) }
        XCTAssertEqual(memo.read("b") { reads += 1; return .notFound }, .found(Data("tok".utf8)))
        XCTAssertEqual(reads, 2)
        // A missing item is looked up again (that never prompts); forgetting re-reads.
        _ = memo.read("c") { reads += 1; return .notFound }
        _ = memo.read("c") { reads += 1; return .notFound }
        XCTAssertEqual(reads, 4)
        memo.forget("a")
        XCTAssertEqual(memo.read("a") { reads += 1; return .found(Data("y".utf8)) }, .found(Data("y".utf8)))
        XCTAssertEqual(KeychainRead(status: errSecUserCanceled, data: nil), .denied(errSecUserCanceled))
        XCTAssertEqual(KeychainRead(status: errSecItemNotFound, data: nil), .notFound)
    }

    // MARK: Combining

    func testAPIFailureFallsBackToStatusline() throws {
        let now = Date(timeIntervalSince1970: 1_796_466_600)
        let line = try StatuslineCache.parse(try fixture("statusline-usage-cache"), modified: nil)
        var api = LiveUsageStore.Status()
        api.error = .tokenExpired(now.addingTimeInterval(-3600))
        let u = AccountUsage.combine(desktop: [], history: [], org: "org-1",
                                     live: [(dir2, api, .success(line))], now: now)
        XCTAssertEqual(u.samples.map(\.fiveHour), [7])
        XCTAssertEqual(u.resets[.fiveHour], Date(timeIntervalSince1970: 1_796_479_800))
        XCTAssertTrue(u.failures.isEmpty)
        XCTAssertTrue(u.source?.hasPrefix("statusline cache (usage API: Claude Code's token expired ") ?? false, u.source ?? "nil")

        let f = Forecaster.forecast(samples: u.samples, window: .fiveHour, rateLimits: [],
                                    knownReset: u.resets[.fiveHour], tokens: { _, _ in 0 }, now: now)
        XCTAssertEqual(f.percent, 7)
        XCTAssertEqual(f.resetsAt, Date(timeIntervalSince1970: 1_796_479_800))
        let w = Forecaster.forecast(samples: u.samples, window: .weekly, rateLimits: [],
                                    knownReset: u.resets[.weekly], tokens: { _, _ in 0 }, now: now)
        XCTAssertEqual(w.percent, 19)

        // After the 5-hour reset passes with no newer reading, the window starts over at 0.
        let later = Date(timeIntervalSince1970: 1_796_479_800 + 600)
        let rolled = Forecaster.forecast(samples: u.samples, window: .fiveHour, rateLimits: [],
                                         knownReset: u.resets[.fiveHour], tokens: { _, _ in 0 }, now: later)
        XCTAssertEqual(rolled.percent, 0)
    }

    func testNewestReadingWinsOverStaleDesktopSamples() throws {
        let now = Date(timeIntervalSince1970: 1_796_466_600)
        var api = LiveUsageStore.Status()
        api.reading = try UsageAPI.parse(try fixture("api-usage"), at: now.addingTimeInterval(-60))
        let old = UsageSample(t: now.addingTimeInterval(-56 * 86400), org: "org-1", fiveHour: 90, weekly: 15)
        let u = AccountUsage.combine(desktop: [old], history: [], org: "org-1",
                                     live: [(dir2, api, .failure(.noFile))], now: now)
        XCTAssertEqual(u.source, "usage API")
        let f = Forecaster.forecast(samples: u.samples, window: .fiveHour, rateLimits: [],
                                    knownReset: u.resets[.fiveHour], tokens: { _, _ in 0 }, now: now)
        XCTAssertEqual(f.percent, 12)
    }

    func testEverySourceFailingExplainsWhy() {
        var api = LiveUsageStore.Status()
        api.error = .noLogin("no Claude Code login for claude-2 (keychain or .credentials.json)")
        let u = AccountUsage.combine(desktop: [], history: [], org: "org-1",
                                     live: [(dir2, api, .failure(.noFile))])
        XCTAssertTrue(u.samples.isEmpty)
        XCTAssertEqual(u.failures, ["usage API: no Claude Code login for claude-2 (keychain or .credentials.json)",
                                    "statusline cache: none written", "no desktop app samples"])

        let f = LimitForecast(percent: nil, error: u.failures.joined(separator: " · "))
        XCTAssertTrue(Fmt.forecast(f, pace: 1000).hasPrefix("no data: usage API: no Claude Code login"))
        XCTAssertEqual(Fmt.forecast(LimitForecast()), "no data yet")

        let desktopOnly = AccountUsage.combine(desktop: [], history: [], org: "", live: [])
        XCTAssertEqual(desktopOnly.failures, ["desktop app hasn't recorded usage"])
    }
}
