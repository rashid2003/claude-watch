import Foundation
import WatchProtocol

/// The iPhone's own record of how it tried to reach each Mac: connect attempts per route (relay or direct), what
/// answered, what failed and why, socket closes, backoff, app foreground/background and pushes. The Mac tab shows it
/// ("connection log"), newest first, so "couldn't reach your Mac" can be explained after the fact.
///
/// A ring of `limit` entries kept in Application Support. A line repeated within the last few entries (a reconnect
/// loop) is folded into one with a count, so a long outage doesn't push out what came before it. Only the app logs:
/// the widgets and notification extensions have their own sandbox, where nobody would ever see the lines.
final class ConnectionLog: @unchecked Sendable {
    enum Kind: String, Codable, Sendable { case info, ok, fail }

    struct Entry: Codable, Identifiable, Equatable, Sendable {
        var id = UUID()
        /// The latest occurrence.
        var at: Date
        /// The first occurrence, when the line repeated.
        var first: Date?
        var count = 1
        var mac: String?
        var text: String
        var detail: String?
        var kind: Kind
    }

    static let shared = ConnectionLog()
    /// Posted on the main queue after a change.
    static let didChange = Notification.Name("ConnectionLog.didChange")
    static let limit = 300
    /// How far back a repeat is folded into an earlier line.
    private static let foldWindow = 6

    private let url: URL?
    private let lock = NSLock()
    private var items: [Entry] = []   // oldest first
    private var loaded = false
    private var saveScheduled = false
    private let io = DispatchQueue(label: "connection-log", qos: .utility)

    init(url: URL? = ConnectionLog.defaultURL) {
        self.url = url
    }

    private static var defaultURL: URL? {
        guard Bundle.main.bundleURL.pathExtension == "app",
              let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return dir.appendingPathComponent("connection-log.json")
    }

    var isEnabled: Bool { url != nil }

    func add(_ text: String, mac: String? = nil, detail: String? = nil, kind: Kind = .info, at: Date = Date()) {
        guard isEnabled else { return }
        lock.withLock {
            loadLocked()
            let recent = items.indices.suffix(Self.foldWindow).reversed()
            if let i = recent.first(where: { items[$0].text == text && items[$0].mac == mac && items[$0].kind == kind }) {
                var e = items.remove(at: i)
                e.first = e.first ?? e.at
                e.at = at
                e.count += 1
                e.detail = detail
                items.append(e)
            } else {
                items.append(Entry(at: at, mac: mac, text: text, detail: detail, kind: kind))
                if items.count > Self.limit { items.removeFirst(items.count - Self.limit) }
            }
            scheduleSaveLocked()
        }
        changed()
    }

    /// Newest first.
    var entries: [Entry] {
        lock.withLock { loadLocked(); return items.reversed() }
    }

    func clear() {
        lock.withLock {
            loaded = true
            items = []
            scheduleSaveLocked()
        }
        changed()
    }

    /// Writes now (the app is going to the background).
    func flush() {
        guard let url else { return }
        let snapshot = lock.withLock { () -> [Entry]? in
            guard loaded else { return nil }
            saveScheduled = false
            return items
        }
        guard let snapshot else { return }
        io.async { Self.write(snapshot, to: url) }
    }

    /// Plain text for Copy / Share, newest first.
    func export() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let short = DateFormatter()
        short.locale = Locale(identifier: "en_US_POSIX")
        short.dateFormat = "HH:mm:ss"
        var lines = ["Session Watch connection log · \(ClientInfo.thisApp.label) · \(f.string(from: Date()))"]
        for e in entries {
            var l = f.string(from: e.at) + "  " + (e.kind == .fail ? "✗ " : e.kind == .ok ? "✓ " : "· ")
            if let m = e.mac { l += "[\(m)] " }
            l += e.text
            if let d = e.detail, !d.isEmpty { l += " — " + d }
            if e.count > 1 { l += "  (×\(e.count) since \(short.string(from: e.first ?? e.at)))" }
            lines.append(l)
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Storage

    private func loadLocked() {
        guard !loaded else { return }
        loaded = true
        guard let url, let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode([Entry].self, from: data) else { return }
        items = Array(saved.suffix(Self.limit)) + items
    }

    private func scheduleSaveLocked() {
        guard url != nil, !saveScheduled else { return }
        saveScheduled = true
        io.asyncAfter(deadline: .now() + 2) { [weak self] in self?.flush() }
    }

    private static func write(_ items: [Entry], to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func changed() {
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didChange, object: nil) }
    }
}
