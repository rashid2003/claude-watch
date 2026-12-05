import XCTest
@testable import WatchProtocol

final class AppVersionTests: XCTestCase {
    func v(_ s: String) -> AppVersion { AppVersion(s)! }

    func testParses() {
        XCTAssertEqual(v("1.2.3").components, [1, 2, 3])
        XCTAssertEqual(v("v0.7").components, [0, 7])
        XCTAssertEqual(v(" 1.3 (202612051536)").components, [1, 3])
        XCTAssertEqual(v("2.0.0-beta.2").prerelease, "beta.2")
        XCTAssertEqual(v("1.0+45").components, [1, 0])
        XCTAssertEqual(v("10").components, [10])
    }

    func testRejectsJunk() {
        for s in ["", "  ", "dev", "1..2", "1.x", ".1", "1.", "-1", "1.2.3.4.5.6.7", "١.٢"] {
            XCTAssertNil(AppVersion(s), s)
        }
        XCTAssertNil(AppVersion(nil))
    }

    func testOrdering() {
        XCTAssertLessThan(v("0.6.9"), v("0.7.0"))
        XCTAssertLessThan(v("0.7"), v("0.7.1"))
        XCTAssertEqual(v("1.2"), v("1.2.0"))
        XCTAssertLessThan(v("1.9"), v("1.10"))       // numeric, not lexical
        XCTAssertLessThan(v("1.10"), v("2"))
        XCTAssertLessThan(v("2.0.0-beta"), v("2.0.0"))
        XCTAssertLessThan(v("2.0.0-beta.2"), v("2.0.0-beta.10"))
        XCTAssertLessThan(v("1.9.9"), v("2.0.0-beta"))
        XCTAssertFalse(v("1.0.0") < v("1.0"))
    }
}

final class AppManifestTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)   // 2027-01-15

    func manifest(_ json: String) -> AppManifest? { AppManifest.decode(Data(json.utf8)) }

    func decide(_ m: AppManifest?, _ p: AppPlatform = .mac, _ version: String? = "1.0.0", build: String? = nil,
                seen: Set<String> = []) -> UpdateDecision {
        UpdatePolicy.evaluate(manifest: m, platform: p, currentVersion: version, currentBuild: build, now: now, seenIds: seen)
    }

    static let full = """
    {
      "schema": 1,
      "platforms": {
        "mac": {"minimumVersion": "0.7.0", "latestVersion": "0.9.0", "downloadURL": "https://swatch.lajward.dev/download",
                "releaseNotes": "Faster.", "message": "This version stopped working with the relay."},
        "ios": {"minimumVersion": "1.2", "minimumBuild": 202612010000, "latestVersion": "1.4", "latestBuild": 202612050000,
                "storeURL": "itms-beta://beta.itunes.apple.com/v1/app/123", "downloadURL": "https://testflight.apple.com/join/abc"},
        "vision": {"minimumVersion": 1}
      },
      "announcements": [
        {"id": "a", "title": "Hello", "summary": "s", "body": "# Hi\\n\\ntext", "priority": 1},
        {"id": "b", "title": "Mac only", "platforms": ["mac"], "priority": 5},
        {"id": "c", "title": "Old Macs", "platforms": ["mac"], "maxVersion": "0.8.0"},
        {"id": "d", "title": "Later", "startsAt": "2030-01-01T00:00:00Z"},
        {"id": "e", "title": "Over", "endsAt": "2020-01-01T00:00:00Z"},
        {"id": "f", "title": "Live window", "startsAt": "2026-12-01T00:00:00.000Z", "endsAt": "2027-12-01"},
        {"title": "no id"},
        {"id": "g", "title": "bad date", "startsAt": "next tuesday"},
        {"id": "h", "title": "New iPhones", "platforms": ["ios"], "minVersion": "1.3"},
        42
      ],
      "futureField": {"x": 1}
    }
    """

    // MARK: Decoding

    func testDecodesFullManifestLeniently() throws {
        let m = try XCTUnwrap(manifest(Self.full))
        XCTAssertEqual(m.schema, 1)
        XCTAssertEqual(m.release(for: .mac)?.minimumVersion, "0.7.0")
        XCTAssertEqual(m.release(for: .ios)?.minimumBuild, 202612010000)
        XCTAssertEqual(m.platforms["vision"]?.minimumVersion, "1")   // a number is read as a version string
        XCTAssertNil(m.release(for: .watch))
        // "no id", "bad date" and 42 are dropped; the rest stay.
        XCTAssertEqual(m.announcements.map(\.id), ["a", "b", "c", "d", "e", "f", "h"])
    }

    func testBrokenManifestsDecodeToNil() {
        XCTAssertNil(manifest(""))
        XCTAssertNil(manifest("<html>502 Bad Gateway</html>"))
        XCTAssertNil(manifest("[1,2,3]"))
        XCTAssertNil(manifest("\"hello\""))
        XCTAssertNil(manifest(#"{"schema": 99, "platforms": {"mac": {"minimumVersion": "99"}}}"#))   // from the future
    }

    func testOddButValidManifests() throws {
        let empty = try XCTUnwrap(manifest("{}"))
        XCTAssertEqual(empty.platforms, [:]); XCTAssertEqual(empty.announcements, [])
        let wrongTypes = try XCTUnwrap(manifest(#"{"platforms": "nope", "announcements": {"a": 1}}"#))
        XCTAssertEqual(wrongTypes.platforms, [:]); XCTAssertEqual(wrongTypes.announcements, [])
        let badPlatform = try XCTUnwrap(manifest(#"{"platforms": {"mac": 5, "ios": {"latestVersion": "2"}}}"#))
        XCTAssertNil(badPlatform.release(for: .mac))
        XCTAssertEqual(badPlatform.release(for: .ios)?.latestVersion, "2")
    }

    func testRoundTrip() throws {
        let m = try XCTUnwrap(manifest(Self.full))
        let again = try XCTUnwrap(AppManifest.decode(try JSONEncoder().encode(m)))
        XCTAssertEqual(again, m)
    }

    // MARK: Fail open

    func testNoManifestNeverBlocks() {
        XCTAssertEqual(decide(nil), .none)
        XCTAssertEqual(decide(manifest("{}")), .none)
        XCTAssertEqual(decide(manifest("garbage")), .none)
    }

    func testUnknownOrUnreadableVersionsNeverBlock() {
        let m = manifest(Self.full)
        XCTAssertEqual(decide(m, .mac, nil).status, .none)
        XCTAssertEqual(decide(m, .mac, "dev").status, .none)
        let junkMin = AppManifest(platforms: ["mac": .init(minimumVersion: "latest", downloadURL: "https://x.dev/d")])
        XCTAssertEqual(decide(junkMin, .mac, "0.1").status, .none)
    }

    func testNoUsableLinkNeverBlocks() {
        for url in [nil, "", "not a url", "http://insecure.dev/d", "javascript:alert(1)", "file:///etc/passwd"] {
            let m = AppManifest(platforms: ["mac": .init(minimumVersion: "2.0", latestVersion: "2.0", downloadURL: url)])
            let s = decide(m, .mac, "1.0").status
            XCTAssertFalse(s.isBlocked, String(describing: url))
            XCTAssertNil(s.info?.url)
        }
    }

    func testMinimumAboveLatestIsATypoAndDoesNotBlock() {
        let m = AppManifest(platforms: ["mac": .init(minimumVersion: "3.0", latestVersion: "2.0",
                                                     downloadURL: "https://x.dev/d")])
        XCTAssertEqual(decide(m, .mac, "2.0").status, .none)
        if case .softUpdate = decide(m, .mac, "1.0").status {} else { XCTFail("still offers 2.0") }
    }

    // MARK: Blocking and soft updates

    func testBlocksBelowMinimum() throws {
        let m = manifest(Self.full)
        let s = decide(m, .mac, "0.6.9").status
        let info = try XCTUnwrap({ if case .blocked(let i) = s { i } else { nil } }())
        XCTAssertEqual(info.url?.absoluteString, "https://swatch.lajward.dev/download")
        XCTAssertEqual(info.minimumVersion, "0.7.0")
        XCTAssertEqual(info.message, "This version stopped working with the relay.")
        XCTAssertEqual(info.currentVersion, "0.6.9")
    }

    func testAtMinimumIsSoftUpdate() {
        let m = manifest(Self.full)
        guard case .softUpdate(let i) = decide(m, .mac, "0.7.0").status else { return XCTFail() }
        XCTAssertEqual(i.latestVersion, "0.9.0")
        XCTAssertEqual(i.releaseNotes, "Faster.")
    }

    func testUpToDateOrNewerIsNone() {
        let m = manifest(Self.full)
        XCTAssertEqual(decide(m, .mac, "0.9.0").status, .none)
        XCTAssertEqual(decide(m, .mac, "0.9").status, .none)
        XCTAssertEqual(decide(m, .mac, "1.0.0").status, .none)   // a dev build ahead of the manifest
    }

    func testSoftUpdateDismissedPerRelease() {
        let m = manifest(Self.full)
        let id = UpdatePolicy.seenUpdateId("0.9.0")
        XCTAssertEqual(decide(m, .mac, "0.8", seen: [id]).status, .none)
        XCTAssertEqual(decide(m, .mac, "0.8").status.info?.seenId, id)
        // A dismissed banner never hides a block.
        XCTAssertTrue(decide(m, .mac, "0.6", seen: [id]).status.isBlocked)
    }

    func testIPhonePrefersStoreLinkAndChecksBuilds() {
        let m = manifest(Self.full)
        guard case .blocked(let i) = decide(m, .ios, "1.1", build: "202612050000").status else { return XCTFail() }
        XCTAssertEqual(i.url?.scheme, "itms-beta")
        // Same marketing version, an older TestFlight build: blocked by the build floor.
        XCTAssertTrue(decide(m, .ios, "1.3", build: "202611300000").status.isBlocked)
        // Past the floor but behind the latest build of the latest version: soft.
        if case .softUpdate = decide(m, .ios, "1.4", build: "202612020000").status {} else { XCTFail() }
        XCTAssertEqual(decide(m, .ios, "1.4", build: "202612050000").status, .none)
        // An unreadable build is ignored.
        XCTAssertEqual(decide(m, .ios, "1.4", build: "local").status, .none)
    }

    func testPlatformWithoutReleaseIsNone() {
        XCTAssertEqual(decide(manifest(Self.full), .watch, "0.1").status, .none)
    }

    // MARK: Announcements

    func testAnnouncementVisibility() {
        let m = manifest(Self.full)
        // mac 0.7: b (prio 5), a (prio 1), then c and f at 0 (f started later, so first).
        XCTAssertEqual(decide(m, .mac, "0.7.0").announcements.map(\.id), ["b", "a", "f", "c"])
        // Above c's maxVersion.
        XCTAssertEqual(decide(m, .mac, "0.9.0").announcements.map(\.id), ["b", "a", "f"])
        // iPhone: no mac-only cards, h from 1.3 on.
        XCTAssertEqual(decide(m, .ios, "1.2").announcements.map(\.id), ["a", "f"])
        XCTAssertEqual(decide(m, .ios, "1.3").announcements.map(\.id), ["a", "f", "h"])
        // Unknown version: cards with version bounds are left out, the rest show.
        XCTAssertEqual(decide(m, .mac, nil).announcements.map(\.id), ["b", "a", "f"])
        // Seen ones are gone.
        XCTAssertEqual(decide(m, .mac, "0.9.0", seen: ["b", "f"]).announcements.map(\.id), ["a"])
    }

    func testAnnouncementWindowEdges() {
        let a = Announcement(id: "x", title: "t", startsAt: now, endsAt: now.addingTimeInterval(60))
        let m = AppManifest(announcements: [a])
        XCTAssertEqual(UpdatePolicy.evaluate(manifest: m, platform: .mac, currentVersion: "1", now: now).announcements.count, 1)
        XCTAssertEqual(UpdatePolicy.evaluate(manifest: m, platform: .mac, currentVersion: "1",
                                             now: now.addingTimeInterval(-1)).announcements.count, 0)
        XCTAssertEqual(UpdatePolicy.evaluate(manifest: m, platform: .mac, currentVersion: "1",
                                             now: now.addingTimeInterval(60)).announcements.count, 0)
    }

    func testAnnouncementWithUnreadableVersionBoundIsHidden() {
        let m = AppManifest(announcements: [Announcement(id: "x", title: "t", minVersion: "soon")])
        XCTAssertEqual(decide(m, .mac, "1.0").announcements, [])
    }

    // MARK: Content

    func testMarkdownSubset() {
        let md = """
        # Title
        Intro line one
        continues here with **bold** and [a link](https://x.dev).

        ## Section
        - first
        * second
        > quoted
        ---
        ![Screenshot](https://x.dev/a.png)
        ![broken
        """
        XCTAssertEqual(ContentBlock.parse(markdown: md), [
            .init(type: .heading, text: "Title"),
            .init(type: .text, text: "Intro line one continues here with **bold** and [a link](https://x.dev)."),
            .init(type: .subheading, text: "Section"),
            .init(type: .bullet, text: "first"),
            .init(type: .bullet, text: "second"),
            .init(type: .quote, text: "quoted"),
            .init(type: .divider),
            .init(type: .image, text: "Screenshot", url: "https://x.dev/a.png"),
            .init(type: .text, text: "![broken"),
        ])
    }

    func testContentPrefersBlocksThenBodyThenSummary() throws {
        let json = #"""
        {"announcements": [
          {"id": "1", "title": "t", "body": "ignored", "blocks": [{"type": "heading", "text": "H"}, {"type": "video"}, {"type": "link", "text": "Go", "url": "https://x.dev"}]},
          {"id": "2", "title": "t", "body": "para"},
          {"id": "3", "title": "t", "summary": "just this"},
          {"id": "4", "title": "t"}
        ]}
        """#
        let m = try XCTUnwrap(manifest(json))
        XCTAssertEqual(m.announcements[0].content, [.init(type: .heading, text: "H"), .init(type: .link, text: "Go", url: "https://x.dev")])
        XCTAssertEqual(m.announcements[1].content, [.init(type: .text, text: "para")])
        XCTAssertEqual(m.announcements[2].content, [.init(type: .text, text: "just this")])
        XCTAssertEqual(m.announcements[3].content, [])
    }

    func testOnlyHttpsContentURLsAreFollowed() {
        XCTAssertNotNil(ContentBlock(type: .link, url: "https://x.dev/a").safeURL)
        XCTAssertNil(ContentBlock(type: .link, url: "http://x.dev/a").safeURL)
        XCTAssertNil(ContentBlock(type: .link, url: "javascript:alert(1)").safeURL)
        XCTAssertNil(ContentBlock(type: .image, url: nil).safeURL)
    }

    /// The manifest the relay serves must decode and must not block the current builds.
    func testShippedManifestDecodes() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("relay/app/manifest.json")
        let m = try XCTUnwrap(AppManifest.decode(try Data(contentsOf: url)), "relay/app/manifest.json doesn't decode")
        XCTAssertEqual(m.schema, AppManifest.currentSchema)
        for p in [AppPlatform.mac, .ios] { XCTAssertNotNil(m.release(for: p), p.rawValue) }
    }
}

final class ManifestLoaderTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("manifest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    final class FakeServer: @unchecked Sendable {
        var responses: [(Int, String, [String: String])] = []
        var seen: [URLRequest] = []
        var fail = false
        func handle(_ r: URLRequest) throws -> (Data, URLResponse) {
            seen.append(r)
            if fail { throw URLError(.notConnectedToInternet) }
            let (code, body, headers) = responses.removeFirst()
            return (Data(body.utf8), HTTPURLResponse(url: r.url!, statusCode: code, httpVersion: nil, headerFields: headers)!)
        }
    }

    func loader(_ s: FakeServer) -> ManifestLoader {
        ManifestLoader(url: URL(string: "https://relay.test/app/v1/manifest.json")!,
                       cacheFile: dir.appendingPathComponent("manifest.json"),
                       transport: { try s.handle($0) })
    }

    let good = #"{"schema":1,"platforms":{"mac":{"latestVersion":"2.0"}}}"#

    func testCachesAndRevalidatesWithETag() async throws {
        let s = FakeServer()
        s.responses = [(200, good, ["ETag": "\"v1\""]), (304, "", [:])]
        let l = loader(s)
        XCTAssertNil(l.cached())
        let first = await l.refresh()
        XCTAssertEqual(first?.release(for: .mac)?.latestVersion, "2.0")
        XCTAssertNil(s.seen[0].value(forHTTPHeaderField: "If-None-Match"))
        let outcome = await l.fetch()
        XCTAssertEqual(outcome, .notModified)
        XCTAssertEqual(s.seen[1].value(forHTTPHeaderField: "If-None-Match"), "\"v1\"")
        XCTAssertEqual(l.cached()?.release(for: .mac)?.latestVersion, "2.0")
    }

    func testBadResponsesKeepTheLastGoodCopy() async throws {
        let s = FakeServer()
        s.responses = [(200, good, [:]), (200, "<html>oops</html>", [:]), (500, good, [:]),
                       (200, #"{"schema": 7}"#, [:])]
        let l = loader(s)
        _ = await l.refresh()
        for _ in 0..<3 {
            let m = await l.refresh()
            XCTAssertEqual(m?.release(for: .mac)?.latestVersion, "2.0")
        }
        s.fail = true
        let offline = await l.refresh()
        XCTAssertEqual(offline?.release(for: .mac)?.latestVersion, "2.0")
    }

    func testNothingCachedAndOfflineIsNil() async {
        let s = FakeServer(); s.fail = true
        let m = await loader(s).refresh()
        XCTAssertNil(m)
    }

    func testNotModifiedWithoutCacheIsAFailure() async {
        let s = FakeServer(); s.responses = [(304, "", [:])]
        let outcome = await loader(s).fetch()
        XCTAssertEqual(outcome, .failed)
    }

    func testOversizedBodyIsRejected() async {
        let s = FakeServer()
        s.responses = [(200, "{\"pad\":\"" + String(repeating: "x", count: ManifestLoader.maxBytes) + "\"}", [:])]
        let outcome = await loader(s).fetch()
        XCTAssertEqual(outcome, .failed)
    }

    @MainActor
    func testCenterPublishesAndRemembersSeen() async {
        let s = FakeServer()
        s.responses = [(200, #"""
        {"platforms": {"mac": {"minimumVersion": "1.0", "latestVersion": "1.5", "downloadURL": "https://x.dev/d"}},
         "announcements": [{"id": "n1", "title": "News"}]}
        """#, [:])]
        let seenFile = dir.appendingPathComponent("seen.json")
        let c = UpdateCenter(platform: .mac, currentVersion: "1.2", loader: loader(s), seen: .file(seenFile))
        XCTAssertEqual(c.decision, .none)
        await c.refresh()
        XCTAssertEqual(c.softUpdate?.latestVersion, "1.5")
        XCTAssertEqual(c.announcements.map(\.id), ["n1"])
        c.markSeen("n1")
        c.markSeen(c.softUpdate!.seenId)
        XCTAssertEqual(c.decision, .none)
        // A new launch reads the cache and the seen ids from disk.
        let again = UpdateCenter(platform: .mac, currentVersion: "1.2", loader: loader(s), seen: .file(seenFile))
        XCTAssertEqual(again.decision, .none)
        let older = UpdateCenter(platform: .mac, currentVersion: "0.9", loader: loader(s), seen: .file(seenFile))
        XCTAssertTrue(older.decision.status.isBlocked)
    }
}

final class AnnouncementInlineTests: XCTestCase {
    func testKeepsHttpsLinksAndDropsOthers() {
        let a = AnnouncementContentView.inline("**Hi** [ok](https://x.dev) [no](javascript:alert(1)) [nope](http://x.dev)")
        let links = a.runs.compactMap(\.link)
        XCTAssertEqual(links, [URL(string: "https://x.dev")!])
        XCTAssertEqual(String(a.characters), "Hi ok no nope")
    }

    func testPlainTextSurvives() {
        XCTAssertEqual(String(AnnouncementContentView.inline("a < b & [c").characters), "a < b & [c")
        XCTAssertEqual(String(AnnouncementContentView.inline(nil).characters), "")
    }
}
