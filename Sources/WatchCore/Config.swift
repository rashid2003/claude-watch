import Foundation
import WatchProtocol

public enum Paths {
    public static var home: URL { FileManager.default.homeDirectoryForCurrentUser }
    public static var claudeHome: URL {
        if let dir = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: dir)
        }
        return home.appendingPathComponent(".claude")
    }
    public static var projects: URL { claudeHome.appendingPathComponent("projects") }
    /// Claude Code's registry of running sessions: `<pid>.json` per process.
    public static var sessionRegistry: URL { claudeHome.appendingPathComponent("sessions") }
    /// Claude Code's user settings (hooks live here).
    public static var claudeSettings: URL { claudeHome.appendingPathComponent("settings.json") }
    /// The CLI's global state, including the signed-in account (`oauthAccount`).
    public static var claudeGlobalConfig: URL {
        if let dir = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: dir).appendingPathComponent(".claude.json")
        }
        return home.appendingPathComponent(".claude.json")
    }
    public static var tasks: URL { claudeHome.appendingPathComponent("tasks") }
    public static var defaultProfile: URL { home.appendingPathComponent("Library/Application Support/Claude") }
    public static var profilesRoot: URL { home.appendingPathComponent("Claude-Profiles") }

    /// The data folder: `claude-watch`, or another one for a side-by-side build such as Session Watch Next
    /// (Info.plist `SWDataFolder`, or `CLAUDE_WATCH_DATA_FOLDER`, which the app passes on to the CLI).
    public static let dataFolder: String = ProcessInfo.processInfo.environment["CLAUDE_WATCH_DATA_FOLDER"]
        ?? (Bundle.main.object(forInfoDictionaryKey: "SWDataFolder") as? String) ?? "claude-watch"
    /// A build running next to the installed app: its own data, port and relay room. It leaves the retry
    /// engine, the keychain (CLI tokens, APNs key) and the login item to the installed app.
    public static var isSideBySide: Bool { dataFolder != "claude-watch" }

    public static var support: URL {
        let url = home.appendingPathComponent("Library/Application Support/\(dataFolder)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    public static var config: URL { support.appendingPathComponent("config.json") }
    public static var state: URL { support.appendingPathComponent("state.json") }
    public static var scanCache: URL { support.appendingPathComponent("scan-cache.json") }
    public static var retryLog: URL { support.appendingPathComponent("retry-log.jsonl") }
    /// Shared by every build, so only one of them runs the retry engine.
    public static var engineLock: URL { home.appendingPathComponent("Library/Application Support/claude-watch/engine.lock") }
    public static var devices: URL { support.appendingPathComponent("devices.json") }
    public static var remoteLog: URL { support.appendingPathComponent("remote-log.jsonl") }
    /// This Mac's relay room and keys (0600).
    public static var relayIdentity: URL { support.appendingPathComponent("relay.json") }
    public static var replyQueue: URL { support.appendingPathComponent("reply-queue.json") }
    /// Unsent composer text per chat (phone and desktop), 0600.
    public static var drafts: URL { support.appendingPathComponent("drafts.json") }
    /// "Continue at reset" requests from the phone or the Mac, 0600.
    /// Last good app manifest (+ `.etag`) and the announcements dismissed on this Mac.
    public static var manifestCache: URL { support.appendingPathComponent("manifest-cache.json") }
    public static var announcementsSeen: URL { support.appendingPathComponent("announcements-seen.json") }
    public static var continueSchedule: URL { support.appendingPathComponent("continue-schedule.json") }
    /// Files the phone attached to new chats, `<id>/<name>` (kept 7 days).
    public static var uploads: URL { support.appendingPathComponent("uploads") }
    /// Commands run from the phone in a terminal window: what ran, its output and exit status (`CommandRuns`).
    public static var commandRuns: URL { support.appendingPathComponent("commands") }
    /// Renames / archives / deletes of desktop chats waiting for their window to close, and recent finished ones.
    public static var chatEdits: URL { support.appendingPathComponent("chat-edits.json") }
    /// Desktop chats deleted from the phone with their window closed: record + transcripts, one folder each.
    public static var deletedChats: URL { support.appendingPathComponent("deleted-chats") }
    /// Unix socket for headless approval requests (paths are limited to 104 bytes).
    public static var bridgeSocket: String { support.appendingPathComponent("bridge.sock").path }
    /// The secret `claude-watch hook-event` sends to the bridge's `/v1/hook` (0600).
    public static var hookToken: URL { support.appendingPathComponent("hook-token") }
    /// Retry requests for the engine owner, one per line (see `RetryRequest`).
    public static var retryRequest: URL { support.appendingPathComponent("retry-request") }
    public static var logs: URL {
        let url = support.appendingPathComponent("logs")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

public struct ProfileConfig: Codable, Sendable, Equatable {
    public var name: String?
    public var hidden: Bool?
    public var retryMode: RetryMode?
    public init(name: String? = nil, hidden: Bool? = nil, retryMode: RetryMode? = nil) {
        self.name = name; self.hidden = hidden; self.retryMode = retryMode
    }
}

public struct SystemConfig: Codable, Sendable, Equatable {
    public var diskWarnGB: Double = 50
    public var diskCriticalGB: Double = 20
    public var auto = AutoActConfig()

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SystemConfig()
        diskWarnGB = try c.decodeIfPresent(Double.self, forKey: .diskWarnGB) ?? d.diskWarnGB
        diskCriticalGB = try c.decodeIfPresent(Double.self, forKey: .diskCriticalGB) ?? d.diskCriticalGB
        auto = try c.decodeIfPresent(AutoActConfig.self, forKey: .auto) ?? d.auto
    }
}

/// What Session Watch does on its own once the Mac has stayed critical for `afterSeconds`. Off by default.
public struct AutoActConfig: Codable, Sendable, Equatable {
    public var enabled = false
    public var afterSeconds = 120
    /// `AppUsage.id` (bundle path) or a process name (for loose processes, whose pids change).
    public var quitApps: [String] = []
    /// SIGKILL apps still running 30 s after the polite quit.
    public var forceIfStuck = false
    public var closeIdleClaude = false
    /// Cleaned only when disk is a critical signal. Never "trash".
    public var cleanTargets: [String] = []

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AutoActConfig()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        afterSeconds = try c.decodeIfPresent(Int.self, forKey: .afterSeconds) ?? d.afterSeconds
        quitApps = try c.decodeIfPresent([String].self, forKey: .quitApps) ?? d.quitApps
        forceIfStuck = try c.decodeIfPresent(Bool.self, forKey: .forceIfStuck) ?? d.forceIfStuck
        closeIdleClaude = try c.decodeIfPresent(Bool.self, forKey: .closeIdleClaude) ?? d.closeIdleClaude
        cleanTargets = (try c.decodeIfPresent([String].self, forKey: .cleanTargets) ?? d.cleanTargets).filter { $0 != "trash" }
    }

    public var summary: AutoActSummary {
        AutoActSummary(enabled: enabled, afterSeconds: afterSeconds, quitApps: quitApps,
                       closeIdleClaude: closeIdleClaude, cleanTargets: cleanTargets)
    }
}

public struct Config: Codable, Sendable, Equatable {
    public var pollSeconds: Double = 15
    /// Poll as soon as something changes (file events, Claude Code hooks, a closed terminal) instead of only every
    /// `pollSeconds`; the timer then runs every `max(pollSeconds, 30)` s as a backstop. Off: the timer alone.
    public var eventDriven: Bool = true
    public var defaultRetryMode: RetryMode = .ui
    public var retryMessage: String = "continue"
    public var retryDelaySeconds: Double = 60
    public var maxAttempts: Int = 3
    /// Chats that failed longer ago than this are not queued automatically.
    public var maxFailureAgeHours: Double = 12
    public var verifyTimeoutSeconds: Double = 240
    public var warnBeforeCapMinutes: Double = 30
    public var profiles: [String: ProfileConfig] = [:]
    /// Extra args for CLI-mode retries, e.g. ["--permission-mode", "acceptEdits"].
    /// Empty = mirror the session's own permission mode.
    public var cliExtraArgs: [String] = []
    /// Display names for org UUIDs, used in "move to" menus. Unknown orgs show their first 8 characters.
    public var orgNames: [String: String] = [:]
    /// iPhone remote (ClaudeRemote): listens on the Tailscale addresses and 127.0.0.1.
    public var bridgeEnabled: Bool = true
    public var bridgePort: Int = Paths.isSideBySide ? 7434 : 7433
    /// Prevent idle sleep while a phone is paired, so it can reach the Mac.
    public var keepAwakeWhenPaired: Bool = false
    public var keepAwakeOnlyOnAC: Bool = true
    /// Prevent idle sleep (the display may still sleep) while a phone is paired and a Claude chat is working or
    /// waiting on an answer, on battery too: sleeping would pause the chat and cut the phone off.
    public var keepAwakeWhileChatsRun: Bool = true
    /// Only accept phones signed into the same Tailscale account as this Mac (`tailscale whois`).
    public var requireTailnetOwner: Bool = true
    /// Also reachable through the Session Watch relay, so phones need no Tailscale. End-to-end encrypted.
    public var relayEnabled: Bool = true
    public var relayURL: String = Config.relayDefault
    public static let relayDefault = "wss://relay.swatch.lajward.dev"
    /// The relay's first address; a config that still holds it moves to `relayDefault`.
    public static let relayOld = "wss://relay.sessionwatch.lajward.co"
    /// Mac app appearance: the menu bar item and the Dock icon (at least one stays on).
    public var showInMenuBar: Bool = true
    public var showInDock: Bool = true
    /// System health: disk thresholds and the opt-in auto-act.
    public var system = SystemConfig()
    /// Accounts hidden from Session Watch (`AccountStatus.hideKey`). Their data is left alone.
    public var hiddenAccounts: [String] = []
    /// Where new terminal windows open ("Start in Terminal", run command); nil: iTerm2 when it's running, else Terminal.
    public var terminalApp: TerminalApp? = nil
    /// Let a paired iPhone open a terminal and run any command in it. Off by default: it is arbitrary command execution.
    public var remoteRunCommand: Bool = false
    /// The over-the-air manifest: minimum / latest app version and announcements (relay `GET /app/v1/manifest.json`).
    /// Empty: never checked.
    public var manifestURL: String = AppManifest.defaultURL
    /// Per CLI config dir (its profile id, e.g. `terminal:claude-2`): whether the usage API may use Claude Code's
    /// login. Missing: `.off`, so Session Watch never reads Claude Code's Keychain item unless asked to.
    public var usageAccess: [String: UsageAccess] = [:]

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Config()
        pollSeconds = try c.decodeIfPresent(Double.self, forKey: .pollSeconds) ?? d.pollSeconds
        eventDriven = try c.decodeIfPresent(Bool.self, forKey: .eventDriven) ?? d.eventDriven
        defaultRetryMode = try c.decodeIfPresent(RetryMode.self, forKey: .defaultRetryMode) ?? d.defaultRetryMode
        retryMessage = try c.decodeIfPresent(String.self, forKey: .retryMessage) ?? d.retryMessage
        retryDelaySeconds = try c.decodeIfPresent(Double.self, forKey: .retryDelaySeconds) ?? d.retryDelaySeconds
        maxAttempts = try c.decodeIfPresent(Int.self, forKey: .maxAttempts) ?? d.maxAttempts
        maxFailureAgeHours = try c.decodeIfPresent(Double.self, forKey: .maxFailureAgeHours) ?? d.maxFailureAgeHours
        verifyTimeoutSeconds = try c.decodeIfPresent(Double.self, forKey: .verifyTimeoutSeconds) ?? d.verifyTimeoutSeconds
        warnBeforeCapMinutes = try c.decodeIfPresent(Double.self, forKey: .warnBeforeCapMinutes) ?? d.warnBeforeCapMinutes
        profiles = try c.decodeIfPresent([String: ProfileConfig].self, forKey: .profiles) ?? [:]
        cliExtraArgs = try c.decodeIfPresent([String].self, forKey: .cliExtraArgs) ?? []
        orgNames = try c.decodeIfPresent([String: String].self, forKey: .orgNames) ?? [:]
        bridgeEnabled = try c.decodeIfPresent(Bool.self, forKey: .bridgeEnabled) ?? d.bridgeEnabled
        bridgePort = try c.decodeIfPresent(Int.self, forKey: .bridgePort) ?? d.bridgePort
        keepAwakeWhenPaired = try c.decodeIfPresent(Bool.self, forKey: .keepAwakeWhenPaired) ?? d.keepAwakeWhenPaired
        keepAwakeOnlyOnAC = try c.decodeIfPresent(Bool.self, forKey: .keepAwakeOnlyOnAC) ?? d.keepAwakeOnlyOnAC
        keepAwakeWhileChatsRun = try c.decodeIfPresent(Bool.self, forKey: .keepAwakeWhileChatsRun) ?? d.keepAwakeWhileChatsRun
        requireTailnetOwner = try c.decodeIfPresent(Bool.self, forKey: .requireTailnetOwner) ?? d.requireTailnetOwner
        relayEnabled = try c.decodeIfPresent(Bool.self, forKey: .relayEnabled) ?? d.relayEnabled
        relayURL = try c.decodeIfPresent(String.self, forKey: .relayURL) ?? d.relayURL
        if relayURL == Config.relayOld { relayURL = Config.relayDefault }
        showInMenuBar = try c.decodeIfPresent(Bool.self, forKey: .showInMenuBar) ?? d.showInMenuBar
        showInDock = try c.decodeIfPresent(Bool.self, forKey: .showInDock) ?? d.showInDock
        system = try c.decodeIfPresent(SystemConfig.self, forKey: .system) ?? d.system
        hiddenAccounts = try c.decodeIfPresent([String].self, forKey: .hiddenAccounts) ?? []
        terminalApp = try? c.decodeIfPresent(TerminalApp.self, forKey: .terminalApp)
        remoteRunCommand = try c.decodeIfPresent(Bool.self, forKey: .remoteRunCommand) ?? d.remoteRunCommand
        manifestURL = try c.decodeIfPresent(String.self, forKey: .manifestURL) ?? d.manifestURL
        usageAccess = (try? c.decodeIfPresent([String: UsageAccess].self, forKey: .usageAccess)) ?? [:]
    }

    public func usageAccess(for dirProfileId: String) -> UsageAccess { usageAccess[dirProfileId] ?? .off }

    /// Hides (or shows again) the account with this `hideKey`.
    public mutating func setAccount(_ key: String, hidden: Bool) {
        hiddenAccounts.removeAll { $0 == key }
        if hidden { hiddenAccounts.append(key) }
    }

    public func retryMode(for profileId: String) -> RetryMode {
        profiles[profileId]?.retryMode ?? defaultRetryMode
    }

    public static func load() -> Config {
        guard let data = try? Data(contentsOf: Paths.config),
              let cfg = try? JSONCoder.decoder.decode(Config.self, from: data) else {
            let cfg = Config()
            if !FileManager.default.fileExists(atPath: Paths.config.path) { try? cfg.save() }
            return cfg
        }
        return cfg
    }

    public func save() throws { try save(to: Paths.config) }

    /// Writes atomically (temp file + rename), so a reader never sees half a file.
    public func save(to url: URL) throws {
        try JSONCoder.pretty.encode(self).write(to: url, options: .atomic)
    }

    public static func load(from url: URL) -> Config? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONCoder.decoder.decode(Config.self, from: data)
    }
}

public enum JSONCoder {
    public static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }()
    public static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }()
    public static let pretty: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()
}
