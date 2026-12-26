import Foundation
import WatchProtocol

/// Which files of the Mac a paired phone may read from a chat, and finding the one a chat's text names.
/// Allowed: anything inside the folders the chat worked in, and any file or folder (with what is in it) whose full path
/// appears in the chat. The home folder, the folders above it and ~/Library never count as such a folder.
/// Never: secrets (`isSecret`, `holdsPrivateKey`), wherever they are.
public struct FileAccess {
    public struct Refusal: Error, Equatable, Sendable {
        public var status: Int
        public var message: String
    }
    public enum Found: Equatable, Sendable {
        case file(path: String, data: Data)
        case folder(FolderListing)
    }

    static let maxEntries = 1000

    /// Folders the chat worked in, the current one first.
    var folders: [String]
    /// The chat's transcript, or a terminal session's recorded output.
    var record: Data
    /// Files opened with `open` in the terminal session.
    var opened: Set<String>
    var home: String
    /// Session Watch's own data: keys, tokens, pairings.
    var support: String
    var maxBytes: Int

    public init(folders: [String], record: URL?, opened: [String] = [], home: String = Paths.home.path,
                support: String = Paths.support.path, maxBytes: Int = FileView.maxBytes) {
        let data = record.flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) } ?? Data()
        var all = Self.workingFolders(in: data)
        for f in folders where !f.isEmpty && !all.contains(f) { all.append(f) }
        self.folders = all; self.record = data; self.opened = Set(opened)
        self.home = home; self.support = support; self.maxBytes = maxBytes
    }

    // MARK: Looking up

    /// `asked` as the chat wrote it; `base`: the folder of the file it was tapped in, if any.
    public func find(_ asked: String, base: String? = nil) -> Result<Found, Refusal> {
        guard !asked.isEmpty, !asked.contains("\0"), asked.utf8.count < 4096 else {
            return .failure(Refusal(status: 400, message: "That isn't a file path"))
        }
        var refusal: Refusal?
        for path in candidates(asked, base: base) {
            guard let real = Self.realPath(path) else { continue }
            switch check(path: path, real: real, asked: asked) {
            case .success(let f): return .success(f)
            case .failure(let r): refusal = refusal ?? r
            }
        }
        return .failure(refusal ?? Refusal(status: 404, message: "“\(asked)” isn't on the Mac. It may have been moved or deleted, or the chat meant another folder."))
    }

    private func candidates(_ asked: String, base: String?) -> [String] {
        if asked.hasPrefix("/") { return [Self.standard(asked)] }
        if asked == "~" || asked.hasPrefix("~/") { return [Self.standard(home + asked.dropFirst(1))] }
        var out = ([base].compactMap { $0 }.filter { $0.hasPrefix("/") } + folders).map { Self.standard($0 + "/" + asked) }
        if !asked.split(separator: "/").contains("..") {
            out += pathsEnding(with: asked.hasPrefix("./") ? String(asked.dropFirst(2)) : asked)
        }
        return out
    }

    private func check(path: String, real: String, asked: String) -> Result<Found, Refusal> {
        func no(_ status: Int, _ m: String) -> Result<Found, Refusal> { .failure(Refusal(status: status, message: m)) }
        let name = (path as NSString).lastPathComponent
        let secret = "“\(name)” looks like it holds passwords or keys, so the Mac doesn't send it to a phone. Open it on the Mac."
        guard !isSecret(path), !isSecret(real) else { return no(403, secret) }
        var st = stat()
        guard stat(real, &st) == 0 else { return no(404, "“\(name)” can't be read on the Mac") }
        let isFolder = st.st_mode & S_IFMT == S_IFDIR
        guard isFolder || st.st_mode & S_IFMT == S_IFREG else { return no(400, "“\(name)” isn't a regular file") }
        guard inFolders(real) || opened.contains(path) || opened.contains(real) || (!isFolder && isMentioned(path, real))
                || inNamedFolder(path, real) else {
            return no(403, "“\(name)” is outside this chat's folder, and the chat doesn't give its full path or that of a folder it is in. Ask in the chat for the full path, or open it on the Mac.")
        }
        if isFolder { return .success(.folder(list(path))) }
        guard Int(st.st_size) <= maxBytes else {
            return no(413, "“\(name)” is \(st.st_size >> 20) MB. Files up to \(maxBytes >> 20) MB can be opened on the phone.")
        }
        guard let h = FileHandle(forReadingAtPath: real) else { return no(403, "macOS doesn't let Session Watch read “\(name)”") }
        defer { try? h.close() }
        // One byte more than allowed: a file that grew since `stat`.
        guard let data = try? h.read(upToCount: maxBytes + 1) ?? Data() else { return no(500, "Couldn't read “\(name)” on the Mac") }
        guard data.count <= maxBytes else { return no(413, "“\(name)” is too big to open on the phone") }
        guard !Self.holdsPrivateKey(data) else { return no(403, secret) }
        return .success(.file(path: path, data: data))
    }

    private func list(_ path: String) -> FolderListing {
        let fm = FileManager.default
        let entries = ((try? fm.contentsOfDirectory(atPath: path)) ?? []).filter { !isSecret(path + "/" + $0) && $0 != ".DS_Store" }
            .map { n -> FolderListing.Entry in
                var st = stat()
                let ok = stat(path + "/" + n, &st) == 0
                return .init(name: n, isFolder: ok && st.st_mode & S_IFMT == S_IFDIR, size: ok ? Int(st.st_size) : 0)
            }
            .sorted { $0.isFolder != $1.isFolder ? $0.isFolder : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return FolderListing(path: path, entries: Array(entries.prefix(Self.maxEntries)), truncated: entries.count > Self.maxEntries)
    }

    // MARK: What is allowed

    private func inFolders(_ real: String) -> Bool {
        let realHome = Self.realPath(home) ?? home
        return folders.contains { f in
            guard let root = Self.realPath(f) else { return false }
            return Self.holds(root, real, home: realHome)
        }
    }

    /// `real` is `root` or in it, and `root` isn't so wide that it would open the whole home folder.
    private static func holds(_ root: String, _ real: String, home: String) -> Bool {
        guard root != "/", root != home, !home.hasPrefix(root + "/") else { return false }
        return real == root || real.hasPrefix(root + "/")
    }

    /// The chat names this folder, or one it is in, by its full path.
    private func inNamedFolder(_ path: String, _ real: String) -> Bool {
        let realHome = Self.realPath(home) ?? home
        var seen = Set<String>()
        for start in [path, real] {
            var p = start
            while p.count > 1, seen.insert(p).inserted {
                if let root = Self.realPath(p), root != realHome + "/Library", Self.holds(root, real, home: realHome),
                   isMentioned(p, root, folder: true) { return true }
                p = (p as NSString).deletingLastPathComponent
            }
        }
        return false
    }

    private func isMentioned(_ path: String, _ real: String, folder: Bool = false) -> Bool {
        var forms: [String] = []
        for p in Set([path, real]) {
            forms.append(p)
            if p.hasPrefix(home + "/") { forms.append("~" + p.dropFirst(home.count)) }
        }
        let written = forms.flatMap { [$0, $0.replacingOccurrences(of: " ", with: "\\ ")] }.flatMap { [$0, Self.jsonEscaped($0)] }
        return Set(written).contains { mentions(Data($0.utf8), folder: folder) }
    }

    private static let secretFolders: Set<String> = [".ssh", ".gnupg", ".aws", ".kube", ".azure", ".docker", ".password-store", "keychains", "gcloud"]
    private static let secretNames: Set<String> = [
        ".netrc", ".npmrc", ".pypirc", ".git-credentials", ".envrc", ".pgpass", ".vault-token", ".htpasswd", "credentials", "credentials.json",
        ".credentials.json", ".claude.json", "login data", "cookies", ".zsh_history", ".bash_history",
    ]
    private static let secretExtensions: Set<String> = ["p12", "pfx", "p8", "jks", "keystore", "keychain", "keychain-db", "kdbx", "ppk"]

    func isSecret(_ path: String) -> Bool {
        if path == support || path.hasPrefix(support + "/") {
            return !["/uploads/", "/commands/"].contains { path.hasPrefix(support + $0) }
        }
        let parts = path.lowercased().split(separator: "/").map(String.init)
        guard let name = parts.last else { return false }
        if path.contains("/.config/gh/") { return true }
        if parts.contains(where: Self.secretFolders.contains) || Self.secretNames.contains(name) { return true }
        if name == ".env" || name.hasPrefix(".env.") || name.hasSuffix(".env") {
            return ![".example", ".sample", ".template"].contains { name.hasSuffix($0) }
        }
        if name.hasPrefix("id_"), ["id_rsa", "id_dsa", "id_ecdsa", "id_ed25519"].contains(where: name.hasPrefix), !name.hasSuffix(".pub") { return true }
        return Self.secretExtensions.contains((name as NSString).pathExtension)
    }

    /// A PEM private key, whatever the file is called (`.key` is also Keynote's extension).
    static func holdsPrivateKey(_ data: Data) -> Bool {
        let head = String(decoding: data.prefix(64), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return head.hasPrefix("-----BEGIN") && head.contains("PRIVATE KEY")
    }

    // MARK: The chat's record

    /// The path stands in the record on its own: not as the start or the middle of a longer one. `folder`: it may end in "/".
    func mentions(_ needle: Data, folder: Bool = false) -> Bool {
        var hit = false
        Self.scan(record, needle) { bytes, at in
            let end = at + needle.count
            hit = Self.startsPath(bytes, at)
                && (Self.endsPath(bytes, end) || (folder && bytes[end] == 0x2F && Self.endsPath(bytes, end + 1)))
            return !hit
        }
        return hit
    }

    /// Absolute paths in the record that end with "/<rel>", the newest first.
    func pathsEnding(with rel: String) -> [String] {
        let needle = Data(("/" + Self.jsonEscaped(rel)).utf8)
        var out: [String] = []
        Self.scan(record, needle) { bytes, at in
            let end = at + needle.count
            guard Self.endsPath(bytes, end) else { return true }
            var start = at
            while start > 0, at - start < 1024, !Self.stops.contains(bytes[start - 1]) { start -= 1 }
            // "\n/Users/…" in JSON: the letter belongs to the escape.
            if start > 0, bytes[start - 1] == 0x5C, bytes[start] != 0x2F { start += 1 }
            guard bytes[start] == 0x2F else { return true }
            let p = Self.standard(String(decoding: bytes[start..<at], as: UTF8.self) + "/" + rel)
            out.removeAll { $0 == p }
            out.append(p)
            if out.count > 50 { out.removeFirst() }
            return true
        }
        return out.reversed()
    }

    /// Every `"cwd"` of a transcript, the latest first.
    static func workingFolders(in data: Data) -> [String] {
        var out: [String] = []
        let key = Data(#""cwd":""#.utf8)
        scan(data, key) { bytes, at in
            let start = at + key.count
            var end = start
            while end < bytes.count, bytes[end] != 0x22, end - start < 4096 { end += bytes[end] == 0x5C ? 2 : 1 }
            guard end < bytes.count, bytes[end] == 0x22 else { return true }
            let raw = Data(#"[""#.utf8) + Data(bytes[start..<end]) + Data(#""]"#.utf8)
            guard let f = (try? JSONSerialization.jsonObject(with: raw) as? [String])?.first, f.hasPrefix("/") else { return true }
            if out.last != f { out.removeAll { $0 == f }; out.append(f) }
            return true
        }
        return out.reversed()
    }

    /// Calls `body` at each place `needle` stands, until it returns false.
    private static func scan(_ data: Data, _ needle: Data, _ body: (UnsafeRawBufferPointer, Int) -> Bool) {
        guard !needle.isEmpty, data.count >= needle.count else { return }
        data.withUnsafeBytes { hay in
            needle.withUnsafeBytes { n in
                var from = 0
                while from + n.count <= hay.count,
                      let p = memmem(hay.baseAddress! + from, hay.count - from, n.baseAddress!, n.count) {
                    let at = p - UnsafeMutableRawPointer(mutating: hay.baseAddress!)
                    guard body(hay, at) else { return }
                    from = at + 1
                }
            }
        }
    }

    private static let stops = Set<UInt8>(" \t\n\r\"'`<>|;:,()[]{}=*\\".utf8)

    private static func isWord(_ b: UInt8) -> Bool {
        b >= 0x80 || b == 0x5F || b == 0x2D || (0x30...0x39).contains(b) || (0x41...0x5A).contains(b) || (0x61...0x7A).contains(b)
    }

    private static func startsPath(_ b: UnsafeRawBufferPointer, _ at: Int) -> Bool {
        guard at > 0 else { return true }
        let p = b[at - 1]
        if at > 1, b[at - 2] == 0x5C, "nrt".utf8.contains(p) { return true }   // an escaped line break or tab
        return !isWord(p) && p != 0x2F && p != 0x2E && p != 0x7E
    }

    private static func endsPath(_ b: UnsafeRawBufferPointer, _ end: Int) -> Bool {
        guard end < b.count else { return true }
        if b[end] == 0x2E { return end + 1 >= b.count || !isWord(b[end + 1]) }   // "a.md." ends a sentence, "a.md.bak" doesn't
        return !isWord(b[end]) && b[end] != 0x2F
    }

    static func jsonEscaped(_ s: String) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: [s], options: .withoutEscapingSlashes) else { return s }
        return String(String(decoding: d, as: UTF8.self).dropFirst(2).dropLast(2))
    }

    static func standard(_ p: String) -> String { (p as NSString).standardizingPath }

    static func realPath(_ p: String) -> String? {
        guard let r = realpath(p, nil) else { return nil }
        defer { free(r) }
        return String(cString: r)
    }
}
