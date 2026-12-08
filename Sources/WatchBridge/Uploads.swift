import Foundation
import WatchProtocol

/// Files the phone uploaded for a new chat (`POST /v1/uploads`): `<root>/<id>/<name>`, one file per id, 0600 in a
/// 0700 folder. Ids are random hex, so a path from the phone never names a folder. Uploads older than `maxAge` are
/// removed, and the oldest go first when all of them together would pass `maxTotalBytes`. Thread-safe.
public final class UploadStore: @unchecked Sendable {
    public let root: URL
    /// Per file.
    public let maxBytes: Int
    public let maxAge: TimeInterval
    /// All uploads together.
    public let maxTotalBytes: Int
    private let lock = NSLock()
    private let fm = FileManager.default

    public enum UploadError: Error, Equatable {
        case empty
        case tooLarge(max: Int)
        case writeFailed(String)
        /// No such upload (never was, expired, or removed to make room).
        case gone(id: String)
    }

    public struct Stored: Equatable, Sendable {
        public var id: String
        public var name: String
        public var size: Int
        public var url: URL
    }

    public init(root: URL, maxBytes: Int = NewChatAttachments.maxBytes, maxAge: TimeInterval = 7 * 86400,
                maxTotalBytes: Int = 1 << 30) {
        self.root = root.standardizedFileURL; self.maxBytes = maxBytes; self.maxAge = maxAge; self.maxTotalBytes = maxTotalBytes
    }

    /// Keeps `data` under a fresh id. `filename` is the phone's name for it (sanitized here); `contentType` only
    /// supplies an extension when the name has none.
    public func save(_ data: Data, filename: String?, contentType: String? = nil, now: Date = Date()) throws -> Stored {
        guard !data.isEmpty else { throw UploadError.empty }
        guard data.count <= maxBytes else { throw UploadError.tooLarge(max: maxBytes) }
        let name = Self.sanitize(filename, contentType: contentType)
        return try lock.withLock {
            prune(now: now, room: data.count)
            let id = Self.newId()
            let dir = root.appendingPathComponent(id, isDirectory: true)
            let url = dir.appendingPathComponent(name)
            do {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try data.write(to: url, options: .atomic)
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            } catch {
                try? fm.removeItem(at: dir)
                throw UploadError.writeFailed(error.localizedDescription)
            }
            return Stored(id: id, name: name, size: data.count, url: url)
        }
    }

    /// The file kept under `id`; nil for an unknown, expired or malformed id.
    public func file(_ id: String, now: Date = Date()) -> URL? {
        guard Self.isId(id) else { return nil }
        return lock.withLock {
            let dir = root.appendingPathComponent(id, isDirectory: true)
            guard let age = modified(dir), now.timeIntervalSince(age) <= maxAge else { return nil }
            let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
            guard let name = names.sorted().first(where: { !$0.hasPrefix(".") }) else { return nil }
            let url = dir.appendingPathComponent(name).standardizedFileURL
            var isDir: ObjCBool = false
            guard url.path.hasPrefix(root.path + "/"), fm.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue
            else { return nil }
            return url
        }
    }

    /// Every id's file, in order, or the first id that's gone. Used files count as new again, so a
    /// chat started late in an upload's week still finds it for a while.
    public func files(_ ids: [String], now: Date = Date()) -> Result<[URL], UploadError> {
        var out: [URL] = []
        for id in ids {
            guard let url = file(id, now: now) else { return .failure(.gone(id: id)) }
            out.append(url)
        }
        lock.withLock {
            for u in out { try? fm.setAttributes([.modificationDate: now], ofItemAtPath: u.deletingLastPathComponent().path) }
        }
        return .success(out)
    }

    /// Removes uploads older than `maxAge`. Returns how many went.
    @discardableResult
    public func cleanup(now: Date = Date()) -> Int {
        lock.withLock { prune(now: now, room: 0) }
    }

    /// Expired uploads go; then the oldest, until `room` more bytes fit under `maxTotalBytes`. Called with the lock held.
    @discardableResult
    private func prune(now: Date, room: Int) -> Int {
        let dirs = ((try? fm.contentsOfDirectory(atPath: root.path)) ?? []).filter(Self.isId).map { id -> (url: URL, at: Date, size: Int) in
            let url = root.appendingPathComponent(id, isDirectory: true)
            return (url, modified(url) ?? .distantPast, size(url))
        }.sorted { $0.at < $1.at }
        var total = dirs.reduce(0) { $0 + $1.size }, removed = 0
        for d in dirs where now.timeIntervalSince(d.at) > maxAge || total + room > maxTotalBytes {
            guard (try? fm.removeItem(at: d.url)) != nil else { continue }
            total -= d.size
            removed += 1
        }
        return removed
    }

    private func modified(_ url: URL) -> Date? {
        (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    private func size(_ dir: URL) -> Int {
        ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).reduce(0) { sum, name in
            sum + (((try? fm.attributesOfItem(atPath: dir.appendingPathComponent(name).path))?[.size] as? Int) ?? 0)
        }
    }

    // MARK: Names and ids (pure, tested)

    static let idLength = 24

    static func newId() -> String {
        var g = SystemRandomNumberGenerator()
        return (0..<(idLength / 2)).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &g)) }.joined()
    }

    static func isId(_ s: String) -> Bool {
        s.count == idLength && s.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    /// A safe file name: the last path component, no control characters, slashes or colons, no leading dots (no
    /// hidden files, no ".."), at most 100 characters (200 UTF-8 bytes) with the extension kept. Empty → "file"; no extension → one
    /// from `contentType` when it's a known type.
    public static func sanitize(_ raw: String?, contentType: String? = nil) -> String {
        var s = (raw ?? "").split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        s = String(s.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) || $0 == ":" ? "_" : Character($0) })
        while let c = s.first, c == "." || c.isWhitespace { s.removeFirst() }
        while let c = s.last, c.isWhitespace { s.removeLast() }
        var ext = (s as NSString).pathExtension
        var stem = ext.isEmpty ? s : String(s.dropLast(ext.count + 1))
        if ext.count > 10 { stem = s; ext = "" }
        if ext.isEmpty, let known = contentType.flatMap(extensionFor) { ext = known }
        if stem.isEmpty { stem = "file" }
        let room = 100 - (ext.isEmpty ? 0 : ext.count + 1)
        if stem.count > room { stem = String(stem.prefix(room)) }
        while stem.utf8.count + ext.utf8.count > 200 { stem.removeLast() }
        while let c = stem.last, c.isWhitespace { stem.removeLast() }
        if stem.isEmpty { stem = "file" }
        return ext.isEmpty ? stem : stem + "." + ext
    }

    static func extensionFor(_ contentType: String) -> String? {
        let t = contentType.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        return ["image/jpeg": "jpg", "image/png": "png", "image/gif": "gif", "image/webp": "webp", "image/heic": "heic",
                "application/pdf": "pdf", "text/plain": "txt", "text/markdown": "md", "text/csv": "csv",
                "application/json": "json", "application/zip": "zip"][t]
    }
}
