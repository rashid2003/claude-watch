import Foundation

extension Profile {
    /// The pseudo profile terminal chats of the default CLI config dir belong to (never a desktop
    /// window; not in `Snapshot.profiles`). Other config dirs have their own: `CLIConfigDir.profile`.
    public static var terminal: Profile { Profile(id: terminalId, name: "Terminal", dataDir: Paths.claudeHome) }
}

/// One `~/.claude/sessions/<pid>.json` entry: Claude Code's registry of running sessions.
public struct RegistryEntry: Equatable, Sendable {
    public var pid: Int32
    public var sessionId: String
    public var cwd: String
    public var name: String?
    public var status: String?          // "busy" / "idle"
    public var entrypoint: String?      // "claude-desktop", "cli", "sdk-cli", …
    public var kind: String?            // "interactive", …
    public var hostSessionId: String?   // the desktop chat (desktop runs only)
    public var startedAt: Date?
    public var updatedAt: Date?

    public init(pid: Int32, sessionId: String, cwd: String, name: String? = nil, status: String? = nil,
                entrypoint: String? = nil, kind: String? = nil, hostSessionId: String? = nil,
                startedAt: Date? = nil, updatedAt: Date? = nil) {
        self.pid = pid; self.sessionId = sessionId; self.cwd = cwd; self.name = name; self.status = status
        self.entrypoint = entrypoint; self.kind = kind; self.hostSessionId = hostSessionId
        self.startedAt = startedAt; self.updatedAt = updatedAt
    }

    /// Spawned by a desktop window for one of its chats.
    public var isDesktop: Bool { entrypoint == "claude-desktop" || !(hostSessionId ?? "").isEmpty }
    /// A session someone is typing into (headless `-p` runs register too, but nobody is at them).
    public var isInteractive: Bool { (kind == nil || kind == "interactive") && !(entrypoint ?? "").hasPrefix("sdk") }

    static func parse(_ d: [String: Any]) -> RegistryEntry? {
        guard let pid = (d["pid"] as? NSNumber)?.int32Value, pid > 0,
              let sid = d["sessionId"] as? String, !sid.isEmpty else { return nil }
        return RegistryEntry(pid: pid, sessionId: sid, cwd: d["cwd"] as? String ?? "",
                             name: (d["name"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                             status: d["status"] as? String, entrypoint: d["entrypoint"] as? String,
                             kind: d["kind"] as? String, hostSessionId: d["hostSessionId"] as? String,
                             startedAt: JSONFile.date(ms: d["startedAt"]),
                             updatedAt: JSONFile.date(ms: d["updatedAt"] ?? d["statusUpdatedAt"]))
    }
}

/// The account the `claude` CLI is signed into (`~/.claude.json` → `oauthAccount`).
public struct CLIAccount: Equatable, Sendable {
    public var accountUuid: String
    public var orgUuid: String?
    public var email: String?
    public var orgName: String?
    /// "account/org", the same key desktop chats are grouped by.
    public var identity: String { orgUuid.map { accountUuid + "/" + $0 } ?? accountUuid }

    public init(accountUuid: String, orgUuid: String?, email: String?, orgName: String? = nil) {
        self.accountUuid = accountUuid; self.orgUuid = orgUuid; self.email = email; self.orgName = orgName
    }

    public static func read(from url: URL = Paths.claudeGlobalConfig) -> CLIAccount? {
        guard let d = JSONFile.object(at: url), let oa = d["oauthAccount"] as? [String: Any],
              let a = oa["accountUuid"] as? String, !a.isEmpty else { return nil }
        let org = (oa["organizationUuid"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return CLIAccount(accountUuid: a, orgUuid: org, email: oa["emailAddress"] as? String,
                          orgName: (oa["organizationName"] as? String).flatMap { $0.isEmpty ? nil : $0 })
    }
}

/// A `claude` CLI config dir (what `CLAUDE_CONFIG_DIR` points at), with its own login, transcripts
/// (`projects/`), running-session registry (`sessions/`) and tasks. The default is `CLAUDE_CONFIG_DIR`
/// or `~/.claude`; running the CLI as another account (`CLAUDE_CONFIG_DIR=~/.claude-1 claude`) adds more.
/// Each one's terminal chats get their own terminal profile, filed under the account it's signed into.
public struct CLIConfigDir: Equatable, Sendable {
    public var dir: URL
    public var isDefault: Bool
    /// Where the CLI keeps this dir's login: `~/.claude.json` for `~/.claude`, else `<dir>/.claude.json`.
    public var accountFile: URL
    public var account: CLIAccount?
    /// `CLAUDE_CONFIG_DIR` to run the CLI with for this dir; nil (unset) for `~/.claude`.
    public var env: String?

    public var projects: URL { dir.appendingPathComponent("projects") }
    public var registry: URL { dir.appendingPathComponent("sessions") }
    public var settings: URL { dir.appendingPathComponent("settings.json") }
    public var tasks: URL { dir.appendingPathComponent("tasks") }
    /// "claude-1" for `~/.claude-1`.
    public var shortName: String { Self.shortName(dir) }
    /// Stable: the default dir keeps the original terminal profile id, so nothing stored breaks.
    public var profileId: String { isDefault ? Profile.terminalId : Profile.terminalId + ":" + shortName }
    public var profile: Profile {
        Profile(id: profileId, name: isDefault ? "Terminal" : "Terminal (\(shortName))", dataDir: dir)
    }
    /// The identity its chats are filed under: the signed-in account, else the profile on its own.
    public var identity: String { account?.identity ?? profileId }

    public init(dir: URL, isDefault: Bool, home: URL = Paths.home, account: CLIAccount? = nil) {
        self.dir = dir
        self.isDefault = isDefault
        let standard = Self.isStandard(dir, home: home)
        accountFile = standard ? home.appendingPathComponent(".claude.json") : dir.appendingPathComponent(".claude.json")
        env = standard ? nil : dir.path
        self.account = account
    }

    static func shortName(_ dir: URL) -> String {
        let n = dir.lastPathComponent
        return n.hasPrefix(".") ? String(n.dropFirst()) : n
    }

    static func isStandard(_ dir: URL, home: URL) -> Bool {
        dir.standardizedFileURL.path == home.appendingPathComponent(".claude").standardizedFileURL.path
    }

    /// The default dir (always, signed in or not) plus `~/.claude` (when it isn't the default) and every
    /// `~/.claude-*` dir that is signed in or has transcripts, each with the account it's signed into.
    /// Other `~/.claude-*` dirs (another tool's data) are ignored.
    public static func discover(home: URL = Paths.home,
                                env: [String: String] = ProcessInfo.processInfo.environment) -> [CLIConfigDir] {
        let fm = FileManager.default
        let def = env["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? home.appendingPathComponent(".claude")
        var out: [CLIConfigDir] = []
        var seen = Set<String>()
        func add(_ dir: URL, isDefault: Bool) {
            guard seen.insert(dir.resolvingSymlinksInPath().standardizedFileURL.path).inserted else { return }
            var d = CLIConfigDir(dir: dir, isDefault: isDefault, home: home)
            d.account = CLIAccount.read(from: d.accountFile)
            var isDir: ObjCBool = false
            let hasProjects = fm.fileExists(atPath: d.projects.path, isDirectory: &isDir) && isDir.boolValue
            if isDefault || d.account != nil || hasProjects { out.append(d) }
        }
        add(def, isDefault: true)
        let others = ((try? fm.contentsOfDirectory(atPath: home.path)) ?? []).filter { $0.hasPrefix(".claude-") }.sorted()
        for name in [".claude"] + others {
            var isDir: ObjCBool = false
            let url = home.appendingPathComponent(name)
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { continue }
            add(url, isDefault: false)
        }
        return out
    }

    /// The terminal profile with this id, without reading any login; nil if it isn't a terminal id
    /// or its dir is gone.
    public static func profile(id: String, home: URL = Paths.home,
                               env: [String: String] = ProcessInfo.processInfo.environment) -> Profile? {
        guard Profile.isTerminalId(id) else { return nil }
        if id == Profile.terminalId {
            let def = env["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
                ?? home.appendingPathComponent(".claude")
            return CLIConfigDir(dir: def, isDefault: true, home: home).profile
        }
        return discover(home: home, env: env).first { $0.profileId == id }?.profile
    }

    /// One terminal chat per session id: when two dirs hold the same transcript (a copied chat), the
    /// newest transcript wins, then the earlier dir. `live` are each dir's running registry entries;
    /// only the winning dir's entries are kept.
    public static func merge(_ perDir: [(profileId: String, sessions: [SessionInfo], live: [RegistryEntry])])
        -> (sessions: [SessionInfo], live: [RegistryEntry]) {
        var best: [String: SessionInfo] = [:]
        for d in perDir {
            for s in d.sessions {
                if let old = best[s.id], old.recordModifiedAt >= s.recordModifiedAt { continue }
                best[s.id] = s
            }
        }
        let live = perDir.flatMap { d in d.live.filter { best[$0.sessionId].map { $0.profileId == d.profileId } ?? true } }
        return (best.values.sorted { $0.lastActivityAt > $1.lastActivityAt }, live)
    }
}

/// What the head and tail of a transcript say about the chat (cached per file size).
struct TranscriptMeta: Equatable {
    var entrypoint: String?
    var cwd: String?
    var firstPrompt: String?
    var title: String?
    /// The name the user gave the chat (`/rename`, or a rename from the phone): beats the running process's name.
    var customTitle: String?
    /// Something was asked or answered. A session that only holds commands like `/clear` is empty.
    var hasUser = false
    /// The first message's id. Copies of a chat (moved to another account, branched) share it.
    var origin: String?
    /// The session `/clear` started.
    var fromClear = false
}

/// Finds Claude Code sessions that don't belong to a desktop chat: running ones from the session
/// registry, plus recent transcripts in `<config dir>/projects` written by the `claude` CLI.
/// One index per CLI config dir.
public final class TerminalSessionIndex {
    public static let window: TimeInterval = 7 * 86400
    private let registryDir: URL
    private let projectsDir: URL
    private let isAlive: (RegistryEntry) -> Bool
    private var meta: [String: (size: UInt64, mtime: Date, meta: TranscriptMeta)] = [:]
    private var files: [String: (url: URL, mtime: Date)] = [:]   // session id -> newest transcript
    private var listedAt: Date = .distantPast
    private let listings = DirectoryListings()
    /// Which session each running `claude` had at the last pass, and sessions it left: old id → the one it went to.
    private var sessionOf: [Int32: String] = [:]
    private var left: [String: String] = [:]
    private var cleared: [String] = []

    /// Chats left with `/clear` since the last call: the terminal went on in a new session.
    func takeCleared() -> [String] { defer { cleared = [] }; return cleared }

    /// The first message's id of a listed chat (`TranscriptMeta.origin`).
    func origin(_ id: String) -> String? { files[id].flatMap { meta[$0.url.path]?.meta.origin } }

    private func noteCleared(_ live: [RegistryEntry]) {
        let now = Dictionary(live.filter(\.isInteractive).map { ($0.pid, $0.sessionId) }, uniquingKeysWith: { a, _ in a })
        for (pid, id) in now { if let old = sessionOf[pid], old != id { left[old] = id } }
        sessionOf = now
        let open = Set(live.map(\.sessionId))
        for (old, new) in left {
            guard let f = files[new] else { continue }   // its transcript isn't written (or listed) yet
            left[old] = nil
            if transcriptMeta(f.url, mtime: f.mtime).fromClear, !open.contains(old) { cleared.append(old) }
        }
    }

    /// `isAlive` defaults to checking the pid against the process table (and its start time,
    /// so a recycled pid doesn't count).
    public init(registryDir: URL = Paths.sessionRegistry, projectsDir: URL = Paths.projects,
                isAlive: ((RegistryEntry) -> Bool)? = nil) {
        self.registryDir = registryDir
        self.projectsDir = projectsDir
        self.isAlive = isAlive ?? Self.processAlive
    }

    public convenience init(_ dir: CLIConfigDir, isAlive: ((RegistryEntry) -> Bool)? = nil) {
        self.init(registryDir: dir.registry, projectsDir: dir.projects, isAlive: isAlive)
    }

    /// Every parseable registry entry, live or not.
    public func registry() -> [RegistryEntry] {
        let fm = FileManager.default
        return ((try? fm.contentsOfDirectory(atPath: registryDir.path)) ?? [])
            .filter { $0.hasSuffix(".json") }
            .compactMap { JSONFile.object(at: registryDir.appendingPathComponent($0)).flatMap(RegistryEntry.parse) }
    }

    /// Registry entries of running non-desktop sessions.
    public func liveEntries() -> [RegistryEntry] {
        registry().filter { !$0.isDesktop && isAlive($0) }
    }

    /// Terminal chats: transcripts active within `window` (or with a running process) whose id isn't
    /// any desktop chat's CLI session, written by the CLI rather than the desktop app or a script.
    /// `live` are the running non-desktop registry entries (see `liveEntries`); chats are filed under
    /// `profileId` (the config dir's terminal profile) and `accountUuid`.
    public func sessions(excluding desktopIds: Set<String>, live: [RegistryEntry], accountUuid: String,
                         profileId: String = Profile.terminalId,
                         now: Date = Date(), window: TimeInterval = TerminalSessionIndex.window) -> [SessionInfo] {
        let stale = now.timeIntervalSince(listedAt)
        if stale > 30 || (stale > 5 && live.contains { files[$0.sessionId] == nil }) {
            listFiles()
            listedAt = now
        }
        noteCleared(live)
        var liveById: [String: RegistryEntry] = [:]
        for e in live where !desktopIds.contains(e.sessionId) {
            if let old = liveById[e.sessionId], old.isInteractive { continue }
            liveById[e.sessionId] = e
        }
        var out: [SessionInfo] = []
        for (id, f) in files where !desktopIds.contains(id) {
            let entry = liveById[id]
            guard entry != nil || now.timeIntervalSince(f.mtime) < window else { continue }
            let m = transcriptMeta(f.url, mtime: f.mtime)
            guard m.hasUser || entry != nil else { continue }
            if let e = m.entrypoint {
                // Desktop chats (even ones whose record is gone) and scripted `claude -p` runs aren't terminal chats.
                if e == "claude-desktop" { continue }
                if e.hasPrefix("sdk"), entry?.isInteractive != true { continue }
            }
            out.append(Self.info(id: id, meta: m, mtime: f.mtime, entry: entry, accountUuid: accountUuid, profileId: profileId))
        }
        let paths = Set(files.values.map(\.url.path))
        meta = meta.filter { paths.contains($0.key) }
        return out.sorted { $0.lastActivityAt > $1.lastActivityAt }
    }

    static func info(id: String, meta m: TranscriptMeta, mtime: Date, entry: RegistryEntry?, accountUuid: String,
                     profileId: String = Profile.terminalId) -> SessionInfo {
        let cwd = m.cwd ?? entry?.cwd ?? ""
        let title = m.customTitle ?? entry?.name ?? m.title ?? m.firstPrompt.map { Self.clip($0, 80) }
            ?? ((cwd as NSString).lastPathComponent.isEmpty ? "Terminal chat" : (cwd as NSString).lastPathComponent)
        var info = SessionInfo(id: id, cliSessionId: id, priorCliSessionIds: [], profileId: profileId,
                               accountUuid: accountUuid, title: title, cwd: cwd, model: nil, permissionMode: nil,
                               lastActivityAt: max(mtime, entry?.updatedAt ?? .distantPast), isArchived: false,
                               desktopError: nil, desktopErrorAt: nil, hasPendingPermission: false,
                               recordModifiedAt: mtime, folder: "")
        info.isTerminal = true
        info.openInTerminal = entry?.isInteractive == true ? true : nil
        return info
    }

    static func clip(_ s: String, _ n: Int) -> String {
        let one = s.split(whereSeparator: \.isNewline).first.map(String.init) ?? s
        let t = one.trimmingCharacters(in: .whitespaces)
        return t.count > n ? String(t.prefix(n - 1)) + "…" : t
    }

    private func listFiles() {
        var out: [String: (url: URL, mtime: Date)] = [:]
        listings.beginPass()
        defer { listings.endPass() }
        let root = projectsDir.path
        for project in listings.names(root) {
            let dir = root + "/" + project
            for entry in listings.names(dir) where entry.hasSuffix(".jsonl") {
                let id = String(entry.dropLast(6))
                guard id.count == 36, UUID(uuidString: id) != nil else { continue }
                let path = dir + "/" + entry
                let mtime = FileStat.mtime(path) ?? .distantPast
                if let old = out[id], old.mtime >= mtime { continue }
                out[id] = (URL(fileURLWithPath: path, isDirectory: false), mtime)
            }
        }
        files = out
    }

    private func transcriptMeta(_ url: URL, mtime: Date) -> TranscriptMeta {
        let size = FileStat.get(url.path)?.size ?? 0
        if let c = meta[url.path], c.size == size, c.mtime == mtime { return c.meta }
        let m = autoreleasepool { Self.readMeta(url, size: size) }
        meta[url.path] = (size, mtime, m)
        return m
    }

    /// Reads the first 64 KB (entrypoint, cwd, first prompt) and the last 256 KB (newest title).
    /// Only lines that can still change the result are JSON-parsed (picked by a cheap byte search),
    /// so re-reading an active transcript whenever it grows costs little.
    static func readMeta(_ url: URL, size: UInt64) -> TranscriptMeta {
        guard let h = try? FileHandle(forReadingFrom: url) else { return TranscriptMeta() }
        defer { try? h.close() }
        var m = TranscriptMeta()
        let head = (try? h.read(upToCount: 64 << 10)) ?? Data()
        var titles: [String: String] = [:]
        /// Parses the lines `want` picks, in order; `want` sees the state left by the lines before it.
        func each(_ data: Data, dropFirst: Bool, want: (Data) -> Bool, _ body: ([String: Any]) -> Void) {
            // Line ends found with memchr (splitting byte by byte cost more than the parsing it saves).
            var ranges: [Range<Int>] = []
            data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
                guard let base = buf.baseAddress else { return }
                var start = 0
                while start < buf.count {
                    guard let p = memchr(base + start, 0x0A, buf.count - start) else { break }   // cut mid-line
                    let nl = base.distance(to: UnsafeRawPointer(p))
                    if nl > start { ranges.append(start..<nl) }
                    start = nl + 1
                }
            }
            if dropFirst, !ranges.isEmpty { ranges.removeFirst() }
            for r in ranges {
                let line = data[(data.startIndex + r.lowerBound)..<(data.startIndex + r.upperBound)]
                guard want(line), let o = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
                body(o)
            }
        }
        func has(_ line: Data, _ needle: Data) -> Bool { line.fastRange(of: needle) != nil }
        func mayBeTitle(_ line: Data) -> Bool { Needle.titles.contains { has(line, $0) } }
        func noteTitle(_ o: [String: Any]) {
            switch o["type"] as? String {
            case "custom-title": if let t = o["customTitle"] as? String, !t.isEmpty { titles["custom"] = t }
            case "ai-title": if let t = (o["aiTitle"] ?? o["title"]) as? String, !t.isEmpty { titles["ai"] = t }
            case "summary": if let t = o["summary"] as? String, !t.isEmpty { titles["summary"] = t }
            case "agent-name": if let t = o["agentName"] as? String, !t.isEmpty { titles["agent"] = t }
            default: break
            }
        }
        each(head, dropFirst: false, want: { line in
            (m.entrypoint == nil && has(line, Needle.entrypoint)) || (m.cwd == nil && has(line, Needle.cwd))
                || (m.firstPrompt == nil && has(line, Needle.user)) || (!m.hasUser && has(line, Needle.assistant)) || mayBeTitle(line)
        }) { o in
            if m.entrypoint == nil, let e = o["entrypoint"] as? String { m.entrypoint = e }
            if m.cwd == nil, let c = o["cwd"] as? String, !c.isEmpty { m.cwd = c }
            noteTitle(o)
            if o["type"] as? String == "assistant" { m.hasUser = true }
            guard o["type"] as? String == "user", o["isMeta"] as? Bool != true, o["isSidechain"] as? Bool != true else { return }
            if m.origin == nil { m.origin = o["uuid"] as? String; m.fromClear = commandName(o) == "/clear" }
            if !isCommandOnly(o) { m.hasUser = true }
            if m.firstPrompt == nil, let text = promptText(o) { m.firstPrompt = text }
        }
        if size > UInt64(head.count) {
            let start = size > 256 << 10 ? size - (256 << 10) : UInt64(head.count)
            try? h.seek(toOffset: start)
            let tail = (try? h.readToEnd()) ?? Data()
            each(tail, dropFirst: start > UInt64(head.count),
                 want: { line in mayBeTitle(line) || (!m.hasUser && (has(line, Needle.user) || has(line, Needle.assistant))) }) { o in
                noteTitle(o)
                if o["type"] as? String == "assistant" { m.hasUser = true }
                if !m.hasUser, o["type"] as? String == "user", o["isMeta"] as? Bool != true, !isCommandOnly(o) { m.hasUser = true }
            }
        }
        m.customTitle = titles["custom"]
        m.title = titles["custom"] ?? titles["ai"] ?? titles["summary"] ?? titles["agent"]
        return m
    }

    private enum Needle {
        static let entrypoint = Data("\"entrypoint\"".utf8)
        static let cwd = Data("\"cwd\"".utf8)
        static let user = Data("\"user\"".utf8)
        static let assistant = Data("\"assistant\"".utf8)
        static let titles = ["\"custom-title\"", "\"ai-title\"", "\"summary\"", "\"agent-name\""].map { Data($0.utf8) }
    }

    /// "/clear" for the line a slash command leaves.
    static func commandName(_ o: [String: Any]) -> String? {
        guard let c = (o["message"] as? [String: Any])?["content"] as? String, let a = c.range(of: "<command-name>"),
              let b = c.range(of: "</command-name>"), a.upperBound <= b.lowerBound else { return nil }
        return String(c[a.upperBound..<b.lowerBound])
    }

    /// A slash command or what it printed: nothing Claude was asked (a command it answers has an answer after it).
    static func isCommandOnly(_ o: [String: Any]) -> Bool {
        guard let c = (o["message"] as? [String: Any])?["content"] as? String else { return false }
        return ["<command-name>", "<command-message>", "<local-command-"].contains { c.hasPrefix($0) }
    }

    /// The text of a typed prompt; nil for tool results, commands and injected reminders.
    static func promptText(_ o: [String: Any]) -> String? {
        let content = (o["message"] as? [String: Any])?["content"]
        var text: String?
        if let s = content as? String { text = s }
        else if let blocks = content as? [[String: Any]] {
            if blocks.contains(where: { $0["type"] as? String == "tool_result" }) { return nil }
            text = blocks.first { $0["type"] as? String == "text" }?["text"] as? String
        }
        guard let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty, !t.hasPrefix("<") else { return nil }
        return t
    }

    /// The pid is running and started no later than the session did (else it's a recycled pid).
    static func processAlive(_ e: RegistryEntry) -> Bool {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, e.pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == e.pid else { return false }
        guard let started = e.startedAt else { return true }
        let tv = info.kp_proc.p_un.__p_starttime
        let procStart = Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1e6)
        return procStart <= started.addingTimeInterval(60)
    }
}
