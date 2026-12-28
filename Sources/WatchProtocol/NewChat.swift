import Foundation

// New chats from the phone: which accounts each mode offers, and what must hold before one can start. Shared, so the
// iPhone's sheet and the Mac's check on receipt agree on every reason.

/// The app a new terminal window opens in on the Mac.
public enum TerminalApp: String, Codable, Sendable, CaseIterable {
    case terminal, iterm2, tmux
    public var label: String {
        switch self { case .terminal: "Terminal"; case .iterm2: "iTerm2"; case .tmux: "tmux" }
    }
}

/// A `claude` CLI config dir on the Mac (`~/.claude`, `~/.claude-1`, …): one terminal-mode account choice.
public struct CLIDir: Codable, Hashable, Sendable, Identifiable {
    /// Its terminal profile id: "terminal" for the default dir, "terminal:claude-1" for `~/.claude-1`.
    public var id: String
    /// "Terminal", "Terminal (claude-1)".
    public var name: String
    /// The account it's signed into ("account/org", like `AccountStatus.accountUuid`); nil when signed out.
    public var accountUuid: String?
    public var email: String?
    public var signedIn: Bool { accountUuid != nil }

    public init(id: String, name: String, accountUuid: String? = nil, email: String? = nil) {
        self.id = id; self.name = name; self.accountUuid = accountUuid; self.email = email
    }
}

/// What the Mac can do for a new chat, sent in the snapshot (nil from Macs before it).
public struct NewChatSupport: Codable, Hashable, Sendable {
    /// The `claude` CLI was found on the Mac.
    public var cliFound: Bool
    /// Every CLI config dir, signed in or not.
    public var cliDirs: [CLIDir]
    /// Where "Start in Terminal" opens its window.
    public var terminalApp: TerminalApp
    /// The Mac lets the phone run any command in a new terminal (Mac Settings, off by default).
    public var runCommandAllowed: Bool
    /// The Mac takes attachments (`POST /v1/uploads`, `NewChatBody.attachments`) up to this many bytes a file. Nil
    /// from older Macs: phones show no attach button then.
    public var attachmentMaxBytes: Int?
    /// The Mac also takes attachments on replies to existing chats (`ReplyBody.attachments`), same limits. Nil from
    /// older Macs: phones show the attach button only on the new-chat sheet then.
    public var replyAttachments: Bool?
    /// "Run command" opens a terminal session: the shell stays open after the command, and the command may be empty
    /// (just the shell). Nil from older Macs, which run one command and end.
    public var shellSessions: Bool?
    /// The models and efforts a terminal chat can start with (`NewChatBody.model` / `.effort`). Nil from older Macs, which
    /// would ignore a pick: phones show no picker then.
    public var models: [ModelOption]?
    public var efforts: [String]?

    public init(cliFound: Bool, cliDirs: [CLIDir], terminalApp: TerminalApp = .terminal, runCommandAllowed: Bool = false,
                attachmentMaxBytes: Int? = nil, replyAttachments: Bool? = nil, shellSessions: Bool? = nil,
                models: [ModelOption]? = nil, efforts: [String]? = nil) {
        self.cliFound = cliFound; self.cliDirs = cliDirs; self.terminalApp = terminalApp
        self.runCommandAllowed = runCommandAllowed; self.attachmentMaxBytes = attachmentMaxBytes
        self.replyAttachments = replyAttachments; self.shellSessions = shellSessions
        self.models = models; self.efforts = efforts
    }
}

/// Files and photos attached to a new chat. The phone uploads each one first (`POST /v1/uploads`, the raw bytes, the
/// name in `Header.filename`), then names their ids in `NewChatBody.attachments`. The Mac keeps the user's prompt as
/// written and lists the files' paths under it, so Claude reads them (Claude Code reads images and documents by path).
public enum NewChatAttachments {
    /// Per file. The relay carries any size (the pipe seals 64 KB frames, well under its 1 MB frame cap), but the Mac
    /// holds the whole request in memory and a phone on cellular should be done in about a minute.
    public static let maxBytes = 20 << 20
    /// Per chat.
    public static let maxCount = 10

    public enum Header {
        /// The file's name, percent-encoded (headers are ASCII). Required: the Mac refuses an upload without one.
        public static let filename = "X-Session-Watch-Filename"
    }

    /// The line above the list of paths.
    public static let heading = "Attached files (read them from these paths):"

    /// The prompt the chat starts with: `text` as written, then a blank line and one "- <path>" line per file. With no
    /// text, just the list; with no files, `text` unchanged.
    public static func prompt(_ text: String, files: [String]) -> String {
        guard !files.isEmpty else { return text }
        let list = ([heading] + files.map { "- " + $0 }).joined(separator: "\n")
        var body = text
        while let last = body.last, last.isWhitespace { body.removeLast() }
        return body.isEmpty ? list : body + "\n\n" + list
    }
}

/// `POST /v1/terminal/run`: open a terminal session in a new window in `cwd`, running `command` first (empty: just the
/// shell, on Macs with `NewChatSupport.shellSessions`). Mac Settings must allow it.
public struct RunCommandBody: Codable, Sendable {
    public var requestId: String
    public var cwd: String
    public var command: String
    public init(requestId: String = UUID().uuidString, cwd: String, command: String) {
        self.requestId = requestId; self.cwd = cwd; self.command = command
    }
}

/// One entry of the new-chat account picker.
public struct NewChatChoice: Hashable, Sendable, Identifiable {
    /// The profile the chat starts under: an account's desktop profile, or a CLI dir's terminal profile.
    public var id: String
    public var name: String
    /// The account it belongs to, when the Mac lists one (limits, running state).
    public var account: AccountStatus?
    /// Terminal mode: the CLI dir.
    public var cliDir: CLIDir?

    public init(id: String, name: String, account: AccountStatus? = nil, cliDir: CLIDir? = nil) {
        self.id = id; self.name = name; self.account = account; self.cliDir = cliDir
    }

    /// Accounts the picker offers for a mode, in `ProfileOrder`. Desktop: accounts with a Claude app window.
    /// Terminal: the Mac's CLI config dirs (from older Macs, the terminal profiles of the listed accounts).
    public static func list(_ target: NewChatTarget, snapshot: Snapshot?, now: Date = Date()) -> [NewChatChoice] {
        guard let snapshot else { return [] }
        let accounts = ProfileOrder.sorted(snapshot.accounts, now: now)
        switch target {
        case .desktop:
            return accounts.filter { !$0.profile.isTerminal }.map { NewChatChoice(id: $0.id, name: $0.profile.name, account: $0) }
        case .terminal:
            func owner(_ d: CLIDir) -> AccountStatus? {
                accounts.first { $0.memberProfileIds.contains(d.id) || $0.id == d.id }
                    ?? d.accountUuid.flatMap { u in accounts.first { $0.accountUuid == u } }
            }
            if let dirs = snapshot.newChat?.cliDirs {
                let rank = Dictionary(accounts.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { a, _ in a })
                return dirs.enumerated()
                    .map { (i: $0.offset, c: NewChatChoice(id: $0.element.id, name: $0.element.name, account: owner($0.element), cliDir: $0.element)) }
                    .sorted { x, y in
                        let rx = x.c.account.flatMap { rank[$0.id] } ?? Int.max, ry = y.c.account.flatMap { rank[$0.id] } ?? Int.max
                        return rx != ry ? rx < ry : x.i < y.i
                    }
                    .map(\.c)
            }
            return accounts.flatMap { a in
                ([a.id] + a.memberProfileIds).filter(Profile.isTerminalId).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
                    .map { NewChatChoice(id: $0, name: terminalName($0), account: a) }
            }
        }
    }

    /// "Terminal" for the default dir, "Terminal (claude-1)" for the others: what the Mac names them.
    public static func terminalName(_ id: String) -> String {
        let id = MacScope.raw(id)
        return id == Profile.terminalId ? "Terminal" : "Terminal (\(id.dropFirst(Profile.terminalId.count + 1)))"
    }
}

/// What must hold before a new chat can start. The phone shows the reasons inline and keeps Start disabled while
/// anything blocks; the Mac runs the same check on receipt.
public enum NewChatPreflight {
    public static let promptLimit = 14_000
    /// From here on the account gets a "close to its limit" warning.
    public static let nearLimit: Double = 90

    public enum Code: String, Sendable, Equatable {
        case offline, noAccount, notSignedIn, accountUnknown, limited, nearLimit, appClosed, cliMissing,
             noFolder, folderMissing, folderUntrusted, noPrompt, promptTooLong, macTooOld
    }

    public struct Issue: Hashable, Sendable {
        public var code: Code
        public var message: String
        public init(_ code: Code, _ message: String) { self.code = code; self.message = message }
    }

    public struct Result: Equatable, Sendable {
        public var blocking: [Issue] = []
        public var warnings: [Issue] = []
        public var canStart: Bool { blocking.isEmpty }
        public init(blocking: [Issue] = [], warnings: [Issue] = []) { self.blocking = blocking; self.warnings = warnings }
    }

    /// What is known about the folder: nothing yet (being checked, or the Mac can't say), or what the Mac said.
    public enum Folder: Equatable, Sendable { case unknown, missing, untrusted, trusted }

    public struct Input: Sendable {
        public var target: NewChatTarget
        /// Terminal mode: open a visible terminal window instead of a background run.
        public var openWindow: Bool
        public var connected: Bool
        public var choice: NewChatChoice?
        public var support: NewChatSupport?
        public var folder: String
        public var folderStatus: Folder
        public var prompt: String
        public var now: Date

        public init(target: NewChatTarget, openWindow: Bool = false, connected: Bool, choice: NewChatChoice?,
                    support: NewChatSupport?, folder: String, folderStatus: Folder, prompt: String, now: Date = Date()) {
            self.target = target; self.openWindow = openWindow; self.connected = connected; self.choice = choice
            self.support = support; self.folder = folder; self.folderStatus = folderStatus; self.prompt = prompt; self.now = now
        }
    }

    public static func check(_ i: Input) -> Result {
        var r = Result()
        func block(_ c: Code, _ m: String) { r.blocking.append(Issue(c, m)) }
        func warn(_ c: Code, _ m: String) { r.warnings.append(Issue(c, m)) }
        let window = i.target == .terminal && i.openWindow

        if !i.connected { block(.offline, "Your Mac isn't reachable") }

        if let c = i.choice {
            let name = c.name
            if i.target == .terminal {
                if let d = c.cliDir, !d.signedIn {
                    block(.notSignedIn, "\(name) isn't signed in. On the Mac run claude there and /login")
                }
                if i.support?.cliFound == false { block(.cliMissing, "The claude CLI wasn't found on the Mac") }
            } else if let a = c.account {
                if a.accountUuid == nil { warn(.accountUnknown, "Can't tell which account \(name) is signed into") }
                if a.pid == nil { warn(.appClosed, "The \(name) Claude app isn't open · it will be started") }
            }
            if let a = c.account { limits(a, name: name, now: i.now, block: block, warn: warn) }
        } else {
            block(.noAccount, "Pick an account")
        }

        if window && i.support == nil { block(.macTooOld, "Update Session Watch on the Mac to open a terminal from here") }

        if i.folder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            block(.noFolder, "Pick a folder")
        } else {
            switch i.folderStatus {
            case .missing: block(.folderMissing, "No such folder on the Mac")
            case .untrusted: warn(.folderUntrusted, window ? "Not trusted yet · claude will ask in the terminal"
                                                           : "Not trusted yet · starting will trust it")
            case .unknown, .trusted: break
            }
        }

        let prompt = i.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if prompt.isEmpty && !window { block(.noPrompt, "Write a prompt") }
        if prompt.count > promptLimit { block(.promptTooLong, "The prompt is longer than \(promptLimit) characters") }
        return r
    }

    private static func limits(_ a: AccountStatus, name: String, now: Date,
                               block: (Code, String) -> Void, warn: (Code, String) -> Void) {
        let five = a.fiveHour.percent ?? 0, week = a.weekly.percent ?? 0
        if a.state == .limited || five >= 100 || week >= 100 {
            let weekly = a.limitKind == .weekly || (a.limitKind == nil && week >= 100)
            let until = a.limitedUntil ?? (weekly ? a.weekly.resetsAt : a.fiveHour.resetsAt)
            let when = until.map { " · resets in " + span($0.timeIntervalSince(now)) } ?? ""
            block(.limited, "\(name) is at its \(weekly ? "weekly" : "5-hour") limit\(when)")
        } else if max(five, week) >= nearLimit {
            let weekly = week > five
            warn(.nearLimit, "\(name) is at \(Int(max(five, week).rounded()))% of its \(weekly ? "weekly" : "5-hour") limit")
        }
    }

    /// "45m", "2h 5m", "3d 4h".
    static func span(_ seconds: TimeInterval) -> String {
        let m = max(1, Int((seconds / 60).rounded(.up)))
        if m < 60 { return "\(m)m" }
        if m < 24 * 60 { return m % 60 == 0 ? "\(m / 60)h" : "\(m / 60)h \(m % 60)m" }
        let h = m / 60
        return h % 24 == 0 ? "\(h / 24)d" : "\(h / 24)d \(h % 24)h"
    }
}
