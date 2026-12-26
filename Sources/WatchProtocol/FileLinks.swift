import Foundation

/// Reading a file of the Mac on the phone: `GET /v1/chats/<chat>/file?path=&base=`.
public enum FileView {
    /// The largest file the Mac sends.
    public static let maxBytes = 50 << 20
    public enum Header {
        /// "file" (the body is its bytes) or "folder" (the body is a `FolderListing`).
        public static let kind = "X-Session-Watch-Kind"
        /// The file's full path on the Mac, percent-encoded.
        public static let path = "X-Session-Watch-Path"
    }
    /// `ChatMessage.toolName` of a file opened with `open` in a terminal session.
    public static let openTool = "open"
}

public struct FolderListing: Codable, Hashable, Sendable {
    public struct Entry: Codable, Hashable, Sendable, Identifiable {
        public var name: String
        public var isFolder: Bool
        public var size: Int
        public var id: String { name }
        public init(name: String, isFolder: Bool, size: Int) { self.name = name; self.isFolder = isFolder; self.size = size }
    }
    public var path: String
    public var entries: [Entry]
    /// More entries than the Mac lists.
    public var truncated: Bool
    public init(path: String, entries: [Entry], truncated: Bool = false) {
        self.path = path; self.entries = entries; self.truncated = truncated
    }
}

/// A file as a chat names it: absolute, `~/` or relative, maybe with a line.
public struct FileRef: Hashable, Sendable {
    public static let scheme = "swfile"
    public var path: String
    public var line: Int?

    public init(path: String, line: Int? = nil) { self.path = path; self.line = line }

    /// "a.swift:42", "a.swift:42:7", "a.swift#L42-L50".
    public init(written: String) {
        let ns = written as NSString
        guard let m = Self.suffix.firstMatch(in: written, range: NSRange(location: 0, length: ns.length)) else {
            self.init(path: written); return
        }
        let digits = m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range(at: 2)
        self.init(path: ns.substring(to: m.range.location), line: Int(ns.substring(with: digits)))
    }
    private static let suffix = try! NSRegularExpression(pattern: #"(?::(\d+)(?:[:-]\d+)*|#L(\d+)(?:-L?\d+)?)$"#)

    /// The link the app opens in its viewer.
    public var url: URL {
        var c = URLComponents()
        c.scheme = Self.scheme
        c.host = "file"
        c.queryItems = [URLQueryItem(name: "p", value: path)] + (line.map { [URLQueryItem(name: "l", value: String($0))] } ?? [])
        return c.url!
    }

    public init?(url: URL) {
        guard url.scheme == Self.scheme, let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let p = q.first(where: { $0.name == "p" })?.value, !p.isEmpty else { return nil }
        self.init(path: p, line: q.first { $0.name == "l" }?.value.flatMap(Int.init))
    }

    /// A markdown link's destination when it is a file: no scheme, `file://`, or "App.swift:42" (which reads as one).
    public init?(link: URL) {
        let scheme = link.scheme ?? ""
        if scheme.contains(".") {
            self.init(written: link.absoluteString.removingPercentEncoding ?? link.absoluteString)
        } else if scheme.isEmpty || scheme == "file" {
            guard link.host == nil || link.host == "" || link.host == "localhost" else { return nil }
            let p = link.path(percentEncoded: false)
            guard !p.isEmpty else { return nil }
            self.init(written: p + (link.fragment.map { "#" + $0 } ?? ""))
            if line == nil, let f = link.fragment, path.hasSuffix("#" + f) { path = p }   // "#a-heading"
        } else { return nil }
    }
}

/// Finds file paths in what a chat shows.
public enum FileLinks {
    public enum Context: Sendable {
        case prose
        /// `inline code`: the whole span may be one path, with spaces or just a file name.
        case codeSpan
        /// Fenced code and terminal output: only absolute and `~/` paths (code is full of relative-looking strings).
        case codeBlock
    }
    public struct Match: Equatable, Sendable {
        public var range: Range<String.Index>
        public var ref: FileRef
    }

    private static let roots = "~/|/(?:Users|Volumes|tmp|private|var|opt|etc|usr|Library|Applications)/"
    private static let rooted = #"(?<![\w/.~:\\-])(?:"# + roots + #")(?:\\ |[^\s"'`<>|;:,()\[\]{}*#\\])+"#
    private static let relative = #"(?<![\w/.~:@\\-])(?:\.{1,2}/)*(?:[\w.@+-]+/)+[\w.@+-]*\.[A-Za-z][A-Za-z0-9]{0,9}(?![\w/])"#
    private static let line = #"(?::\d+(?:[:-]\d+)*|#L\d+(?:-L?\d+)?)?"#
    private static let anyPath = try! NSRegularExpression(pattern: "(?:" + rooted + "|" + relative + ")" + line)
    private static let rootedPath = try! NSRegularExpression(pattern: rooted + line)
    private static let wholeRooted = try! NSRegularExpression(pattern: "^(?:" + roots + #")[^"'`<>|;*\n]+$"#)
    private static let bareFolder = try! NSRegularExpression(pattern: #"^(?:\.{1,2}/)*(?:[\w.@+-]+/)+$"#)
    private static let bareFile = try! NSRegularExpression(pattern: #"^[\w.@+-]*\.([A-Za-z0-9]+)$"#)
    private static let domain = try! NSRegularExpression(pattern: #"^[\w-]+(?:\.[\w-]+)*\.(?:com|org|net|io|dev|co|af|ai|app|gov|edu)/"#)

    /// Extensions a lone file name in inline code must have to count (`server.uploads` is not a file).
    static let known: Set<String> = [
        "md", "markdown", "txt", "log", "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "csv", "tsv", "rtf", "pages", "numbers",
        "png", "jpg", "jpeg", "gif", "webp", "heic", "svg", "tiff", "bmp", "ico", "mp4", "mov", "m4v", "mp3", "wav", "m4a", "aiff",
        "html", "htm", "css", "scss", "js", "mjs", "cjs", "jsx", "ts", "tsx", "vue", "svelte", "json", "jsonl", "yaml", "yml", "toml",
        "xml", "plist", "ini", "conf", "swift", "m", "h", "c", "cpp", "hpp", "cc", "cs", "java", "kt", "kts", "go", "rs", "rb", "py",
        "php", "sh", "zsh", "bash", "sql", "graphql", "proto", "dart", "lua", "r", "ipynb", "tex", "diff", "patch", "zip", "dmg",
        "usdz", "epub", "strings", "entitlements", "pbxproj", "gradle", "lock",
    ]

    public static func find(in text: String, _ context: Context) -> [Match] {
        guard context == .codeSpan ? (text.contains("/") || text.contains(".")) : text.contains("/") else { return [] }
        if context == .codeSpan, let whole = whole(text) { return [Match(range: text.startIndex..<text.endIndex, ref: whole)] }
        let re = context == .codeBlock ? rootedPath : anyPath
        return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { m in
            guard var r = Range(m.range, in: text) else { return nil }
            // The end of a sentence isn't part of the path.
            while let last = text[r].last, ".!?…".contains(last) { r = r.lowerBound..<text.index(before: r.upperBound) }
            let s = String(text[r])
            guard !s.isEmpty, !matches(domain, s) else { return nil }
            return Match(range: r, ref: FileRef(written: s.replacingOccurrences(of: "\\ ", with: " ")))
        }
    }

    /// A code span that is one path from end to end.
    private static func whole(_ text: String) -> FileRef? {
        let s = text.trimmingCharacters(in: .whitespaces)
        let ref = FileRef(written: s)
        let ext = (ref.path as NSString).pathExtension.lowercased()
        if matches(wholeRooted, ref.path) {
            let plain = ref.path.replacingOccurrences(of: "\\ ", with: " ")
            guard plain.contains(" ") else { return ref }
            // With spaces it may as well be a command: a file name at the end, and nothing that looks like arguments.
            let command = plain.contains("/bin/") || [" /", " -", " ~", " ./"].contains { plain.contains($0) }
            return !command && known.contains(ext) ? FileRef(path: plain, line: ref.line) : nil
        }
        if matches(bareFolder, ref.path), !matches(domain, ref.path) { return ref }
        if matches(bareFile, ref.path), known.contains(ext) { return ref }
        return nil
    }

    private static func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
        re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }
}
