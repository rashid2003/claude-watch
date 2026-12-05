import Foundation
import Observation

/// Fetches the app manifest, keeps the last good copy on disk, and revalidates it with `If-None-Match`.
/// Never throws: any failure leaves the cached copy (or nothing) in place, so callers fail open.
public final class ManifestLoader: @unchecked Sendable {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public let url: URL
    public let cacheFile: URL
    private let transport: Transport
    private let lock = NSLock()
    /// The manifest is a few KB; anything far bigger is not ours.
    public static let maxBytes = 512 * 1024

    public enum Outcome: Equatable, Sendable {
        case fresh(AppManifest)
        case notModified
        case failed
    }

    public init(url: URL, cacheFile: URL, transport: Transport? = nil) {
        self.url = url
        self.cacheFile = cacheFile
        self.transport = transport ?? { req in
            let cfg = URLSessionConfiguration.ephemeral
            cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
            cfg.timeoutIntervalForRequest = 20
            cfg.waitsForConnectivity = false
            return try await URLSession(configuration: cfg).data(for: req)
        }
    }

    var etagFile: URL { cacheFile.appendingPathExtension("etag") }

    /// The last manifest that decoded, from disk.
    public func cached() -> AppManifest? {
        lock.lock(); defer { lock.unlock() }
        return (try? Data(contentsOf: cacheFile)).flatMap(AppManifest.decode)
    }

    /// One request. Stores the body only when it decodes, so a broken deploy can't replace a good cache.
    public func fetch() async -> Outcome {
        var req = URLRequest(url: url)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let etag: String? = { lock.lock(); defer { lock.unlock() }
            guard FileManager.default.fileExists(atPath: cacheFile.path) else { return nil }
            return (try? String(contentsOf: etagFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        }()
        if let etag, !etag.isEmpty { req.setValue(etag, forHTTPHeaderField: "If-None-Match") }

        guard let (data, resp) = try? await transport(req), let http = resp as? HTTPURLResponse else { return .failed }
        if http.statusCode == 304 { return cached() != nil ? .notModified : .failed }
        guard http.statusCode == 200, data.count <= Self.maxBytes, let m = AppManifest.decode(data) else { return .failed }
        store(data, etag: http.value(forHTTPHeaderField: "ETag"))
        return .fresh(m)
    }

    /// Fetches, then answers with the best manifest known: the fresh one, else the cached one, else nil.
    public func refresh() async -> AppManifest? {
        if case .fresh(let m) = await fetch() { return m }
        return cached()
    }

    private func store(_ data: Data, etag: String?) {
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.createDirectory(at: cacheFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: cacheFile, options: .atomic)
        if let etag, !etag.isEmpty { try? Data(etag.utf8).write(to: etagFile, options: .atomic) }
        else { try? FileManager.default.removeItem(at: etagFile) }
    }
}

/// Where the ids of dismissed announcements (and dismissed update banners) are kept.
public struct SeenIdsStore: Sendable {
    public let load: @Sendable () -> Set<String>
    public let save: @Sendable (Set<String>) -> Void

    public init(load: @escaping @Sendable () -> Set<String>, save: @escaping @Sendable (Set<String>) -> Void) {
        self.load = load; self.save = save
    }

    /// A JSON array in a file.
    public static func file(_ url: URL) -> SeenIdsStore {
        SeenIdsStore(load: {
            guard let d = try? Data(contentsOf: url), let ids = try? JSONDecoder().decode([String].self, from: d) else { return [] }
            return Set(ids)
        }, save: { ids in
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(ids.sorted()).write(to: url, options: .atomic)
        })
    }

    /// `UserDefaults.standard` under `key`.
    public static func defaults(_ key: String) -> SeenIdsStore {
        SeenIdsStore(load: { Set(UserDefaults.standard.stringArray(forKey: key) ?? []) },
                     save: { UserDefaults.standard.set($0.sorted(), forKey: key) })
    }

    public static var memory: SeenIdsStore {
        final class Box: @unchecked Sendable { var ids: Set<String> = [] }
        let box = Box()
        return SeenIdsStore(load: { box.ids }, save: { box.ids = $0 })
    }
}

/// The app side of the manifest: loads the cache at once, fetches at start and every `interval`, and publishes what
/// to show. Both apps observe it from SwiftUI.
@MainActor @Observable
public final class UpdateCenter {
    public private(set) var decision: UpdateDecision = .none
    public private(set) var manifest: AppManifest?
    public private(set) var lastChecked: Date?

    public let platform: AppPlatform
    public let currentVersion: String?
    public let currentBuild: String?
    @ObservationIgnored private let loader: ManifestLoader?
    @ObservationIgnored private let seenStore: SeenIdsStore
    @ObservationIgnored private var seen: Set<String>
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private let clock: @Sendable () -> Date

    public init(platform: AppPlatform, currentVersion: String?, currentBuild: String? = nil,
                loader: ManifestLoader?, seen: SeenIdsStore, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.platform = platform
        self.currentVersion = currentVersion
        self.currentBuild = currentBuild
        self.loader = loader
        self.seenStore = seen
        self.seen = seen.load()
        self.clock = clock
        manifest = loader?.cached()
        evaluate()
    }

    /// For previews and demos: a fixed manifest, nothing fetched.
    public convenience init(preview manifest: AppManifest?, platform: AppPlatform, currentVersion: String?) {
        self.init(platform: platform, currentVersion: currentVersion, loader: nil, seen: .memory)
        self.manifest = manifest
        evaluate()
    }

    public var blocked: UpdateInfo? { if case .blocked(let i) = decision.status { i } else { nil } }
    public var softUpdate: UpdateInfo? { if case .softUpdate(let i) = decision.status { i } else { nil } }
    public var announcements: [Announcement] { decision.announcements }

    /// Fetches now and then every `interval` until `stop()`.
    public func start(every interval: TimeInterval = 6 * 3600) {
        guard loop == nil, loader != nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(nanoseconds: UInt64(max(60, interval) * 1_000_000_000))
            }
        }
    }

    public func stop() { loop?.cancel(); loop = nil }

    public func refresh() async {
        guard let loader, !refreshing else { return }   // launch and "came to the foreground" can overlap
        refreshing = true
        defer { refreshing = false }
        let m = await loader.refresh()
        if let m { manifest = m }
        lastChecked = clock()
        evaluate()
    }

    /// Refreshes when the last check is older than `maxAge` (the iPhone coming to the foreground).
    public func refreshIfStale(maxAge: TimeInterval = 3600) {
        if let t = lastChecked, clock().timeIntervalSince(t) < maxAge { evaluate(); return }
        Task { await refresh() }
    }

    /// Hides an announcement (or, with `UpdateInfo.seenId`, the update banner) from now on.
    public func markSeen(_ id: String) {
        guard !seen.contains(id) else { return }
        seen.insert(id)
        seenStore.save(seen)
        evaluate()
    }

    public func evaluate() {
        let d = UpdatePolicy.evaluate(manifest: manifest, platform: platform, currentVersion: currentVersion,
                                      currentBuild: currentBuild, now: clock(), seenIds: seen)
        if d != decision { decision = d }
    }
}
