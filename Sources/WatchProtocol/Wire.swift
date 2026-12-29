import Foundation

// Everything the bridge and the iPhone app exchange. JSON, dates as seconds since 1970.

public enum WireCoder {
    public static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        e.outputFormatting = [.sortedKeys]
        return e
    }()
    public static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }()
}

// MARK: - Chat content

public struct ChatMessage: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case user, assistant, tool, error }
    public var id: String            // transcript entry uuid (+ ":n" for each content block)
    public var kind: Kind
    public var at: Date
    public var text: String          // markdown for user/assistant, a one-liner for tools
    public var toolName: String?     // "Bash", "Edit", ...
    public var toolOK: Bool?         // from the matching tool_result; nil while it runs
    public var toolUseId: String?
    /// The file a file tool worked on, or one opened in a terminal session: its path on the Mac. Nil from older Macs.
    public var path: String?

    public init(id: String, kind: Kind, at: Date, text: String, toolName: String? = nil,
                toolOK: Bool? = nil, toolUseId: String? = nil, path: String? = nil) {
        self.id = id; self.kind = kind; self.at = at; self.text = text
        self.toolName = toolName; self.toolOK = toolOK; self.toolUseId = toolUseId; self.path = path
    }
}

public struct MessagesPage: Codable, Sendable {
    public var messages: [ChatMessage]
    /// Index cursor for the previous page (index of the first message here), nil at the start of the chat
    /// or when the page carries `cursor` instead.
    public var before: Int?
    /// Opaque cursor for the previous page (pass it back as `cursor`), from Macs that read transcripts from
    /// their end; nil at the start of the chat, and from older Macs (use `before`).
    public var cursor: String?
    public init(messages: [ChatMessage], before: Int?, cursor: String? = nil) {
        self.messages = messages; self.before = before; self.cursor = cursor
    }

    /// Where the previous page starts, whichever kind of cursor this page has.
    public var older: OlderCursor? { OlderCursor(cursor: cursor, before: before) }
}

/// How to ask for the page before the messages you have: an opaque cursor (Macs that read transcripts
/// from their end) or a message index (older Macs, and the only kind older phones know).
public enum OlderCursor: Hashable, Sendable {
    case token(String)
    case index(Int)

    /// The cursor when there is one, else the index; nil when neither (the start of the chat).
    public init?(cursor: String?, before: Int?) {
        if let cursor { self = .token(cursor) } else if let before { self = .index(before) } else { return nil }
    }
}

// MARK: - Prompts

public enum PromptDecision: String, Codable, Sendable, CaseIterable { case allow, deny, allowAlways }

/// One of the questions an `AskUserQuestion` prompt asks, with the options Claude offers.
public struct PromptQuestion: Codable, Hashable, Sendable {
    public struct Option: Codable, Hashable, Sendable {
        public var label: String
        public var description: String?
        public init(label: String, description: String? = nil) { self.label = label; self.description = description }
    }
    public var question: String
    public var header: String?
    public var options: [Option]
    public var multiSelect: Bool

    public init(question: String, header: String? = nil, options: [Option], multiSelect: Bool = false) {
        self.question = question; self.header = header; self.options = options; self.multiSelect = multiSelect
    }

    /// The questions of an `AskUserQuestion` tool input (`{"questions":[{question, header, options, multiSelect}]}`).
    public static func parse(_ input: [String: Any]) -> [PromptQuestion]? {
        guard let raw = input["questions"] as? [[String: Any]] else { return nil }
        let qs = raw.compactMap { q -> PromptQuestion? in
            guard let text = q["question"] as? String else { return nil }
            let opts = (q["options"] as? [[String: Any]] ?? []).compactMap { o -> Option? in
                (o["label"] as? String).map { Option(label: $0, description: o["description"] as? String) }
            }
            return PromptQuestion(question: text, header: q["header"] as? String, options: opts,
                                  multiSelect: q["multiSelect"] as? Bool ?? false)
        }
        return qs.isEmpty ? nil : qs
    }
}

public struct PendingPrompt: Codable, Hashable, Sendable, Identifiable {
    public enum Source: String, Codable, Sendable { case desktop, headless }
    public enum Kind: String, Codable, Sendable {
        case permission   // a tool waiting for Allow / Deny
        case question     // AskUserQuestion (pick options) / ExitPlanMode (approve the plan or keep planning)
    }
    public var id: String
    public var chatId: String
    public var profileId: String
    public var chatTitle: String
    public var toolName: String
    public var summary: String       // "swift build", "Edit Sources/App.swift"
    public var detail: String?       // full command / path, at most 4 KB
    public var source: Source
    public var kind: Kind
    public var at: Date
    public var canAllowAlways: Bool
    /// Shown for information only: it can't be answered from the phone. Permissions: nil (older
    /// Macs) means answerable. Questions: only `false` means answerable (older Macs never set it, and
    /// they could only answer questions on the Mac).
    public var viewOnly: Bool? = nil
    /// An `AskUserQuestion` prompt's questions and options. Nil for other prompts and from older Macs.
    public var questions: [PromptQuestion]? = nil
    /// Why the phone can't answer it, in a sentence the phone shows as is ("This chat started before …").
    /// Nil when it can, and from older Macs.
    public var viewOnlyReason: String? = nil
    /// The sub-agent asking ("Explore: Map the parser"), when the prompt comes from inside one rather than from
    /// the chat itself. Nil for the chat's own prompts, and from older Macs.
    public var agent: String? = nil

    public init(id: String, chatId: String, profileId: String, chatTitle: String, toolName: String,
                summary: String, detail: String? = nil, source: Source, kind: Kind = .permission,
                at: Date, canAllowAlways: Bool = false, viewOnly: Bool? = nil, questions: [PromptQuestion]? = nil,
                viewOnlyReason: String? = nil) {
        self.id = id; self.chatId = chatId; self.profileId = profileId; self.chatTitle = chatTitle
        self.toolName = toolName; self.summary = summary; self.detail = detail; self.source = source
        self.kind = kind; self.at = at; self.canAllowAlways = canAllowAlways; self.viewOnly = viewOnly
        self.questions = questions; self.viewOnlyReason = viewOnlyReason
    }

    /// Whether the phone can answer it.
    public var isAnswerable: Bool { kind == .permission ? viewOnly != true : viewOnly == false }
    /// An `ExitPlanMode` prompt: allow approves the plan, deny keeps Claude planning.
    public var isPlan: Bool { toolName == "ExitPlanMode" }

    /// Most options a lock-screen answer offers (a notification shows at most four buttons).
    public static let maxQuickOptions = 4

    /// One answerable single-select question with 1–4 options: the only kind of question the Lock Screen
    /// (notification actions, Live Activity buttons) can answer with one tap. The answer is keyed by the
    /// question's text, so very long ones (over 1,000 bytes) are left to the app, and so are options over
    /// 150 bytes (a push carries them whole and stays under APNs' 4 KB).
    public var singleChoice: (question: String, options: [String])? {
        guard kind == .question, !isPlan, isAnswerable, let qs = questions, qs.count == 1, let q = qs.first,
              !q.multiSelect, (1...Self.maxQuickOptions).contains(q.options.count), q.question.utf8.count <= 1000,
              q.options.allSatisfy({ $0.label.utf8.count <= 150 })
        else { return nil }
        return (q.question, q.options.map(\.label))
    }
}

/// The sentences a Mac sends in `PendingPrompt.viewOnlyReason`.
public enum ViewOnlyReason {
    /// A terminal chat whose `claude` process isn't running, or not interactively.
    public static let terminalClosed = "Session Watch can't find this chat's terminal. Answer it on the Mac."
    /// Several questions, or one that takes several answers, in a terminal chat without the prompt hook's copy.
    public static let terminalKeys = "A terminal takes only one single-choice question by key. Answer this one on the Mac."
    /// A plan in a terminal chat without the prompt hook's copy.
    public static let terminalPlan = "A terminal plan can only be approved from the phone through Session Watch's prompt hook. Answer this one on the Mac."
    /// A desktop question whose options couldn't be read.
    public static let unreadQuestion = "Session Watch couldn't read this question's options. Answer it on the Mac."
    /// The prompt hook asked, but no phone could be reached then.
    public static let noPhone = "No phone was connected when Claude asked, so the terminal kept it. Answer it on the Mac."
    /// The prompt hook asked and waited, but nobody answered on the phone in time.
    public static let timedOut = "Nobody answered on the phone in time, so the terminal took it back. Answer it on the Mac."
    /// The prompt hook isn't in the chat's Claude Code settings.
    public static let hookOff = "Answering terminal prompts from iPhone is off. Turn it on in Session Watch's settings on the Mac."
    /// The prompt hook is set up but never asked: Claude Code reads hooks when a chat starts.
    public static let beforeHook = "This chat started before Session Watch's prompt hook was set up. Restart it (claude --resume) to answer from the phone."
}

/// A push's `aps.category`: picks the action buttons the phone shows on the notification.
public enum PushCategory {
    public static let prompt = "PROMPT"                      // Allow / Deny
    public static let promptAlways = "PROMPT_ALWAYS"         // Allow / Always / Deny
    /// Shell commands: with the app lock on, the phone offers no Always Allow for these.
    public static let promptShell = "PROMPT_SHELL"
    public static let promptShellAlways = "PROMPT_SHELL_ALWAYS"
    /// An `ExitPlanMode` prompt: Approve / Keep planning.
    public static let plan = "PROMPT_PLAN"
    /// A single-choice question (`PendingPrompt.singleChoice`): the phone's notification service swaps in a
    /// category with one button per option; on its own it shows Open.
    public static let choice = "PROMPT_CHOICE"
    /// What the phone can't answer from the Lock Screen (view-only prompts, multi-select or typed questions): Open.
    public static let promptOpen = "PROMPT_OPEN"
    public static let chat = "CHAT"
    public static let account = "ACCOUNT"
    public static let system = "SYSTEM"

    public static var prompts: [String] { [prompt, promptAlways, promptShell, promptShellAlways, plan, choice, promptOpen] }

    public static func of(_ p: PendingPrompt) -> String {
        guard p.isAnswerable else { return promptOpen }
        if p.kind == .question {
            if p.isPlan { return plan }
            return p.singleChoice != nil ? choice : promptOpen
        }
        switch (p.toolName == "Bash", p.canAllowAlways) {
        case (false, false): return prompt
        case (false, true): return promptAlways
        case (true, false): return promptShell
        case (true, true): return promptShellAlways
        }
    }
}

// MARK: - Commands and jobs

public enum JobStatus: String, Codable, Sendable {
    case accepted, running, done, failed, blocked
    public var isFinal: Bool { self == .done || self == .failed || self == .blocked }
}

public struct Job: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var requestId: String
    public var command: String       // "reply", "prompt", "stop", ...
    public var target: String?       // chat / item / profile id
    public var status: JobStatus
    public var reason: String?
    public var at: Date

    public init(id: String, requestId: String, command: String, target: String?, status: JobStatus,
                reason: String? = nil, at: Date) {
        self.id = id; self.requestId = requestId; self.command = command; self.target = target
        self.status = status; self.reason = reason; self.at = at
    }
}

/// Body of commands that need nothing but an idempotency key (stop, retry, cancel, undo, restart).
public struct PlainCommand: Codable, Sendable {
    public var requestId: String
    public init(requestId: String = UUID().uuidString) { self.requestId = requestId }
}

public struct ReplyBody: Codable, Sendable {
    public var requestId: String
    public var text: String
    /// Upload ids (`POST /v1/uploads`) of files sent with the message: the Mac lists their paths under `text`
    /// (`NewChatAttachments.prompt`), which may then be empty. Phones send it only to Macs whose `NewChatSupport`
    /// has `replyAttachments`; older Macs would drop it.
    public var attachments: [String]?
    public init(requestId: String = UUID().uuidString, text: String, attachments: [String]? = nil) {
        self.requestId = requestId; self.text = text; self.attachments = attachments
    }
}

public struct PromptAnswerBody: Codable, Sendable {
    public var requestId: String
    public var promptId: String
    public var decision: PromptDecision
    /// An `AskUserQuestion` answer (decision `allow`): question text → the chosen label, several
    /// labels joined with ", ", or the user's own text. Older Macs ignore it.
    public var answers: [String: String]?
    public init(requestId: String = UUID().uuidString, promptId: String, decision: PromptDecision,
                answers: [String: String]? = nil) {
        self.requestId = requestId; self.promptId = promptId; self.decision = decision; self.answers = answers
    }
}

public enum NewChatTarget: String, Codable, Sendable { case desktop, terminal }

public struct NewChatBody: Codable, Sendable {
    public var requestId: String
    public var profileId: String
    public var cwd: String
    public var prompt: String
    /// The phone confirmed trusting a folder Claude Code hasn't been trusted in yet. Without it the Mac
    /// refuses an untrusted folder; with it, it accepts the desktop's "Trust this workspace?" prompt.
    public var trust: Bool?
    /// Where the chat starts: the account's desktop window, or a background `claude` run (a terminal chat).
    /// Absent from older phones, which mean the desktop.
    public var target: NewChatTarget?
    /// Terminal target: open a new terminal window on the Mac running `claude` (the prompt may be empty) instead of
    /// a background run. Phones send it only to Macs that list `Snapshot.newChat`; older Macs ignore it.
    public var openWindow: Bool?
    /// Upload ids (`POST /v1/uploads`) of files to start the chat with: the Mac lists their paths under the prompt
    /// (`NewChatAttachments`). Phones send it only to Macs whose `NewChatSupport` has `attachmentMaxBytes`.
    public var attachments: [String]?
    /// Terminal target: the model and effort to start with; nil for the account's default. Only for Macs whose
    /// `NewChatSupport` lists `models`.
    public var model: String?
    public var effort: String?
    public init(requestId: String = UUID().uuidString, profileId: String, cwd: String, prompt: String, trust: Bool? = nil,
                target: NewChatTarget? = nil, openWindow: Bool? = nil, attachments: [String]? = nil, choice: ModelChoice? = nil) {
        model = choice?.model; effort = choice?.effort
        self.requestId = requestId; self.profileId = profileId; self.cwd = cwd; self.prompt = prompt; self.trust = trust
        self.target = target; self.openWindow = openWindow; self.attachments = attachments
    }
}

/// `POST /v1/uploads` answer (201): the id to name in `NewChatBody.attachments`, and the name and size the Mac kept.
public struct UploadResponse: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var size: Int
    public init(id: String, name: String, size: Int) { self.id = id; self.name = name; self.size = size }
}

public struct ModeBody: Codable, Sendable {
    public var requestId: String
    public var mode: RetryMode
    public init(requestId: String = UUID().uuidString, mode: RetryMode) { self.requestId = requestId; self.mode = mode }
}

/// Hide an account from Session Watch (or show it again). `key` is `AccountStatus.hideKey` / `HiddenAccount.id`.
public struct AccountVisibilityBody: Codable, Sendable {
    public var requestId: String
    public var key: String
    public var hidden: Bool
    public init(requestId: String = UUID().uuidString, key: String, hidden: Bool) {
        self.requestId = requestId; self.key = key; self.hidden = hidden
    }
}

public struct MoveBody: Codable, Sendable {
    public var requestId: String
    public var sessionId: String
    public var toLocationId: String  // ChatLocation.id
    public init(requestId: String = UUID().uuidString, sessionId: String, toLocationId: String) {
        self.requestId = requestId; self.sessionId = sessionId; self.toLocationId = toLocationId
    }
}

public struct Accepted: Codable, Sendable {
    public var job: Job
    public init(job: Job) { self.job = job }
}

public struct WireError: Codable, Sendable, Error {
    public var error: String
    public init(_ error: String) { self.error = error }
}

// MARK: - Devices and pairing

/// Push event kinds a device can switch on or off.
public enum NotifyEvent: String, Codable, Sendable, CaseIterable {
    case prompt, finished, failed, account, system
}

/// How a device wants its pushes, kept next to the kinds in `DeviceRegistration.notify` and `BridgeStatus.notify`.
/// A Mac that knows them names them all in its status; an older one doesn't, so the phone doesn't offer them.
public enum NotifyOption: String, Sendable, CaseIterable {
    /// Finished and failed only for chats used from a phone in the last day.
    case mineOnly
    /// Finished and failed only while nobody uses the Mac.
    case awayOnly
    case sound
    /// When the device never chose.
    public var standard: Bool { self == .sound }
}

public struct DeviceRegistration: Codable, Sendable {
    public var apnsToken: String?
    public var environment: String?          // "sandbox" | "production"
    public var notify: [String: Bool]?
    /// Live Activity. An empty token clears it.
    public var liveActivity: Bool?
    public var activityToken: String?
    public var activityStartToken: String?
    /// Seals this iPhone's pushes (`PushSeal`); sent to the Mac like the bearer token, never to the relay.
    public var pushKey: String?
    public init(apnsToken: String? = nil, environment: String? = nil, notify: [String: Bool]? = nil,
                liveActivity: Bool? = nil, activityToken: String? = nil, activityStartToken: String? = nil) {
        self.apnsToken = apnsToken; self.environment = environment; self.notify = notify
        self.liveActivity = liveActivity; self.activityToken = activityToken; self.activityStartToken = activityStartToken
    }
}

/// What the QR code on the Mac contains.
public struct PairingPayload: Codable, Sendable, Equatable {
    public var v: Int
    public var macName: String
    public var hosts: [String]      // MagicDNS name first, then tailnet IPs
    public var port: Int
    public var code: String
    /// v2: set when the Mac also listens through the relay.
    public var relay: RelayInfo?
    /// The Mac's stable id (`BridgeStatus.macId`), so a phone can tell it already knows this Mac. Nil from older Macs.
    public var macId: String?
    public init(macName: String, hosts: [String], port: Int, code: String, relay: RelayInfo? = nil, macId: String? = nil) {
        self.v = relay == nil ? 1 : 2
        self.macName = macName; self.hosts = hosts; self.port = port; self.code = code; self.relay = relay
        self.macId = macId
    }
}

public struct PairRequest: Codable, Sendable {
    public var code: String
    public var deviceName: String
    public init(code: String, deviceName: String) { self.code = code; self.deviceName = deviceName }
}

public struct PairResponse: Codable, Sendable {
    public var token: String
    public var deviceId: String
    public var macName: String
    /// The Mac's stable id; nil from older Macs.
    public var macId: String?
    public init(token: String, deviceId: String, macName: String, macId: String? = nil) {
        self.token = token; self.deviceId = deviceId; self.macName = macName; self.macId = macId
    }
}

public struct BridgeStatus: Codable, Sendable {
    public var macName: String
    public var version: String
    public var warnings: [String]
    public var pushConfigured: Bool
    public var deviceId: String?
    public var notify: [String: Bool]
    /// The relay room and key, so a phone paired before the relay (QR v1) can pick them up.
    public var relay: RelayInfo?
    /// The Mac's `WireProtocol.current`. Nil from Macs before versions were sent (protocol 1).
    public var protocolVersion: Int?
    /// The Mac's stable id: a phone paired with several Macs tells them apart by it (and replaces a pairing when
    /// the same Mac is paired again). Nil from older Macs.
    public var macId: String?
    public init(macName: String, version: String, warnings: [String], pushConfigured: Bool,
                deviceId: String? = nil, notify: [String: Bool] = [:], relay: RelayInfo? = nil,
                protocolVersion: Int? = WireProtocol.current, macId: String? = nil) {
        self.macName = macName; self.version = version; self.warnings = warnings
        self.pushConfigured = pushConfigured; self.deviceId = deviceId; self.notify = notify; self.relay = relay
        self.protocolVersion = protocolVersion; self.macId = macId
    }

    /// Which side should be updated, from this phone's point of view (`phoneProtocol` is its own number).
    public func hint(phoneProtocol: Int = WireProtocol.current) -> WireProtocol.Hint? {
        WireProtocol.hint(phone: phoneProtocol, mac: protocolVersion)
    }
}

public struct FolderSuggestion: Codable, Hashable, Sendable, Identifiable {
    public var cwd: String
    public var lastUsedAt: Date
    /// Claude Code trusts this folder (nil from Macs that don't say).
    public var trusted: Bool?
    public var id: String { cwd }
    public init(cwd: String, lastUsedAt: Date, trusted: Bool? = nil) {
        self.cwd = cwd; self.lastUsedAt = lastUsedAt; self.trusted = trusted
    }
}

/// `GET /v1/folders/check?path=`: whether a typed folder can take a new chat.
public struct FolderCheck: Codable, Hashable, Sendable {
    public var path: String
    public var exists: Bool
    public var trusted: Bool
    public init(path: String, exists: Bool, trusted: Bool) { self.path = path; self.exists = exists; self.trusted = trusted }
}

// MARK: - WebSocket

public struct WSClientMessage: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case subscribe, unsubscribe, ping, watchSystem, unwatchSystem }
    public var type: Kind
    public var chatId: String?
    /// On `subscribe`: the phone pages with opaque cursors, so the Mac may send the newest messages with a
    /// `cursor` instead of an index (`before`), which needs only the end of the transcript. Older phones leave it out.
    public var cursors: Bool?
    public init(type: Kind, chatId: String? = nil, cursors: Bool? = nil) {
        self.type = type; self.chatId = chatId; self.cursors = cursors
    }
}

public enum WSServerMessage: Sendable {
    case snapshot(Snapshot)
    /// New or updated messages of the subscribed chat (upsert by id). `reset` = replace what you have
    /// (the first batch after subscribing); `cursor` (phones that subscribed with `cursors`) or `before`
    /// is then the cursor for older pages, as in `MessagesPage`.
    case messages(chatId: String, messages: [ChatMessage], reset: Bool, before: Int?, cursor: String?)
    /// What the subscribed chat is doing (full detail), sent after subscribing and whenever it changes.
    /// Phones that don't know it skip it.
    case work(chatId: String, work: LiveWork)
    case job(Job)
    /// The Mac's resources, every 5 s while the phone watches (`watchSystem`). The first one after
    /// `watchSystem` carries the full history, later ones only the newest point.
    case system(SystemHealth)
    case pong
}

extension WSServerMessage: Codable {
    enum CodingKeys: String, CodingKey { case type, snapshot, chatId, messages, reset, before, cursor, work, job, system }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "snapshot": self = .snapshot(try c.decode(Snapshot.self, forKey: .snapshot))
        case "messages":
            self = .messages(chatId: try c.decode(String.self, forKey: .chatId),
                             messages: try c.decode([ChatMessage].self, forKey: .messages),
                             reset: try c.decodeIfPresent(Bool.self, forKey: .reset) ?? false,
                             before: try c.decodeIfPresent(Int.self, forKey: .before),
                             cursor: try c.decodeIfPresent(String.self, forKey: .cursor))
        case "work": self = .work(chatId: try c.decode(String.self, forKey: .chatId), work: try c.decode(LiveWork.self, forKey: .work))
        case "job": self = .job(try c.decode(Job.self, forKey: .job))
        case "system": self = .system(try c.decode(SystemHealth.self, forKey: .system))
        case "pong": self = .pong
        case let t: throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "unknown type \(t)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .snapshot(let s): try c.encode("snapshot", forKey: .type); try c.encode(s, forKey: .snapshot)
        case .messages(let id, let m, let reset, let before, let cursor):
            try c.encode("messages", forKey: .type); try c.encode(id, forKey: .chatId)
            try c.encode(m, forKey: .messages); try c.encode(reset, forKey: .reset)
            try c.encodeIfPresent(before, forKey: .before)
            try c.encodeIfPresent(cursor, forKey: .cursor)
        case .work(let id, let w):
            try c.encode("work", forKey: .type); try c.encode(id, forKey: .chatId); try c.encode(w, forKey: .work)
        case .job(let j): try c.encode("job", forKey: .type); try c.encode(j, forKey: .job)
        case .system(let h): try c.encode("system", forKey: .type); try c.encode(h, forKey: .system)
        case .pong: try c.encode("pong", forKey: .type)
        }
    }
}
