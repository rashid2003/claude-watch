import Foundation
import WatchProtocol

/// Each Mac's last snapshot on disk (Application Support), so the app opens instantly with something to show. For a Mac
/// on protocol 5 the live state (`epoch`, `seq`, entities) is kept too, so even a cold launch resumes with only the
/// changes since (design doc 4.4 rule 5).
enum SnapshotCache {
    struct Entry: Codable {
        var receivedAt: Date
        var snapshot: Snapshot
        /// The live state the snapshot was derived from; nil for a Mac without `/v1/live` (and older builds' files).
        var live: LiveState?
    }

    private static var dir: URL? {
        try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    }

    /// Builds before several Macs kept one file for their one Mac.
    private static var legacyURL: URL? { dir?.appending(path: "last-snapshot.json") }

    private static func url(_ key: String) -> URL? {
        let safe = key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? key
        return dir?.appending(path: "last-snapshot-\(safe).json")
    }

    /// The Mac's cached snapshot. `legacy`: the first Mac also reads the file an older build wrote.
    static func load(key: String, legacy: Bool = false) -> Entry? {
        for u in [url(key), legacy ? legacyURL : nil].compactMap({ $0 }) {
            if let data = try? Data(contentsOf: u), let e = try? WireCoder.decoder.decode(Entry.self, from: data) { return e }
        }
        return nil
    }

    static func save(_ snapshot: Snapshot, live: LiveState? = nil, receivedAt: Date, key: String) {
        guard let url = url(key),
              let data = try? WireCoder.encoder.encode(Entry(receivedAt: receivedAt, snapshot: snapshot, live: live)) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Forgets one Mac's snapshot, and the older build's file (it was the first Mac's, which may be this one).
    static func clear(key: String) {
        for u in [url(key), legacyURL].compactMap({ $0 }) { try? FileManager.default.removeItem(at: u) }
    }

    static func clearAll() {
        guard let dir, let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for f in files where f.lastPathComponent.hasPrefix("last-snapshot") { try? FileManager.default.removeItem(at: f) }
    }
}
