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

    func testFetchSuccessSendsTokenAndKeepsReading() throws {
        let now = Date(timeIntervalSince1970: 1_796_466_000)
        let body = try fixture("api-usage")
        var sent: URLRequest?
        let store = LiveUsageStore(tokens: { _ in .success(OAuthToken(accessToken: "tok", expiresAt: now.addingTimeInterval(3600),
                                                                      scopes: ["user:profile"])) },
                                   transport: { req in sent = req; return self.http(200, body) })
        let s = store.fetchNow(dir2, now: now)
        XCTAssertEqual(sent?.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        XCTAssertEqual(sent?.value(forHTTPHeaderField: "anthropic-beta"), "oauth-2025-04-20")
        XCTAssertEqual(sent?.url, UsageAPI.url)
        XCTAssertNil(s.error)
        XCTAssertEqual(s.reading?.fiveHour, 12)
        XCTAssertEqual(s.nextFetch, now.addingTimeInterval(300))

        // A later 401 keeps the last reading and says why.
        let store2 = LiveUsageStore(tokens: { _ in .success(OAuthToken(accessToken: "tok")) },
                                    transport: { _ in self.http(200, body) })
        store2.fetchNow(dir2, now: now)
        let failing = LiveUsageStore(tokens: { _ in .success(OAuthToken(accessToken: "tok")) },
                                     transport: { _ in self.http(401, Data(#"{"error":{"message":"Invalid bearer token"}}"#.utf8)) })
        let f = failing.fetchNow(dir2, now: now)
        XCTAssertEqual(f.error, .http(401, "Invalid bearer token"))
        XCTAssertEqual("\(f.error!)", "HTTP 401 token rejected: Invalid bearer token")
    }

    func testFetchFailureReasons() {
        let now = Date(timeIntervalSince1970: 1_796_466_000)
        var calls = 0
        let expired = LiveUsageStore(tokens: { _ in .success(OAuthToken(accessToken: "t", expiresAt: now.addingTimeInterval(-7200))) },
                                     transport: { _ in calls += 1; return self.http(200, Data()) })
        XCTAssertEqual(expired.fetchNow(dir2, now: now).error, .tokenExpired(now.addingTimeInterval(-7200)))
        XCTAssertEqual(calls, 0, "an expired token is never sent")

        let noScope = LiveUsageStore(tokens: { _ in .success(OAuthToken(accessToken: "t", scopes: ["user:inference"])) },
                                     transport: { _ in calls += 1; return self.http(200, Data()) })
        XCTAssertEqual(noScope.fetchNow(dir2, now: now).error, .missingScope("user:profile"))
        XCTAssertEqual(calls, 0)

        let denied = LiveUsageStore(tokens: { _ in .failure(.keychainDenied(-128)) }, transport: { _ in self.http(200, Data()) })
        let d = denied.fetchNow(dir2, now: now)
        XCTAssertEqual(d.error, .keychainDenied(-128))
        XCTAssertEqual(d.nextFetch, now.addingTimeInterval(6 * 3600), "don't keep prompting after a refusal")

        let limited = LiveUsageStore(tokens: { _ in .success(OAuthToken(accessToken: "t")) },
                                     transport: { _ in self.http(429, Data(), headers: ["Retry-After": "600"]) })
        let l = limited.fetchNow(dir2, now: now)
        XCTAssertEqual(l.error, .rateLimited(now.addingTimeInterval(600)))
        XCTAssertEqual(l.nextFetch, now.addingTimeInterval(600))

        let offline = LiveUsageStore(tokens: { _ in .success(OAuthToken(accessToken: "t")) },
                                     transport: { _ in .failure(URLError(.notConnectedToInternet)) })
        guard case .network = offline.fetchNow(dir2, now: now).error else { return XCTFail("expected network error") }
    }

    func testStatusStartsOneBackgroundFetch() {
        let done = expectation(description: "fetched")
        let store = LiveUsageStore(tokens: { _ in .failure(.noLogin("none")) },
                                   transport: { _ in self.http(200, Data()) })
        store.interval = 300
        XCTAssertNil(store.status(for: dir2).error)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { done.fulfill() }
        wait(for: [done], timeout: 2)
        XCTAssertEqual(store.status(for: dir2).error, .noLogin("none"))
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
