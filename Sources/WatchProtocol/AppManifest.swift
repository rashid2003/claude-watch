import Foundation

// MARK: - Over-the-air manifest

/// What the apps fetch from `GET /app/v1/manifest.json` (relay worker, `relay/app/manifest.json`): the minimum and
/// latest version per platform, where to get the update, and announcement cards.
///
/// Content only, never code (App Store guideline 2.5.2): announcements are text, headings, bullets, links and
/// images, rendered by the app's own SwiftUI views.
///
/// Every field is optional and decoding is lenient, so an older app reads a newer manifest: unknown keys are
/// ignored, an announcement that doesn't decode is dropped on its own, and an unknown platform key is skipped.
/// Anything that can't be read **fails open**: the app is never blocked because the manifest is missing or broken.
public struct AppManifest: Codable, Sendable, Equatable {
    /// Bumped only for a change old apps would misread. Apps ignore a manifest with a schema newer than theirs.
    public var schema: Int?
    /// Keyed by `AppPlatform.rawValue` ("mac", "ios", "watch").
    public var platforms: [String: PlatformRelease]
    public var announcements: [Announcement]

    public static let currentSchema = 1
    /// Served by the relay worker; `swatch.lajward.dev` itself is the website.
    public static let defaultURL = "https://relay.swatch.lajward.dev/app/v1/manifest.json"

    public init(schema: Int? = AppManifest.currentSchema, platforms: [String: PlatformRelease] = [:],
                announcements: [Announcement] = []) {
        self.schema = schema; self.platforms = platforms; self.announcements = announcements
    }

    public func release(for p: AppPlatform) -> PlatformRelease? { platforms[p.rawValue] }

    enum CodingKeys: String, CodingKey { case schema, platforms, announcements }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = try? c.decodeIfPresent(Int.self, forKey: .schema)
        platforms = (try? c.decodeIfPresent(Lossy<[String: Lossy<PlatformRelease>]>.self, forKey: .platforms))?
            .flatMap { $0.value?.compactMapValues(\.value) } ?? [:]
        announcements = (try? c.decodeIfPresent([Lossy<Announcement>].self, forKey: .announcements))?
            .compactMap(\.value) ?? []
    }

    /// Decodes a manifest, or nil for anything unusable (not JSON, not an object, a schema from the future).
    public static func decode(_ data: Data) -> AppManifest? {
        guard let m = try? JSONDecoder().decode(AppManifest.self, from: data) else { return nil }
        if let s = m.schema, s > currentSchema { return nil }
        return m
    }
}

public enum AppPlatform: String, Codable, Sendable, CaseIterable {
    case mac, ios, watch
}

/// One platform's release line.
public struct PlatformRelease: Codable, Sendable, Equatable {
    /// Below this the app shows the blocking "Update required" screen.
    public var minimumVersion: String?
    /// Optional build floor (`CFBundleVersion`, an integer), for TestFlight builds that share a marketing version.
    public var minimumBuild: Int?
    /// Above the running version: a dismissible "update available" banner.
    public var latestVersion: String?
    public var latestBuild: Int?
    /// Direct download (the Mac DMG page).
    public var downloadURL: String?
    /// App Store / TestFlight link (`https://apps.apple.com/…`, `itms-beta://…`).
    public var storeURL: String?
    /// Short plain text shown under the version on the update screen / banner.
    public var releaseNotes: String?
    /// Overrides the blocking screen's explanation.
    public var message: String?

    public init(minimumVersion: String? = nil, minimumBuild: Int? = nil, latestVersion: String? = nil,
                latestBuild: Int? = nil, downloadURL: String? = nil, storeURL: String? = nil,
                releaseNotes: String? = nil, message: String? = nil) {
        self.minimumVersion = minimumVersion; self.minimumBuild = minimumBuild
        self.latestVersion = latestVersion; self.latestBuild = latestBuild
        self.downloadURL = downloadURL; self.storeURL = storeURL
        self.releaseNotes = releaseNotes; self.message = message
    }

    enum CodingKeys: String, CodingKey {
        case minimumVersion, minimumBuild, latestVersion, latestBuild, downloadURL, storeURL, releaseNotes, message
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        minimumVersion = c.lenientString(.minimumVersion)
        minimumBuild = c.lenientInt(.minimumBuild)
        latestVersion = c.lenientString(.latestVersion)
        latestBuild = c.lenientInt(.latestBuild)
        downloadURL = c.lenientString(.downloadURL)
        storeURL = c.lenientString(.storeURL)
        releaseNotes = c.lenientString(.releaseNotes)
        message = c.lenientString(.message)
    }
}

/// A card in the app; tapping it opens `blocks` (or `body`, simple markdown) rendered in-app.
public struct Announcement: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var summary: String?
    /// Simple markdown: `#`/`##` headings, `- ` bullets, blank-line paragraphs, `---`, inline `**bold**`/links.
    public var body: String?
    /// Structured content; wins over `body` when both are given.
    public var blocks: [ContentBlock]?
    /// `AppPlatform` raw values; nil or empty: every platform.
    public var platforms: [String]?
    /// Inclusive bounds on the running app's version.
    public var minVersion: String?
    public var maxVersion: String?
    public var startsAt: Date?
    public var endsAt: Date?
    /// Higher first.
    public var priority: Int?

    public init(id: String, title: String, summary: String? = nil, body: String? = nil, blocks: [ContentBlock]? = nil,
                platforms: [String]? = nil, minVersion: String? = nil, maxVersion: String? = nil,
                startsAt: Date? = nil, endsAt: Date? = nil, priority: Int? = nil) {
        self.id = id; self.title = title; self.summary = summary; self.body = body; self.blocks = blocks
        self.platforms = platforms; self.minVersion = minVersion; self.maxVersion = maxVersion
        self.startsAt = startsAt; self.endsAt = endsAt; self.priority = priority
    }

    enum CodingKeys: String, CodingKey {
        case id, title, summary, body, blocks, platforms, minVersion, maxVersion, startsAt, endsAt, priority
    }

    struct Invalid: Error {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let id = c.lenientString(.id), !id.isEmpty,
              let title = c.lenientString(.title), !title.isEmpty else { throw Invalid() }
        self.id = id; self.title = title
        summary = c.lenientString(.summary)
        body = c.lenientString(.body)
        blocks = (try? c.decodeIfPresent([Lossy<ContentBlock>].self, forKey: .blocks))?.compactMap(\.value)
        platforms = try? c.decodeIfPresent([String].self, forKey: .platforms)
        minVersion = c.lenientString(.minVersion)
        maxVersion = c.lenientString(.maxVersion)
        // A date that is there but unreadable drops the card: showing it outside its window would be worse.
        startsAt = try Self.date(c, .startsAt)
        endsAt = try Self.date(c, .endsAt)
        priority = c.lenientInt(.priority)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id); try c.encode(title, forKey: .title)
        try c.encodeIfPresent(summary, forKey: .summary); try c.encodeIfPresent(body, forKey: .body)
        try c.encodeIfPresent(blocks, forKey: .blocks); try c.encodeIfPresent(platforms, forKey: .platforms)
        try c.encodeIfPresent(minVersion, forKey: .minVersion); try c.encodeIfPresent(maxVersion, forKey: .maxVersion)
        try c.encodeIfPresent(startsAt.map(ISO8601.string), forKey: .startsAt)
        try c.encodeIfPresent(endsAt.map(ISO8601.string), forKey: .endsAt)
        try c.encodeIfPresent(priority, forKey: .priority)
    }

    private static func date(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) throws -> Date? {
        guard c.contains(key), (try? c.decodeNil(forKey: key)) == false else { return nil }
        if let s = try? c.decode(String.self, forKey: key), let d = ISO8601.date(s) { return d }
        if let n = try? c.decode(Double.self, forKey: key) { return Date(timeIntervalSince1970: n) }
        throw Invalid()
    }

    /// What the page shows: `blocks`, else `body` parsed, else the summary as one paragraph.
    public var content: [ContentBlock] {
        if let blocks, !blocks.isEmpty { return blocks }
        if let body, !body.isEmpty { return ContentBlock.parse(markdown: body) }
        if let summary, !summary.isEmpty { return [.init(type: .text, text: summary)] }
        return []
    }

    /// True when the page has more than the summary (blocks or a body).
    public var hasOwnContent: Bool { !(blocks ?? []).isEmpty || !(body ?? "").isEmpty }

    public func isFor(_ p: AppPlatform) -> Bool {
        guard let platforms, !platforms.isEmpty else { return true }
        return platforms.contains { $0.lowercased() == p.rawValue }
    }
}

/// One piece of an announcement page. Text may carry inline markdown (bold, italics, links).
public struct ContentBlock: Codable, Sendable, Equatable, Hashable {
    public enum Kind: String, Codable, Sendable {
        case heading, subheading, text, bullet, quote, divider, image, link
    }
    public var type: Kind
    public var text: String?
    /// `image`: picture URL; `link`: destination (https only, opened in the browser).
    public var url: String?

    public init(type: Kind, text: String? = nil, url: String? = nil) {
        self.type = type; self.text = text; self.url = url
    }

    /// Only https links and images are followed; anything else is shown as plain text or left out.
    public var safeURL: URL? {
        guard let url, let u = URL(string: url), u.scheme?.lowercased() == "https", u.host != nil else { return nil }
        return u
    }

    /// A deliberately small markdown subset, line by line.
    public static func parse(markdown: String) -> [ContentBlock] {
        var out: [ContentBlock] = []
        var para: [String] = []
        func flush() {
            if !para.isEmpty { out.append(.init(type: .text, text: para.joined(separator: " "))); para = [] }
        }
        for raw in markdown.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flush(); continue }
            if line == "---" || line == "***" { flush(); out.append(.init(type: .divider)); continue }
            if line.hasPrefix("### ") || line.hasPrefix("## ") {
                flush(); out.append(.init(type: .subheading, text: line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)))
                continue
            }
            if line.hasPrefix("# ") { flush(); out.append(.init(type: .heading, text: String(line.dropFirst(2)))); continue }
            if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") {
                flush(); out.append(.init(type: .bullet, text: String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)))
                continue
            }
            if line.hasPrefix("> ") { flush(); out.append(.init(type: .quote, text: String(line.dropFirst(2)))); continue }
            if line.hasPrefix("!["), let img = image(line) { flush(); out.append(img); continue }
            para.append(line)
        }
        flush()
        return out
    }

    /// `![alt](https://…)` on a line of its own.
    private static func image(_ line: String) -> ContentBlock? {
        guard let close = line.range(of: "]("), line.hasSuffix(")") else { return nil }
        let alt = String(line[line.index(line.startIndex, offsetBy: 2)..<close.lowerBound])
        let url = String(line[close.upperBound..<line.index(before: line.endIndex)])
        return .init(type: .image, text: alt.isEmpty ? nil : alt, url: url)
    }
}

// MARK: - Versions

/// "1.2.3", "v0.7", "1.3 (202612051536)", "2.0.0-beta.2". Numeric components compare one by one (missing ones are
/// 0, so "1.2" == "1.2.0"); at equal numbers a pre-release ("-beta") sorts before the release.
public struct AppVersion: Comparable, Sendable, CustomStringConvertible {
    public let components: [Int]
    public let prerelease: String?

    public init?(_ string: String?) {
        guard var s = string?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        if s.first == "v" || s.first == "V" { s.removeFirst() }
        if let sp = s.firstIndex(where: { $0 == " " || $0 == "(" || $0 == "+" }) { s = String(s[..<sp]) }
        var pre: String?
        if let dash = s.firstIndex(of: "-") {
            pre = String(s[s.index(after: dash)...]); s = String(s[..<dash])
            if pre?.isEmpty == true { pre = nil }
        }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.count <= 6 else { return nil }
        var nums: [Int] = []
        for p in parts {
            guard !p.isEmpty, p.allSatisfy(\.isASCII), let n = Int(p), n >= 0 else { return nil }
            nums.append(n)
        }
        components = nums; prerelease = pre
    }

    public var description: String { components.map(String.init).joined(separator: ".") + (prerelease.map { "-\($0)" } ?? "") }

    public static func == (a: AppVersion, b: AppVersion) -> Bool { compare(a, b) == .orderedSame }
    public static func < (a: AppVersion, b: AppVersion) -> Bool { compare(a, b) == .orderedAscending }

    static func compare(_ a: AppVersion, _ b: AppVersion) -> ComparisonResult {
        for i in 0..<max(a.components.count, b.components.count) {
            let x = i < a.components.count ? a.components[i] : 0
            let y = i < b.components.count ? b.components[i] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        switch (a.prerelease, b.prerelease) {
        case (nil, nil): return .orderedSame
        case (_?, nil): return .orderedAscending
        case (nil, _?): return .orderedDescending
        case let (x?, y?): return x == y ? .orderedSame : (x.compare(y, options: .numeric) == .orderedAscending ? .orderedAscending : .orderedDescending)
        }
    }
}

// MARK: - Policy

/// Where to send the user, and what to say.
public struct UpdateInfo: Sendable, Equatable {
    public var platform: AppPlatform
    public var currentVersion: String?
    public var minimumVersion: String?
    public var latestVersion: String?
    /// https / App Store / TestFlight link; never nil for `.blocked`.
    public var url: URL?
    public var releaseNotes: String?
    public var message: String?
    /// Put in the seen ids to hide the soft banner for this release (`UpdatePolicy.seenUpdateId`).
    public var seenId: String
}

public enum UpdateStatus: Sendable, Equatable {
    /// Below the minimum: only the update screen (and Quit) is usable.
    case blocked(UpdateInfo)
    /// A newer version exists.
    case softUpdate(UpdateInfo)
    case none

    public var info: UpdateInfo? {
        switch self {
        case .blocked(let i), .softUpdate(let i): i
        case .none: nil
        }
    }
    public var isBlocked: Bool { if case .blocked = self { true } else { false } }
}

public struct UpdateDecision: Sendable, Equatable {
    public var status: UpdateStatus
    /// For this platform and version, live now, not yet seen; highest priority first.
    public var announcements: [Announcement]

    public static let none = UpdateDecision(status: .none, announcements: [])
}

public enum UpdatePolicy {
    /// The id under which "dismiss the update banner for version X" is remembered with the seen announcements.
    public static func seenUpdateId(_ version: String) -> String { "update:\(version)" }

    /// Pure: what to show. Fails open — no manifest, no release for this platform, an unreadable version on either
    /// side, or no usable link means no block.
    public static func evaluate(manifest: AppManifest?, platform: AppPlatform, currentVersion: String?,
                                currentBuild: String? = nil, now: Date = Date(),
                                seenIds: Set<String> = []) -> UpdateDecision {
        guard let manifest else { return .none }
        let current = AppVersion(currentVersion)
        let build = currentBuild.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        return UpdateDecision(status: status(manifest.release(for: platform), platform: platform, raw: currentVersion,
                                             current: current, build: build, seenIds: seenIds),
                              announcements: visible(manifest.announcements, platform: platform, current: current,
                                                     now: now, seenIds: seenIds))
    }

    static func status(_ r: PlatformRelease?, platform: AppPlatform, raw: String?, current: AppVersion?,
                       build: Int?, seenIds: Set<String>) -> UpdateStatus {
        guard let r else { return .none }
        let seenKey = seenUpdateId(r.latestBuild.map { "\(r.latestVersion ?? "")+\($0)" } ?? (r.latestVersion ?? ""))
        let info = UpdateInfo(platform: platform, currentVersion: raw, minimumVersion: r.minimumVersion,
                              latestVersion: r.latestVersion, url: link(r, platform),
                              releaseNotes: r.releaseNotes, message: r.message, seenId: seenKey)
        let latest = AppVersion(r.latestVersion)
        let minimum = AppVersion(r.minimumVersion)

        var below = false
        if let current, let minimum, current < minimum { below = true }
        if let build, let floor = r.minimumBuild, build < floor { below = true }
        // A minimum above the published latest is a typo: the required version doesn't exist yet.
        if let latest, let minimum, latest < minimum { below = false }
        if below, info.url != nil { return .blocked(info) }

        var newer = false
        if let current, let latest, current < latest { newer = true }
        if let current, let latest, current == latest, let build, let lb = r.latestBuild, build < lb { newer = true }
        if newer || below {   // `below` without a link: at least say an update exists
            if below || !seenIds.contains(seenKey) { return .softUpdate(info) }
        }
        return .none
    }

    /// The App Store / TestFlight link on iPhone and Watch, the download page on the Mac; https or Apple's schemes.
    static func link(_ r: PlatformRelease, _ p: AppPlatform) -> URL? {
        let order = p == .mac ? [r.downloadURL, r.storeURL] : [r.storeURL, r.downloadURL]
        for case let s? in order {
            guard let u = URL(string: s.trimmingCharacters(in: .whitespaces)), let scheme = u.scheme?.lowercased() else { continue }
            if scheme == "https", u.host != nil { return u }
            if ["itms-apps", "itms-beta", "macappstore"].contains(scheme) { return u }
        }
        return nil
    }

    static func visible(_ list: [Announcement], platform: AppPlatform, current: AppVersion?, now: Date,
                        seenIds: Set<String>) -> [Announcement] {
        list.filter { a in
            guard a.isFor(platform), !seenIds.contains(a.id) else { return false }
            if let s = a.startsAt, now < s { return false }
            if let e = a.endsAt, now >= e { return false }
            if a.minVersion != nil || a.maxVersion != nil {
                // A version bound we can't check: leave the card out rather than show it to the wrong builds.
                guard let current else { return false }
                if let raw = a.minVersion { guard let v = AppVersion(raw), !(current < v) else { return false } }
                if let raw = a.maxVersion { guard let v = AppVersion(raw), !(v < current) else { return false } }
            }
            return true
        }
        .sorted { a, b in
            let pa = a.priority ?? 0, pb = b.priority ?? 0
            if pa != pb { return pa > pb }
            let sa = a.startsAt ?? .distantPast, sb = b.startsAt ?? .distantPast
            if sa != sb { return sa > sb }
            return a.id < b.id
        }
    }
}

// MARK: - Lenient decoding helpers

/// Decodes to nil instead of throwing, so one bad element doesn't sink its array or dictionary.
struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

extension Lossy: Sendable where T: Sendable {}

extension KeyedDecodingContainer {
    /// A string, or a number written as one ("minimumVersion": 1.2 → "1.2").
    func lenientString(_ key: Key) -> String? {
        if let s = try? decodeIfPresent(String.self, forKey: key) { return s }
        if let i = try? decodeIfPresent(Int.self, forKey: key) { return String(i) }
        if let d = try? decodeIfPresent(Double.self, forKey: key) { return String(d) }
        return nil
    }

    func lenientInt(_ key: Key) -> Int? {
        if let i = try? decodeIfPresent(Int.self, forKey: key) { return i }
        if let s = try? decodeIfPresent(String.self, forKey: key) { return Int(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }
}

enum ISO8601 {
    static func date(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withFullDate]
        return f.date(from: s)
    }

    static func string(_ d: Date) -> String { ISO8601DateFormatter().string(from: d) }
}
