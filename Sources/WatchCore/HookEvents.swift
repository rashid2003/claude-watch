import Darwin
import Foundation
import WatchProtocol

// Claude Code lifecycle hooks as change signals (design doc 2026-12-06-live-sync.md, section 3.1). Claude Code runs
// `claude-watch hook-event` (an async command hook, installed next to the PermissionRequest hook) on
// UserPromptSubmit, Stop, StopFailure, SubagentStop, Notification, SessionStart and SessionEnd; it forwards the
// hook's JSON to the bridge's loopback-only `POST /v1/hook` with a per-install token and exits 0 without output, so
// it never slows Claude down or shows up in its transcript. `Stop` / `StopFailure` are the authoritative "turn
// ended" (the 30 s transcript-mtime rule stays for chats without hooks); `UserPromptSubmit` is "turn started".

/// One hook event, as the Monitor keeps it per CLI session id.
public struct HookSignal: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case userPromptSubmit = "UserPromptSubmit"
        case stop = "Stop"
        case stopFailure = "StopFailure"
        case subagentStop = "SubagentStop"
        case notification = "Notification"
        case sessionStart = "SessionStart"
        case sessionEnd = "SessionEnd"
        case other

        public init(from decoder: Decoder) throws {
            self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other
        }

        /// The events the hook is installed for.
        public static let installed: [Kind] = [.userPromptSubmit, .stop, .stopFailure, .subagentStop, .notification,
                                               .sessionStart, .sessionEnd]

        /// Ends the chat's turn (the chat is idle now, whatever the transcript's mtime says).
        public var endsTurn: Bool { self == .stop || self == .stopFailure || self == .sessionEnd }
    }

    public var kind: Kind
    /// Claude Code's `session_id`: the chat's CLI session id.
    public var sessionId: String
    public var transcriptPath: String?
    public var at: Date

    public init(kind: Kind, sessionId: String, transcriptPath: String? = nil, at: Date = Date()) {
        self.kind = kind; self.sessionId = sessionId; self.transcriptPath = transcriptPath; self.at = at
    }

    /// From the hook's stdin JSON (`hook_event_name`, `session_id`, `transcript_path`); nil without a session id.
    public init?(hookInput data: Data, at: Date = Date()) {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let sid = obj["session_id"] as? String, !sid.isEmpty else { return nil }
        let kind = (obj["hook_event_name"] as? String).flatMap(Kind.init(rawValue:)) ?? .other
        self.init(kind: kind, sessionId: sid, transcriptPath: obj["transcript_path"] as? String, at: at)
    }

    /// The chat's activity with this (its latest) hook event on top. Only a hook-reported turn start or end
    /// overrides what the transcript says, and only while the transcript hasn't moved on since:
    /// - a turn end makes a "working" chat idle at once (instead of after 30 s of quiet), unless the transcript
    ///   has entries after it that aren't a finished turn (another Stop hook made Claude go on, or a new turn the
    ///   hooks didn't report);
    /// - a turn start makes an idle chat working before the prompt reaches the transcript (10 minutes at most,
    ///   and not once the transcript shows that turn finished).
    public static func activity(_ a: SessionStatus.Activity, hook: HookSignal?, tail: TranscriptTail,
                                now: Date) -> SessionStatus.Activity {
        guard let h = hook else { return a }
        let finished: Set<TranscriptTail.Last> = [.assistantDone, .apiError, .rateLimited]
        if h.kind.endsTurn {
            guard a == .working else { return a }
            if let at = tail.lastAt, at > h.at.addingTimeInterval(1), !finished.contains(tail.last) { return a }
            return .idle
        }
        if h.kind == .userPromptSubmit {
            guard a == .idle, now.timeIntervalSince(h.at) < 600 else { return a }
            if let at = tail.lastAt, at >= h.at, finished.contains(tail.last) { return a }
            return .working
        }
        return a
    }
}

/// `claude-watch hook-event`: forwards the hook's stdin to the bridge. Never fails Claude: whatever happens it
/// prints nothing and exits 0, within about a second.
public enum HookForwarder {
    public static let subcommand = "hook-event"
    /// The header carrying the per-install token (`HookToken`).
    public static let tokenHeader = "x-claude-watch-hook"

    /// Posts `body` to `http://127.0.0.1:<port>/v1/hook`. Returns the HTTP status, nil when the bridge isn't there.
    @discardableResult
    public static func post(_ body: Data, port: Int, token: String, timeout: TimeInterval = 1) -> Int? {
        var head = "POST /v1/hook HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nContent-Type: application/json\r\n"
        head += "\(tokenHeader): \(token)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        guard let reply = LoopbackHTTP.exchange(port: port, request: Data(head.utf8) + body, timeout: timeout) else { return nil }
        // "HTTP/1.1 204 No Content"
        let line = String(decoding: reply.prefix(32), as: UTF8.self).split(separator: " ")
        return line.count >= 2 ? Int(line[1]) : nil
    }

    /// The whole subcommand: reads the bridge port from config.json (without creating it) and the token file.
    public static func run(stdin: Data, configURL: URL = Paths.config, tokenURL: URL = Paths.hookToken) {
        guard !stdin.isEmpty, let token = HookToken.read(at: tokenURL) else { return }
        let port = Config.load(from: configURL)?.bridgePort ?? Config().bridgePort
        post(stdin, port: port, token: token)
    }
}

/// The secret `hook-event` sends with each event, so only hooks run by this user reach `/v1/hook` (relay streams
/// also arrive on loopback). Created by the app (0600) in its support folder.
public enum HookToken {
    public static func read(at url: URL = Paths.hookToken) -> String? {
        guard let s = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count >= 16 ? t : nil
    }

    public static func loadOrCreate(at url: URL = Paths.hookToken) -> String {
        if let t = read(at: url) { return t }
        var b = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, b.count, &b)
        let t = b.map { String(format: "%02x", $0) }.joined()
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(t.utf8).write(to: url, options: .atomic)
        chmod(url.path, 0o600)
        return t
    }

    /// Constant-time comparison.
    public static func matches(_ a: String?, _ b: String) -> Bool {
        guard let a else { return false }
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var d: UInt8 = 0
        for i in x.indices { d |= x[i] ^ y[i] }
        return d == 0
    }
}

/// One blocking HTTP exchange with 127.0.0.1 over a BSD socket (no URLSession: `hook-event` must start and finish
/// in a few milliseconds).
enum LoopbackHTTP {
    static func exchange(port: Int, request: Data, timeout: TimeInterval) -> Data? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: Int(timeout), tv_usec: Int32((timeout - floor(timeout)) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(clamping: port)).bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard ok == 0 else { return nil }
        let sent = request.withUnsafeBytes { write(fd, $0.baseAddress, request.count) }
        guard sent == request.count else { return nil }
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 1024)
        while out.count < 64 * 1024 {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { break }
            out.append(contentsOf: buf[0..<n])
            if out.range(of: Data("\r\n\r\n".utf8)) != nil { break }   // the head is all we look at
        }
        return out.isEmpty ? nil : out
    }
}

/// Adds or removes the `hook-event` hooks in Claude Code's user settings, for every event in
/// `HookSignal.Kind.installed`. Same rules as `PromptHookInstaller`: only our own entries are touched, the file is
/// backed up before a change, a symlinked settings.json is edited through the link, and installing is idempotent
/// (no write when the entries are already there as wanted).
public enum ActivityHookInstaller {
    /// `'<cli>' hook-event`.
    public static func command(cli: String) -> String {
        PromptHookInstaller.quote(cli) + " " + HookForwarder.subcommand
    }

    /// Seconds Claude Code allows the hook (it is async and takes milliseconds).
    public static let timeout = 5

    static func isOurs(_ hook: Any) -> Bool {
        guard let h = hook as? [String: Any], let cmd = h["command"] as? String else { return false }
        return cmd.contains("claude-watch") && cmd.hasSuffix(" " + HookForwarder.subcommand)
    }

    static func entry(_ command: String) -> [String: Any] {
        ["type": "command", "command": command, "async": true, "timeout": timeout]
    }

    /// Our entry for every installed event, with this command.
    public static func isInstalled(settings url: URL, command: String? = nil) -> Bool {
        guard let obj = JSONFile.object(at: PromptHookInstaller.realFile(url)),
              let hooks = obj["hooks"] as? [String: Any] else { return false }
        return HookSignal.Kind.installed.allSatisfy { k in
            guard let groups = hooks[k.rawValue] as? [Any] else { return false }
            let ours = groups.flatMap { (($0 as? [String: Any])?["hooks"] as? [Any]) ?? [] }.filter(isOurs)
            guard ours.count == 1 else { return false }
            guard let command else { return true }
            return (ours[0] as? [String: Any])?["command"] as? String == command
        }
    }

    public static func install(settings link: URL, command: String, now: Date = Date()) throws {
        let url = PromptHookInstaller.realFile(link)
        if isInstalled(settings: url, command: command) { return }
        var obj = try PromptHookInstaller.load(url)
        if obj["hooks"] != nil, obj["hooks"] as? [String: Any] == nil {
            throw PromptHookInstaller.InstallError.unreadable("\"hooks\" isn't an object")
        }
        var hooks = obj["hooks"] as? [String: Any] ?? [:]
        for k in HookSignal.Kind.installed {
            if hooks[k.rawValue] != nil, hooks[k.rawValue] as? [Any] == nil {
                throw PromptHookInstaller.InstallError.unreadable("\"hooks.\(k.rawValue)\" isn't a list")
            }
        }
        for k in HookSignal.Kind.installed {
            var groups = strip(hooks[k.rawValue])
            groups.append(["hooks": [entry(command)]])
            hooks[k.rawValue] = groups
        }
        obj["hooks"] = hooks
        try PromptHookInstaller.save(obj, to: url, now: now)
    }

    /// Removes our entries, leaving everything else. No write when none is there.
    public static func remove(settings link: URL, now: Date = Date()) throws {
        let url = PromptHookInstaller.realFile(link)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        var obj = try PromptHookInstaller.load(url)
        guard var hooks = obj["hooks"] as? [String: Any] else { return }
        var changed = false
        for k in HookSignal.Kind.installed {
            guard let before = hooks[k.rawValue] as? [Any],
                  before.contains(where: { (($0 as? [String: Any])?["hooks"] as? [Any])?.contains(where: isOurs) == true })
            else { continue }
            changed = true
            let groups = strip(before)
            hooks[k.rawValue] = groups.isEmpty ? nil : groups
        }
        guard changed else { return }
        obj["hooks"] = hooks.isEmpty ? nil : hooks
        try PromptHookInstaller.save(obj, to: url, now: now)
    }

    /// The groups without our hooks (a group left with no hooks is dropped).
    static func strip(_ value: Any?) -> [Any] {
        guard let groups = value as? [Any] else { return [] }
        return groups.compactMap { g -> Any? in
            guard var group = g as? [String: Any], let list = group["hooks"] as? [Any] else { return g }
            let kept = list.filter { !isOurs($0) }
            if kept.count == list.count { return g }
            if kept.isEmpty { return nil }
            group["hooks"] = kept
            return group
        }
    }

    /// Installs (on) or removes (off) in every CLI config dir's settings (shared files once). Errors per file are
    /// collected, not thrown: one unreadable settings.json mustn't stop the others.
    @discardableResult
    public static func sync(on: Bool, cli: String?, dirs: [CLIConfigDir] = CLIConfigDir.discover(),
                            now: Date = Date()) -> [String] {
        var errors: [String] = []
        for file in PromptHookInstaller.files(dirs.map(\.settings)) {
            do {
                if on {
                    guard let cli else { errors.append("claude-watch CLI not found"); break }
                    try install(settings: file, command: command(cli: cli), now: now)
                } else {
                    try remove(settings: file, now: now)
                }
            } catch {
                errors.append(file.path + ": " + error.localizedDescription)
            }
        }
        return errors
    }
}
