import CryptoKit
import Foundation
import Security

// Plan usage (5-hour and weekly limits) for a `claude` CLI config dir.
//
// The desktop app's `plan-usage-history.json` only grows while that window runs; accounts used from a
// terminal never get one. So each CLI config dir is read directly, without ever prompting on its own:
//  1. always: `<dir>/.usage-cache.json`, the `rate_limits` a status line command saw last (a file read);
//  2. only for a dir set to `UsageAccess.onRequest`: the usage endpoint Claude Code's `/usage` reads
//     (`/api/oauth/usage`) with Claude Code's OAuth token, from `<dir>/.credentials.json` or, once per click
//     on "Read Claude Code login", from its Keychain item (`Claude Code-credentials[-<sha256(dir)[:8]>]`).
// Claude Code owns that Keychain item and rewrites it whenever it renews its login, which resets any "Always
// Allow": reading it on a timer meant one password prompt per account every few hours. `UsageLoginPolicy`
// decides when a read may happen. When every source fails the reasons are kept, so the UI can say why.

/// One reading of an account's plan usage, in percent of each limit.
public struct UsageReading: Equatable, Sendable {
    public enum Source: String, Sendable { case api = "usage API", statusline = "statusline cache" }
    public var at: Date
    public var fiveHour: Double?
    public var fiveHourResetsAt: Date?
    public var weekly: Double?
    public var weeklyResetsAt: Date?
    public var source: Source

    public init(at: Date, fiveHour: Double?, fiveHourResetsAt: Date? = nil, weekly: Double?,
                weeklyResetsAt: Date? = nil, source: Source) {
        self.at = at; self.fiveHour = fiveHour; self.fiveHourResetsAt = fiveHourResetsAt
        self.weekly = weekly; self.weeklyResetsAt = weeklyResetsAt; self.source = source
    }

    /// A sample for the forecaster; a missing window counts as unknown-but-unused (0).
    public func sample(org: String) -> UsageSample {
        UsageSample(t: at, org: org, fiveHour: fiveHour ?? 0, weekly: weekly ?? 0)
    }

    public func resetsAt(_ kind: LimitKind) -> Date? { kind == .weekly ? weeklyResetsAt : fiveHourResetsAt }
}

/// Why a usage source gave nothing.
public enum UsageFetchError: Error, Equatable, Sendable, CustomStringConvertible {
    case skipped(String)
    case noLogin(String)
    case keychainDenied(Int32)
    case sealedLogin
    case tokenExpired(Date)
    case missingScope(String)
    case http(Int, String?)
    case rateLimited(Date)
    case network(String)
    case badPayload(String)
    case noFile
    case stale(Date)
    /// The dir is set to `UsageAccess.off`.
    case usageOff
    /// `.onRequest`, but the user hasn't clicked "Read Claude Code login" yet (or it found nothing to use).
    case needsLogin
    /// The token read from the Keychain on the user's click has expired; reading it again needs another click.
    case loginExpired(Date)

    public var description: String {
        switch self {
        case .skipped(let why): return why
        case .noLogin(let why): return why
        case .keychainDenied(let s):
            return "Keychain access to Claude Code's login was denied (\(s)); Session Watch won't ask again "
                + "until you click Read Claude Code login (Settings › Live usage)"
        case .sealedLogin: return "Claude Code keeps this login sealed in its encrypted keychain overflow"
        case .tokenExpired(let d):
            return "Claude Code's token expired \(Self.ago(d)) ago (renews next time `claude` runs in this dir)"
        case .missingScope(let s): return "the token lacks the \(s) scope"
        case .http(let code, let msg):
            let what = code == 401 || code == 403 ? "token rejected" : "error"
            return "HTTP \(code) \(what)" + (msg.map { ": " + $0 } ?? "")
        case .rateLimited(let until): return "rate-limited, retrying in \(Self.ago(Date(), until))"
        case .network(let m): return "network: " + m
        case .badPayload(let m): return "unreadable answer: " + m
        case .noFile: return "none written"
        case .stale(let d): return "last written \(Self.ago(d)) ago"
        case .usageOff: return "off (Session Watch doesn't read Claude Code's login; Settings › Live usage)"
        case .needsLogin: return "on request: click Read Claude Code login in Settings › Live usage (macOS asks once)"
        case .loginExpired(let d):
            return "the Claude Code token read on your click expired \(Self.ago(d)) ago; "
                + "click Read Claude Code login (Settings › Live usage) to read it again"
        }
    }

    static func ago(_ d: Date, _ now: Date = Date()) -> String {
        let s = max(0, abs(now.timeIntervalSince(d)))
        if s < 90 { return "\(Int(s))s" }
        if s < 5400 { return "\(Int(s / 60))m" }
        if s < 36 * 3600 { return "\(Int(s / 3600))h" }
        return "\(Int(s / 86400))d"
    }
}

// MARK: - Parsing

enum UsageJSON {
    static func number(_ v: Any?) -> Double? {
        if let n = v as? NSNumber, !(n === kCFBooleanTrue || n === kCFBooleanFalse) { return n.doubleValue }
        if let s = v as? String { return Double(s) }
        return nil
    }

    /// ISO 8601 (any number of fraction digits, `Z` or an offset) or epoch seconds / milliseconds.
    static func date(_ v: Any?) -> Date? {
        if let n = number(v), !(v is String) { return Date(timeIntervalSince1970: n > 1e12 ? n / 1000 : n) }
        guard var s = v as? String, !s.isEmpty else { return nil }
        if let n = Double(s) { return Date(timeIntervalSince1970: n > 1e12 ? n / 1000 : n) }
        var fraction = 0.0
        if let dot = s.firstIndex(of: ".") {
            let digits = s[s.index(after: dot)...].prefix { $0.isNumber }
            fraction = Double("0." + digits) ?? 0
            s.removeSubrange(dot..<s.index(dot, offsetBy: digits.count + 1))
        }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s).map { $0.addingTimeInterval(fraction) }
    }

    static func object(_ data: Data) throws -> [String: Any] {
        guard let o = try? JSONSerialization.jsonObject(with: data), let d = o as? [String: Any] else {
            throw UsageFetchError.badPayload("not a JSON object")
        }
        return d
    }

    /// `{"utilization": 12, "resets_at": "…"}`, `{"used_percentage": 12, "resets_at": 1796…}` or a bare number.
    static func window(_ v: Any?) -> (percent: Double, resetsAt: Date?)? {
        if let n = number(v) { return (n, nil) }
        guard let d = v as? [String: Any] else { return nil }
        for k in ["utilization", "used_percentage", "used_percent", "percent", "percentage"] {
            if let p = number(d[k]) { return (p, date(d["resets_at"] ?? d["resetsAt"])) }
        }
        return nil
    }
}

public enum UsageAPI {
    public static let url = URL(string: "https://api.anthropic.com/api/oauth/usage")!

    public static func request(token: String) -> URLRequest {
        var r = URLRequest(url: url, timeoutInterval: 15)
        r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        r.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.setValue("claude-watch", forHTTPHeaderField: "User-Agent")
        return r
    }

    /// The usage endpoint's answer: `five_hour` / `seven_day` objects (`utilization`, `resets_at`), or a
    /// `limits` list whose entries name their window (`kind` / `type` / `window` / `id`).
    public static func parse(_ data: Data, at: Date) throws -> UsageReading {
        let o = try UsageJSON.object(data)
        if let e = o["error"] {
            let msg = (e as? [String: Any])?["message"] as? String ?? (e as? String) ?? "error"
            throw UsageFetchError.badPayload(msg)
        }
        var windows: [String: Any] = o
        for entry in o["limits"] as? [[String: Any]] ?? [] {
            for k in ["kind", "type", "window", "id", "name"] {
                if let name = entry[k] as? String, windows[name] == nil || windows[name] is NSNull {
                    windows[name] = entry; break
                }
            }
        }
        let five = UsageJSON.window(windows["five_hour"]), week = UsageJSON.window(windows["seven_day"])
        guard five != nil || week != nil else {
            throw UsageFetchError.badPayload("no five_hour / seven_day (keys: \(o.keys.sorted().joined(separator: ", ")))")
        }
        return UsageReading(at: at, fiveHour: five?.percent, fiveHourResetsAt: five?.resetsAt,
                            weekly: week?.percent, weeklyResetsAt: week?.resetsAt, source: .api)
    }
}

/// `<config dir>/.usage-cache.json`: what a status line command last saw in Claude Code's `rate_limits`,
/// e.g. `{"five_hour":7,"resets_at":1796479800,"seven_day":19,"ts":1796466522}`. The raw statusline
/// shape (`{"rate_limits":{"five_hour":{"used_percentage":7,"resets_at":…}}}`) is read too.
public enum StatuslineCache {
    public static let fileName = ".usage-cache.json"
    /// Older than this, a reading says nothing about the current 5-hour window.
    public static let maxAge: TimeInterval = 7 * 86400

    public static func parse(_ data: Data, modified: Date?) throws -> UsageReading {
        var o = try UsageJSON.object(data)
        if let rl = o["rate_limits"] as? [String: Any] {
            o = rl.merging(o.filter { $0.key == "ts" }) { a, _ in a }
        }
        let five = UsageJSON.window(o["five_hour"]), week = UsageJSON.window(o["seven_day"])
        guard five != nil || week != nil else { throw UsageFetchError.badPayload("no five_hour / seven_day") }
        guard let at = UsageJSON.date(o["ts"] ?? o["at"]) ?? modified else { throw UsageFetchError.badPayload("no timestamp") }
        return UsageReading(at: at, fiveHour: five?.percent,
                            fiveHourResetsAt: five?.resetsAt ?? UsageJSON.date(o["resets_at"]),
                            weekly: week?.percent,
                            weeklyResetsAt: week?.resetsAt ?? UsageJSON.date(o["seven_day_resets_at"]),
                            source: .statusline)
    }

    public static func read(_ dir: CLIConfigDir, now: Date = Date()) -> Result<UsageReading, UsageFetchError> {
        let url = dir.dir.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else { return .failure(.noFile) }
        let mtime = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        do {
            let r = try parse(data, modified: mtime)
            return now.timeIntervalSince(r.at) > maxAge ? .failure(.stale(r.at)) : .success(r)
        } catch let e as UsageFetchError {
            return .failure(e)
        } catch {
            return .failure(.badPayload(error.localizedDescription))
        }
    }
}

/// The OAuth login Claude Code keeps for a config dir.
public struct OAuthToken: Equatable, Sendable {
    public var accessToken: String
    public var expiresAt: Date?
    public var scopes: [String]?

    public init(accessToken: String, expiresAt: Date? = nil, scopes: [String]? = nil) {
        self.accessToken = accessToken; self.expiresAt = expiresAt; self.scopes = scopes
    }

    public func isExpired(at now: Date) -> Bool { expiresAt.map { $0 <= now.addingTimeInterval(60) } ?? false }
}

public enum ClaudeCredentials {
    public static let scope = "user:profile"

    /// `{"claudeAiOauth":{"accessToken":…,"expiresAt":<ms>,"scopes":[…]}}`, possibly hex-encoded.
    public static func parse(_ raw: Data) throws -> OAuthToken {
        var data = raw
        if (try? JSONSerialization.jsonObject(with: data)) == nil,
           let s = String(data: raw, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           let hex = Self.hex(s) {
            data = hex
        }
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw UsageFetchError.badPayload("Claude Code's login isn't JSON")
        }
        guard let oauth = o["claudeAiOauth"] as? [String: Any] else {
            throw o["keychainOverflow"] != nil ? UsageFetchError.sealedLogin
                : UsageFetchError.noLogin("Claude Code's login has no claude.ai OAuth token (API key login?)")
        }
        guard let token = oauth["accessToken"] as? String, !token.isEmpty else {
            throw o["keychainOverflow"] != nil ? UsageFetchError.sealedLogin
                : UsageFetchError.noLogin("Claude Code's login has no access token")
        }
        return OAuthToken(accessToken: token, expiresAt: UsageJSON.date(oauth["expiresAt"]),
                          scopes: oauth["scopes"] as? [String])
    }

    static func hex(_ s: String) -> Data? {
        guard s.count >= 4, s.count % 2 == 0, s.allSatisfy(\.isHexDigit) else { return nil }
        var out = Data(capacity: s.count / 2)
        var i = s.startIndex
        while i < s.endIndex {
            let j = s.index(i, offsetBy: 2)
            guard let b = UInt8(s[i..<j], radix: 16) else { return nil }
            out.append(b); i = j
        }
        return out
    }

    /// Claude Code names its keychain item `Claude Code-credentials`, plus `-<first 8 hex of
    /// sha256(CLAUDE_CONFIG_DIR)>` when `CLAUDE_CONFIG_DIR` is set. `~/.claude` is normally run without it.
    public static func keychainServices(for dir: CLIConfigDir) -> [String] {
        let base = "Claude Code-credentials"
        func hashed(_ path: String) -> String {
            let d = SHA256.hash(data: Data(path.precomposedStringWithCanonicalMapping.utf8))
            return base + "-" + d.map { String(format: "%02x", $0) }.joined().prefix(8)
        }
        let path = dir.dir.path
        var paths = [path, path.hasSuffix("/") ? String(path.dropLast()) : path + "/",
                     dir.dir.resolvingSymlinksInPath().path]
        if path.hasPrefix(Paths.home.path + "/") { paths.append("~" + path.dropFirst(Paths.home.path.count)) }
        var out = dir.env == nil ? [base] : []
        for p in paths where !out.contains(hashed(p)) { out.append(hashed(p)) }
        if dir.env != nil { out.append(base) }   // a dir only ever run as the default
        return out
    }

    /// `<dir>/.credentials.json`, where Claude Code keeps its login when it has no Keychain (a plain file
    /// read: never a password prompt).
    public static func readFile(_ dir: CLIConfigDir) -> Result<OAuthToken, UsageFetchError> {
        let file = dir.dir.appendingPathComponent(".credentials.json")
        guard let data = try? Data(contentsOf: file) else { return .failure(.noLogin("no .credentials.json in \(dir.shortName)")) }
        do { return .success(try parse(data)) } catch let e as UsageFetchError { return .failure(e) }
        catch { return .failure(.badPayload(error.localizedDescription)) }
    }

    /// Claude Code's own Keychain item for `dir`. macOS asks for the password here: Claude Code owns the item
    /// and rewrites it whenever it renews the login, which drops any "Always Allow" given before. So this runs
    /// only when the user clicks "Read Claude Code login" (`UsageLoginPolicy`), never on a timer, and never on
    /// the main or monitor queue (it blocks while the prompt is up).
    public static func readKeychain(_ dir: CLIConfigDir) -> Result<OAuthToken, UsageFetchError> {
        if Paths.isSideBySide {
            return .failure(.skipped("side-by-side build leaves Claude Code's keychain to the installed app"))
        }
        for service in keychainServices(for: dir) {
            let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
            var out: CFTypeRef?
            let status = SecItemCopyMatching(q as CFDictionary, &out)
            switch status {
            case errSecSuccess:
                guard let d = out as? Data else { continue }
                do { return .success(try parse(d)) } catch let e as UsageFetchError { return .failure(e) }
                catch { return .failure(.badPayload(error.localizedDescription)) }
            case errSecItemNotFound:
                continue
            case errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed:
                return .failure(.keychainDenied(status))
            default:
                return .failure(.noLogin("keychain error \(status)"))
            }
        }
        return .failure(.noLogin("no Claude Code login for \(dir.shortName) in the Keychain"))
    }
}

// MARK: - When Claude Code's login may be read

/// How the usage API gets a token for one CLI config dir (`Config.usageAccess`, per dir profile id).
public enum UsageAccess: String, Codable, CaseIterable, Sendable {
    /// Never touch Claude Code's login. Numbers come from the status line cache, the desktop app and transcripts.
    case off
    /// Also ask the usage API, with Claude Code's login read from the Keychain once each time the user clicks
    /// "Read Claude Code login" (or from `<dir>/.credentials.json` when Claude Code keeps one).
    case onRequest

    public var label: String { self == .off ? "Off" : "On request" }
}

/// The one place that decides whether Claude Code's login may be read, and from where.
public enum UsageLoginPolicy {
    public enum Trigger: Sendable { case poll, userAction }
    public enum Step: Equatable, Sendable {
        /// The dir is `.off`: read nothing, ask nothing.
        case off
        /// A token read earlier is still valid: no read at all.
        case useHeld
        /// `<dir>/.credentials.json` (a file read, no prompt).
        case readFile
        /// Claude Code's Keychain item (macOS may ask for the password).
        case readKeychain
    }

    /// The steps to try, in order. `.readKeychain` appears only for a user action on an `.onRequest` dir with
    /// no valid token held: a poll, a timer, an expired token or an earlier "Deny" never reads the Keychain.
    public static func steps(access: UsageAccess, trigger: Trigger, held: OAuthToken?, now: Date,
                             sideBySide: Bool = Paths.isSideBySide) -> [Step] {
        guard access == .onRequest else { return [.off] }
        if let held, !held.isExpired(at: now) { return [.useHeld] }
        if trigger == .poll || sideBySide { return [.readFile] }
        return [.readFile, .readKeychain]
    }
}

// MARK: - Fetching

/// The usage endpoint per config dir, polled in the background. Thread-safe.
public final class LiveUsageStore: @unchecked Sendable {
    public typealias TokenSource = (CLIConfigDir) -> Result<OAuthToken, UsageFetchError>
    public typealias Transport = (URLRequest) -> Result<(Data, HTTPURLResponse), Error>

    public struct Status: Equatable, Sendable {
        public var reading: UsageReading?
        public var error: UsageFetchError?
        public var nextFetch: Date = .distantPast
        /// When the token in use came from the Keychain (read on the user's click) and when it expires.
        public var keychainTokenExpires: Date?
        public var readFromKeychainAt: Date?
        var token: OAuthToken?
        var tokenFromKeychain = false
        var inFlight = false
        public init() {}
    }

    /// Between successful fetches.
    public var interval: TimeInterval = 300
    private var states: [String: Status] = [:]
    private let lock = NSLock()
    private let work = DispatchQueue(label: "claude-watch.usage", qos: .utility)
    private let file: TokenSource
    private let keychain: TokenSource
    private let transport: Transport

    /// `keychain` runs only through `readLogin` (a user action); polls use `file` and tokens already held.
    public init(file: @escaping TokenSource = ClaudeCredentials.readFile,
                keychain: @escaping TokenSource = ClaudeCredentials.readKeychain,
                transport: @escaping Transport = LiveUsageStore.urlSession) {
        self.file = file; self.keychain = keychain; self.transport = transport
    }

    public static func urlSession(_ req: URLRequest) -> Result<(Data, HTTPURLResponse), Error> {
        let sem = DispatchSemaphore(value: 0)
        var result: Result<(Data, HTTPURLResponse), Error> = .failure(URLError(.unknown))
        URLSession.shared.dataTask(with: req) { data, resp, err in
            if let err { result = .failure(err) }
            else if let http = resp as? HTTPURLResponse { result = .success((data ?? Data(), http)) }
            else { result = .failure(URLError(.badServerResponse)) }
            sem.signal()
        }.resume()
        if sem.wait(timeout: .now() + 20) == .timedOut { return .failure(URLError(.timedOut)) }
        return result
    }

    private static func key(_ dir: CLIConfigDir) -> String { dir.dir.standardizedFileURL.path }

    /// The latest reading / error for `dir` (no I/O). An `.off` dir forgets any token it held.
    public func peek(_ dir: CLIConfigDir, access: UsageAccess) -> Status {
        lock.withLock {
            if access == .off { return Self.offStatus }
            return states[Self.key(dir)] ?? Status()
        }
    }

    static var offStatus: Status { var s = Status(); s.error = .usageOff; return s }

    /// The latest reading / error for `dir`; starts a background fetch when one is due. Never reads the Keychain.
    public func status(for dir: CLIConfigDir, access: UsageAccess, now: Date = Date()) -> Status {
        let (s, start) = lock.withLock { () -> (Status, Bool) in
            if access == .off {
                states[Self.key(dir)] = nil
                return (Self.offStatus, false)
            }
            var s = states[Self.key(dir)] ?? Status()
            let due = !s.inFlight && now >= s.nextFetch
            if due { s.inFlight = true; states[Self.key(dir)] = s }
            return (s, due)
        }
        if start { work.async { [self] in fetchNow(dir, access: access, trigger: .poll) } }
        return s
    }

    /// Fetches every due dir now and waits (for one-shot `claude-watch status`). Never reads the Keychain.
    public func prefetch(_ dirs: [CLIConfigDir], access: (CLIConfigDir) -> UsageAccess, timeout: TimeInterval = 10) {
        let group = DispatchGroup()
        for d in dirs where access(d) != .off {
            let due = lock.withLock { () -> Bool in
                var s = states[Self.key(d)] ?? Status()
                guard !s.inFlight, Date() >= s.nextFetch else { return false }
                s.inFlight = true; states[Self.key(d)] = s
                return true
            }
            guard due else { continue }
            group.enter()
            let a = access(d)
            DispatchQueue.global(qos: .utility).async { [self] in fetchNow(d, access: a, trigger: .poll); group.leave() }
        }
        _ = group.wait(timeout: .now() + timeout)
    }

    /// The user clicked "Read Claude Code login": read it once (macOS may ask for the password), then fetch.
    /// Blocks while a Keychain prompt is up: call it off the main queue.
    /// Runs on the polling queue, so a poll in flight can't overwrite what the click read.
    @discardableResult
    public func readLogin(_ dir: CLIConfigDir, access: UsageAccess, now: Date = Date()) -> Status {
        work.sync {
            lock.withLock {
                var s = states[Self.key(dir)] ?? Status()
                // A click always re-reads: drop what's held (it may be the token the server just rejected).
                s.token = nil; s.tokenFromKeychain = false
                states[Self.key(dir)] = s
            }
            return fetchNow(dir, access: access, trigger: .userAction, now: now)
        }
    }

    /// One fetch for `dir`, synchronously (the work queue, `readLogin`, tests).
    @discardableResult
    public func fetchNow(_ dir: CLIConfigDir, access: UsageAccess, trigger: UsageLoginPolicy.Trigger = .poll,
                         now: Date = Date()) -> Status {
        let k = Self.key(dir)
        var s = lock.withLock { states[k] ?? Status() }
        defer { s.inFlight = false; lock.withLock { states[k] = access == .off ? nil : s } }

        var token: OAuthToken?
        var tried: [UsageFetchError] = []
        for step in UsageLoginPolicy.steps(access: access, trigger: trigger, held: s.token, now: now) {
            switch step {
            case .off:
                s = Self.offStatus
                return s
            case .useHeld:
                token = s.token
            case .readFile:
                switch file(dir) {
                case .success(let t) where !t.isExpired(at: now): token = t; s.tokenFromKeychain = false
                case .success(let t): tried.append(.tokenExpired(t.expiresAt ?? now))
                case .failure(let e): tried.append(e)
                }
            case .readKeychain:
                s.readFromKeychainAt = now
                switch keychain(dir) {
                case .success(let t): token = t; s.tokenFromKeychain = true
                case .failure(let e): tried.append(e)
                }
            }
            if token != nil { break }
        }

        guard let token else {
            // Nothing usable. On a click, say what the read gave; on a poll, keep the reason the user last
            // saw (a Deny stays a Deny) and wait for the next click. Polls only re-check the file.
            let held = s.token
            s.token = nil
            if trigger == .userAction {
                s.error = tried.first { if case .keychainDenied = $0 { return true }; return false }
                    ?? tried.last ?? .needsLogin
                s.keychainTokenExpires = nil
            } else if s.tokenFromKeychain, let exp = held?.expiresAt {
                s.error = .loginExpired(exp)
            } else if s.error == nil || s.error == .usageOff {
                s.error = .needsLogin
            }
            s.tokenFromKeychain = false
            s.nextFetch = now.addingTimeInterval(600)
            return s
        }
        if let scopes = token.scopes, !scopes.contains(ClaudeCredentials.scope) {
            s.token = nil; s.error = .missingScope(ClaudeCredentials.scope); s.nextFetch = now.addingTimeInterval(3600)
            return s
        }
        if let exp = token.expiresAt, token.isExpired(at: now) {
            s.token = nil; s.error = s.tokenFromKeychain ? .loginExpired(exp) : .tokenExpired(exp)
            s.nextFetch = now.addingTimeInterval(600)
            return s
        }
        s.token = token
        s.keychainTokenExpires = s.tokenFromKeychain ? token.expiresAt : nil
        switch transport(UsageAPI.request(token: token.accessToken)) {
        case .failure(let e):
            s.error = .network((e as? URLError).map { "\($0.code.rawValue) " + $0.localizedDescription } ?? e.localizedDescription)
            s.nextFetch = now.addingTimeInterval(120)
        case .success(let (data, http)):
            switch http.statusCode {
            case 200:
                do {
                    s.reading = try UsageAPI.parse(data, at: now)
                    s.error = nil
                    s.nextFetch = now.addingTimeInterval(interval)
                } catch {
                    s.error = error as? UsageFetchError ?? .badPayload(error.localizedDescription)
                    s.nextFetch = now.addingTimeInterval(600)
                }
            case 429:
                let wait = (http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)).map { max(60, $0) } ?? 900
                s.nextFetch = now.addingTimeInterval(wait)
                s.error = .rateLimited(s.nextFetch)
            default:
                // A rejected token is dropped; the Keychain isn't read again until the next click.
                if http.statusCode == 401 || http.statusCode == 403 { s.token = nil; s.keychainTokenExpires = nil }
                s.error = .http(http.statusCode, Self.message(data))
                s.nextFetch = now.addingTimeInterval(300)
            }
        }
        return s
    }

    static func message(_ data: Data) -> String? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return ((o["error"] as? [String: Any])?["message"] as? String) ?? o["message"] as? String
    }
}

// MARK: - Combining sources for one account

/// Live readings for an account's CLI dirs, turned into forecaster input.
public struct AccountUsage {
    public var samples: [UsageSample]
    /// Exact reset times from the newest live reading.
    public var resets: [LimitKind: Date] = [:]
    public var source: String?
    /// Why each source failed, in order of preference; empty when one worked.
    public var failures: [String] = []

    /// `desktop`: the desktop app's samples (already filtered to the account's org). `live`: per member
    /// CLI dir, the usage API status and the statusline cache read. `history`: earlier live samples.
    public static func combine(desktop: [UsageSample], history: [UsageSample], org: String,
                               live: [(dir: CLIConfigDir, api: LiveUsageStore.Status?,
                                       statusline: Result<UsageReading, UsageFetchError>)],
                               now: Date = Date()) -> AccountUsage {
        var readings: [UsageReading] = []
        var apiErrors: [String] = [], lineErrors: [String] = []
        for l in live {
            if let r = l.api?.reading { readings.append(r) }
            if let e = l.api?.error { apiErrors.append(live.count > 1 ? "\(l.dir.shortName): \(e)" : "\(e)") }
            else if l.api?.reading == nil { apiErrors.append("not fetched yet") }
            switch l.statusline {
            case .success(let r): readings.append(r)
            case .failure(let e): lineErrors.append(live.count > 1 ? "\(l.dir.shortName): \(e)" : "\(e)")
            }
        }
        var samples = desktop + history
        for r in readings where !samples.contains(where: { abs($0.t.timeIntervalSince(r.at)) < 30 }) {
            samples.append(r.sample(org: org))
        }
        samples.sort { $0.t < $1.t }

        var out = AccountUsage(samples: samples)
        let newest = readings.max { $0.at < $1.at }
        if let n = newest {
            for k in [LimitKind.fiveHour, .weekly] {
                // The newest reading with this window's reset (the statusline cache has no weekly one).
                if let r = readings.filter({ $0.resetsAt(k) != nil }).max(by: { $0.at < $1.at })?.resetsAt(k) {
                    out.resets[k] = r
                }
            }
            let apiOK = readings.contains { $0.source == .api }
            out.source = n.source.rawValue + (!apiOK && !live.isEmpty && !apiErrors.isEmpty
                                                ? " (usage API: " + apiErrors.joined(separator: "; ") + ")" : "")
        } else if let d = desktop.last {
            out.source = "desktop app, \(UsageFetchError.ago(d.t, now)) ago"
        }
        if readings.isEmpty {
            if !live.isEmpty {
                out.failures.append("usage API: " + apiErrors.joined(separator: "; "))
                out.failures.append("statusline cache: " + lineErrors.joined(separator: "; "))
            }
            if desktop.isEmpty { out.failures.append(live.isEmpty ? "desktop app hasn't recorded usage" : "no desktop app samples") }
        }
        return out
    }
}

// MARK: - Saying where live usage comes from

extension LiveUsageStore.Status {
    /// True while an `.onRequest` dir waits for the user's click: never read, expired, denied or rejected.
    public func wantsClick(access: UsageAccess) -> Bool {
        guard access == .onRequest, token == nil else { return false }
        switch error {
        case .needsLogin?, .loginExpired?, .keychainDenied?, .tokenExpired?, .http(401, _)?, .http(403, _)?: return true
        default: return reading == nil && error == nil
        }
    }

    /// One or two plain sentences for Settings and the account card: where this dir's live usage comes from,
    /// and why. Says nothing technical that the user can't act on.
    public func explain(access: UsageAccess, now: Date = Date()) -> String {
        let fallback = "Until then the numbers come from the status line cache, the desktop app and transcripts."
        if access == .off {
            return "Off. Session Watch never reads Claude Code's login for this account; the numbers come from the "
                + "status line cache, the desktop app and transcripts."
        }
        if token != nil {
            let from = tokenFromKeychain
                ? "Claude Code's login, read from the Keychain on your click"
                    + (readFromKeychainAt.map { " at " + Fmt.time($0) } ?? "")
                : "Claude Code's .credentials.json (no Keychain)"
            let until = keychainTokenExpires.map { "; it works until \(Fmt.time($0)), then Session Watch stops and waits for your next click" } ?? ""
            let issue = error.map { " Last try: \($0)." } ?? ""
            return "Live from the usage API with " + from + until + "." + issue
        }
        switch error {
        case .keychainDenied?:
            return "You chose Deny, so Session Watch won't ask again until you click Read Claude Code login. " + fallback
        case .loginExpired(let d)?:
            return "The token read on your click expired at \(Fmt.time(d)). Click Read Claude Code login to read it "
                + "again (macOS asks for your password once). " + fallback
        case .http(let code, _)? where code == 401 || code == 403:
            return "The usage API rejected Claude Code's token (HTTP \(code)). Click Read Claude Code login to read "
                + "a fresh one. " + fallback
        case nil, .needsLogin?, .usageOff?:
            return "On request. Click Read Claude Code login: macOS asks for your password once, then the usage API "
                + "gives exact percentages until that token expires (a few hours). " + fallback
        case let e?:
            return "Usage API: \(e). " + fallback
        }
    }
}
