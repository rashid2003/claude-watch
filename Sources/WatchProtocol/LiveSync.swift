import Foundation

// Wire protocol 5, "live" (docs/plans/2026-12-06-live-sync.md, section 4): one WebSocket per Mac at `/v1/live`
// carrying state deltas stamped with a monotonic `seq`, commands, acks, the open chat's messages and heartbeats.
// This file holds the shared vocabulary: entities, ops and frames. The reducer is in LiveState.swift, the frame
// codec (with compression) in LiveCodec.swift, the phone's optimistic outbox in Outbox.swift.

// MARK: - Entities

/// The kinds of entity the live state is made of. Each op names one (`"o": "chat"`, `"chat-"`, `"chat~"`).
public enum LiveEntityKind: String, Codable, CaseIterable, Sendable {
    /// An account without its chats, plus the ids of its chats in order (`LiveAccount`). Key: profile id.
    case acct
    /// One chat (`SessionStatus`). Key: chat id.
    case chat
    /// A pending prompt (`PendingPrompt`). Key: prompt id.
    case prompt
    /// A queued reply (`QueuedReply`). Key: reply id.
    case reply
    /// A chat's composer text (`ChatDraft`). Key: chat id.
    case draft
    /// Everything else in the snapshot (`LiveMeta`). One per Mac, key "".
    case meta
    /// A command's job (`Job`). Key: job id. Not part of the legacy `Snapshot`.
    case job
}

/// One entity: its kind and key.
public struct LiveRef: Hashable, Codable, Sendable, CustomStringConvertible {
    public var kind: LiveEntityKind
    public var id: String
    public init(_ kind: LiveEntityKind, _ id: String) { self.kind = kind; self.id = id }
    public static let meta = LiveRef(.meta, "")
    public var description: String { kind.rawValue + ":" + id }
}

/// An account as an entity: `AccountStatus` with `sessions` left empty, and the ids of its chats in their order
/// (the chats themselves are `chat` entities). On the wire it is the account's own JSON plus `"chats": [id]`.
public struct LiveAccount: Hashable, Sendable, Identifiable {
    /// The account; `sessions` is always empty.
    public var account: AccountStatus
    /// Its chats' ids, in the snapshot's order (newest first).
    public var chats: [String]
    public var id: String { account.id }

    public init(account: AccountStatus, chats: [String]) {
        var a = account
        a.sessions = []
        self.account = a; self.chats = chats
    }

    /// From a snapshot's account: its chats become ids.
    public init(_ status: AccountStatus) {
        self.init(account: status, chats: status.sessions.map(\.id))
    }

    /// The snapshot's account again, with the chats it lists that `chats` has (missing ones are left out).
    public func status(chats byId: [String: SessionStatus]) -> AccountStatus {
        var a = account
        a.sessions = chats.compactMap { byId[$0] }
        return a
    }
}

extension LiveAccount: Codable {
    private enum K: String, CodingKey { case chats }

    public init(from decoder: Decoder) throws {
        var a = try AccountStatus(from: decoder)
        a.sessions = []
        account = a
        chats = try decoder.container(keyedBy: K.self).decodeIfPresent([String].self, forKey: .chats) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        try account.encode(to: encoder)   // "sessions": [] (AccountStatus needs the key to decode)
        var c = encoder.container(keyedBy: K.self)
        try c.encode(chats, forKey: .chats)
    }
}

/// The snapshot's top-level fields that are not entities of their own, plus the order of the keyed entities
/// whose order matters (accounts, prompts, replies). Chats are ordered by their account's `chats`.
public struct LiveMeta: Hashable, Sendable {
    /// `Snapshot.at`. A change of `at` alone is not a change: the differ sends it along with other ops only.
    public var at: Date
    public var queue: [RetryItem]
    public var engineOwner: Bool
    public var scanning: Bool
    public var moves: [PendingMove]
    public var locations: [ChatLocation]
    public var profiles: [Profile]
    public var systemLevel: HealthLevel?
    public var hiddenAccounts: [HiddenAccount]
    public var scheduled: [ScheduledContinue]
    public var newChat: NewChatSupport?
    public var buddy: BuddySync?
    /// Account ids (profile ids) in the snapshot's order.
    public var acctOrder: [String]
    /// Prompt ids in the snapshot's order.
    public var promptOrder: [String]
    /// Reply ids in the snapshot's order.
    public var replyOrder: [String]

    public init(at: Date = Date(timeIntervalSince1970: 0), queue: [RetryItem] = [], engineOwner: Bool = false,
                scanning: Bool = false, moves: [PendingMove] = [], locations: [ChatLocation] = [],
                profiles: [Profile] = [], systemLevel: HealthLevel? = nil, hiddenAccounts: [HiddenAccount] = [],
                scheduled: [ScheduledContinue] = [], newChat: NewChatSupport? = nil, buddy: BuddySync? = nil, acctOrder: [String] = [],
                promptOrder: [String] = [], replyOrder: [String] = []) {
        self.at = at; self.queue = queue; self.engineOwner = engineOwner; self.scanning = scanning
        self.moves = moves; self.locations = locations; self.profiles = profiles; self.systemLevel = systemLevel
        self.hiddenAccounts = hiddenAccounts; self.scheduled = scheduled; self.newChat = newChat; self.buddy = buddy
        self.acctOrder = acctOrder; self.promptOrder = promptOrder; self.replyOrder = replyOrder
    }
}

extension LiveMeta: Codable {
    enum CodingKeys: String, CodingKey {
        case at, queue, engineOwner, scanning, moves, locations, profiles, systemLevel, hiddenAccounts, scheduled,
             newChat, buddy, acctOrder, promptOrder, replyOrder
    }

    /// Every field may be missing (a newer or older Mac): missing means the default.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        at = try c.decodeIfPresent(Date.self, forKey: .at) ?? Date(timeIntervalSince1970: 0)
        queue = try c.decodeIfPresent([RetryItem].self, forKey: .queue) ?? []
        engineOwner = try c.decodeIfPresent(Bool.self, forKey: .engineOwner) ?? false
        scanning = try c.decodeIfPresent(Bool.self, forKey: .scanning) ?? false
        moves = try c.decodeIfPresent([PendingMove].self, forKey: .moves) ?? []
        locations = try c.decodeIfPresent([ChatLocation].self, forKey: .locations) ?? []
        profiles = try c.decodeIfPresent([Profile].self, forKey: .profiles) ?? []
        systemLevel = try? c.decodeIfPresent(HealthLevel.self, forKey: .systemLevel)
        hiddenAccounts = (try? c.decodeIfPresent([HiddenAccount].self, forKey: .hiddenAccounts)) ?? []
        scheduled = (try? c.decodeIfPresent([ScheduledContinue].self, forKey: .scheduled)) ?? []
        newChat = try? c.decodeIfPresent(NewChatSupport.self, forKey: .newChat)
        buddy = try? c.decodeIfPresent(BuddySync.self, forKey: .buddy)
        acctOrder = try c.decodeIfPresent([String].self, forKey: .acctOrder) ?? []
        promptOrder = try c.decodeIfPresent([String].self, forKey: .promptOrder) ?? []
        replyOrder = try c.decodeIfPresent([String].self, forKey: .replyOrder) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(at, forKey: .at); try c.encode(queue, forKey: .queue)
        try c.encode(engineOwner, forKey: .engineOwner); try c.encode(scanning, forKey: .scanning)
        try c.encode(moves, forKey: .moves); try c.encode(locations, forKey: .locations)
        try c.encode(profiles, forKey: .profiles); try c.encodeIfPresent(systemLevel, forKey: .systemLevel)
        try c.encode(hiddenAccounts, forKey: .hiddenAccounts); try c.encode(scheduled, forKey: .scheduled)
        try c.encodeIfPresent(newChat, forKey: .newChat); try c.encodeIfPresent(buddy, forKey: .buddy); try c.encode(acctOrder, forKey: .acctOrder)
        try c.encode(promptOrder, forKey: .promptOrder); try c.encode(replyOrder, forKey: .replyOrder)
    }
}

/// The `meta` op's `set`: the `LiveMeta` fields that changed. Fields that became nil are named in `unset`.
public struct MetaPatch: Codable, Hashable, Sendable {
    public var at: Date?
    public var queue: [RetryItem]?
    public var engineOwner: Bool?
    public var scanning: Bool?
    public var moves: [PendingMove]?
    public var locations: [ChatLocation]?
    public var profiles: [Profile]?
    public var systemLevel: HealthLevel?
    public var hiddenAccounts: [HiddenAccount]?
    public var scheduled: [ScheduledContinue]?
    public var newChat: NewChatSupport?
    public var buddy: BuddySync?
    public var acctOrder: [String]?
    public var promptOrder: [String]?
    public var replyOrder: [String]?
    /// Optional fields set to nil: "systemLevel", "newChat", "buddy". Sent as the op's `unset`, not inside `set`.
    public var unset: [String] = []

    enum CodingKeys: String, CodingKey {
        case at, queue, engineOwner, scanning, moves, locations, profiles, systemLevel, hiddenAccounts, scheduled,
             newChat, buddy, acctOrder, promptOrder, replyOrder
    }

    public init() {}

    /// The fields of `new` that differ from `old`; nil when nothing but (optionally) `at` differs.
    /// `at` is included only when `includeAt` and it differs.
    public static func between(_ old: LiveMeta, _ new: LiveMeta, includeAt: Bool) -> MetaPatch? {
        var p = MetaPatch()
        if old.queue != new.queue { p.queue = new.queue }
        if old.engineOwner != new.engineOwner { p.engineOwner = new.engineOwner }
        if old.scanning != new.scanning { p.scanning = new.scanning }
        if old.moves != new.moves { p.moves = new.moves }
        if old.locations != new.locations { p.locations = new.locations }
        if old.profiles != new.profiles { p.profiles = new.profiles }
        if old.systemLevel != new.systemLevel {
            if let v = new.systemLevel { p.systemLevel = v } else { p.unset.append("systemLevel") }
        }
        if old.hiddenAccounts != new.hiddenAccounts { p.hiddenAccounts = new.hiddenAccounts }
        if old.scheduled != new.scheduled { p.scheduled = new.scheduled }
        if old.newChat != new.newChat {
            if let v = new.newChat { p.newChat = v } else { p.unset.append("newChat") }
        }
        if old.buddy != new.buddy {
            if let v = new.buddy { p.buddy = v } else { p.unset.append("buddy") }
        }
        if old.acctOrder != new.acctOrder { p.acctOrder = new.acctOrder }
        if old.promptOrder != new.promptOrder { p.promptOrder = new.promptOrder }
        if old.replyOrder != new.replyOrder { p.replyOrder = new.replyOrder }
        if includeAt, old.at != new.at { p.at = new.at }
        return p == MetaPatch() ? nil : p
    }

    public func apply(to m: inout LiveMeta) {
        if let at { m.at = at }
        if let queue { m.queue = queue }
        if let engineOwner { m.engineOwner = engineOwner }
        if let scanning { m.scanning = scanning }
        if let moves { m.moves = moves }
        if let locations { m.locations = locations }
        if let profiles { m.profiles = profiles }
        if let systemLevel { m.systemLevel = systemLevel }
        if let hiddenAccounts { m.hiddenAccounts = hiddenAccounts }
        if let scheduled { m.scheduled = scheduled }
        if let newChat { m.newChat = newChat }
        if let buddy { m.buddy = buddy }
        if let acctOrder { m.acctOrder = acctOrder }
        if let promptOrder { m.promptOrder = promptOrder }
        if let replyOrder { m.replyOrder = replyOrder }
        for f in unset {
            switch f {
            case "systemLevel": m.systemLevel = nil
            case "newChat": m.newChat = nil
            case "buddy": m.buddy = nil
            default: break   // a field this build doesn't know
            }
        }
    }
}

/// The `chat~` op's `set`: the fields of a chat that change while Claude works. Only `work` can become nil
/// (named in `unset`). Any other change to a chat goes as a full `chat` upsert.
public struct ChatPatch: Codable, Hashable, Sendable {
    public var activity: SessionStatus.Activity?
    public var tail: TranscriptTail?
    public var work: LiveWork?
    public var tokens5h: Double?
    public var tokens7d: Double?
    public var tasks: [TaskItem]?
    /// `info.lastActivityAt`.
    public var lastActivityAt: Date?
    /// "work" when the chat's work became nil. Sent as the op's `unset`.
    public var unset: [String] = []

    enum CodingKeys: String, CodingKey { case activity, tail, work, tokens5h, tokens7d, tasks, lastActivityAt }

    public init(activity: SessionStatus.Activity? = nil, tail: TranscriptTail? = nil, work: LiveWork? = nil,
                tokens5h: Double? = nil, tokens7d: Double? = nil, tasks: [TaskItem]? = nil,
                lastActivityAt: Date? = nil, unset: [String] = []) {
        self.activity = activity; self.tail = tail; self.work = work; self.tokens5h = tokens5h
        self.tokens7d = tokens7d; self.tasks = tasks; self.lastActivityAt = lastActivityAt; self.unset = unset
    }

    /// The patch that turns `old` into `new`, or nil when nothing changed or something outside the patchable
    /// fields changed (send the whole chat then).
    public static func between(_ old: SessionStatus, _ new: SessionStatus) -> ChatPatch? {
        var p = ChatPatch()
        if old.activity != new.activity { p.activity = new.activity }
        if old.tail != new.tail { p.tail = new.tail }
        if old.work != new.work {
            if let w = new.work { p.work = w } else { p.unset.append("work") }
        }
        if old.tokens5h != new.tokens5h { p.tokens5h = new.tokens5h }
        if old.tokens7d != new.tokens7d { p.tokens7d = new.tokens7d }
        if old.tasks != new.tasks { p.tasks = new.tasks }
        if old.info.lastActivityAt != new.info.lastActivityAt { p.lastActivityAt = new.info.lastActivityAt }
        guard p != ChatPatch() else { return nil }
        var check = old
        p.apply(to: &check)
        return check == new ? p : nil
    }

    public func apply(to s: inout SessionStatus) {
        if let activity { s.activity = activity }
        if let tail { s.tail = tail }
        if let work { s.work = work }
        if let tokens5h { s.tokens5h = tokens5h }
        if let tokens7d { s.tokens7d = tokens7d }
        if let tasks { s.tasks = tasks }
        if let lastActivityAt { s.info.lastActivityAt = lastActivityAt }
        if unset.contains("work") { s.work = nil }
    }
}

/// Why an entity went away (`how` on a remove op). Prompts use all of them; other kinds usually send none.
public enum LiveRemoval: String, Codable, Sendable {
    /// Answered (from this phone, another one or the Mac); `by` names the command when it came from a phone.
    case answered
    /// Answered at the Mac or in the terminal.
    case elsewhere
    case timeout
    /// Gone without an answer (the chat moved on, closed).
    case gone

    public init(from decoder: Decoder) throws {
        self = LiveRemoval(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .gone
    }
}

// MARK: - Ops

/// One change to one entity. Wire forms:
/// - upsert: `{"o":"chat","v":{…}}` (drafts add `"id"`: the chat id, which the value lacks)
/// - remove: `{"o":"prompt-","id":"…","how":"answered","by":"<cid>"}` (`how`, `by` optional)
/// - chat patch: `{"o":"chat~","id":"…","set":{"activity":"idle"},"unset":["work"]}`
/// - meta: `{"o":"meta","set":{…},"unset":["newChat"]}`
/// Ops a build doesn't know decode as `.unknown` and are skipped.
public enum LiveOp: Hashable, Sendable {
    case acct(LiveAccount)
    case chat(SessionStatus)
    case prompt(PendingPrompt)
    case reply(QueuedReply)
    case draft(chatId: String, ChatDraft)
    case job(Job)
    case remove(LiveEntityKind, id: String, how: LiveRemoval? = nil, by: String? = nil)
    case chatPatch(id: String, ChatPatch)
    case meta(MetaPatch)
    case unknown(String)

    /// The entity this op changes (nil for unknown ops).
    public var ref: LiveRef? {
        switch self {
        case .acct(let a): LiveRef(.acct, a.id)
        case .chat(let c): LiveRef(.chat, c.id)
        case .prompt(let p): LiveRef(.prompt, p.id)
        case .reply(let r): LiveRef(.reply, r.id)
        case .draft(let id, _): LiveRef(.draft, id)
        case .job(let j): LiveRef(.job, j.id)
        case .remove(let k, let id, _, _): LiveRef(k, id)
        case .chatPatch(let id, _): LiveRef(.chat, id)
        case .meta: .meta
        case .unknown: nil
        }
    }
}

extension LiveOp: Codable {
    enum CodingKeys: String, CodingKey { case o, v, id, set, unset, how, by }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let o = try c.decode(String.self, forKey: .o)
        if o.hasSuffix("-"), let k = LiveEntityKind(rawValue: String(o.dropLast())) {
            self = .remove(k, id: try c.decode(String.self, forKey: .id),
                           how: try c.decodeIfPresent(LiveRemoval.self, forKey: .how),
                           by: try c.decodeIfPresent(String.self, forKey: .by))
            return
        }
        switch o {
        case "acct": self = .acct(try c.decode(LiveAccount.self, forKey: .v))
        case "chat": self = .chat(try c.decode(SessionStatus.self, forKey: .v))
        case "prompt": self = .prompt(try c.decode(PendingPrompt.self, forKey: .v))
        case "reply": self = .reply(try c.decode(QueuedReply.self, forKey: .v))
        case "draft": self = .draft(chatId: try c.decode(String.self, forKey: .id), try c.decode(ChatDraft.self, forKey: .v))
        case "job": self = .job(try c.decode(Job.self, forKey: .v))
        case "chat~":
            var p = try c.decodeIfPresent(ChatPatch.self, forKey: .set) ?? ChatPatch()
            p.unset = try c.decodeIfPresent([String].self, forKey: .unset) ?? []
            self = .chatPatch(id: try c.decode(String.self, forKey: .id), p)
        case "meta":
            var p = try c.decodeIfPresent(MetaPatch.self, forKey: .set) ?? MetaPatch()
            p.unset = try c.decodeIfPresent([String].self, forKey: .unset) ?? []
            self = .meta(p)
        default: self = .unknown(o)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .acct(let a): try c.encode("acct", forKey: .o); try c.encode(a, forKey: .v)
        case .chat(let s): try c.encode("chat", forKey: .o); try c.encode(s, forKey: .v)
        case .prompt(let p): try c.encode("prompt", forKey: .o); try c.encode(p, forKey: .v)
        case .reply(let r): try c.encode("reply", forKey: .o); try c.encode(r, forKey: .v)
        case .draft(let id, let d):
            try c.encode("draft", forKey: .o); try c.encode(id, forKey: .id); try c.encode(d, forKey: .v)
        case .job(let j): try c.encode("job", forKey: .o); try c.encode(j, forKey: .v)
        case .remove(let k, let id, let how, let by):
            try c.encode(k.rawValue + "-", forKey: .o); try c.encode(id, forKey: .id)
            try c.encodeIfPresent(how, forKey: .how); try c.encodeIfPresent(by, forKey: .by)
        case .chatPatch(let id, let p):
            try c.encode("chat~", forKey: .o); try c.encode(id, forKey: .id); try c.encode(p, forKey: .set)
            if !p.unset.isEmpty { try c.encode(p.unset, forKey: .unset) }
        case .meta(let p):
            try c.encode("meta", forKey: .o); try c.encode(p, forKey: .set)
            if !p.unset.isEmpty { try c.encode(p.unset, forKey: .unset) }
        case .unknown(let o): try c.encode(o, forKey: .o)
        }
    }
}

// MARK: - Frames

/// What a peer can do beyond the base protocol, sent in `hello.caps`.
public enum LiveCaps {
    /// The phone takes compressed binary frames (`LiveCodec`).
    public static let zlib = "z"
    /// The phone applies `chat~` patches (else the Mac sends whole chats).
    public static let patch = "patch"
    /// The phone sends commands over the socket (`cmd`).
    public static let cmd = "cmd"
    /// What this build supports.
    public static let all = [zlib, patch, cmd]
}

/// A JSON value: a command's body travels as-is (`cmd.b`), so the Mac routes it through the same code as REST.
public enum JSONValue: Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    /// Any Encodable as a JSON value (dates as seconds since 1970, like the rest of the wire).
    public init<T: Encodable>(encoding value: T) throws {
        self = try WireCoder.decoder.decode(JSONValue.self, from: WireCoder.encoder.encode(value))
    }

    /// Decodes the value as `T`.
    public func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try WireCoder.decoder.decode(T.self, from: data())
    }

    /// The value as JSON bytes.
    public func data() throws -> Data { try WireCoder.encoder.encode(self) }

    public subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] } else { return nil }
    }

    public var string: String? { if case .string(let s) = self { return s } else { return nil } }
}

extension JSONValue: Codable {
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }
}

/// `hello`: the phone's first frame. `epoch` + `seq` are its resume point, when it has one.
public struct LiveHello: Codable, Hashable, Sendable {
    public var proto: Int
    public var epoch: String?
    public var seq: UInt64?
    public var caps: [String]
    /// The chat to subscribe to right away (same as a `sub` frame).
    public var sub: String?
    /// The phone's heartbeat period in seconds (10 direct, 25 relay).
    public var hb: Int?

    public init(proto: Int = WireProtocol.current, epoch: String? = nil, seq: UInt64? = nil,
                caps: [String] = LiveCaps.all, sub: String? = nil, hb: Int? = nil) {
        self.proto = proto; self.epoch = epoch; self.seq = seq; self.caps = caps; self.sub = sub; self.hb = hb
    }

    public func has(_ cap: String) -> Bool { caps.contains(cap) }
}

/// `cmd`: a command over the socket, the same method / path / body as the REST call. `cid` is the body's
/// `requestId` (a ULID from `LiveID`), so a resend is idempotent and the Mac's job carries it as `requestId`.
public struct LiveCommand: Codable, Hashable, Sendable {
    public var cid: String
    public var m: String
    public var p: String
    public var b: JSONValue?

    public init(cid: String, method: String = "POST", path: String, body: JSONValue? = nil) {
        self.cid = cid; self.m = method; self.p = path; self.b = body
    }

    /// A command whose body is any of the REST bodies. The body's `requestId` should be `cid`.
    public init<B: Encodable>(cid: String, method: String = "POST", path: String, body: B) throws {
        self.cid = cid; self.m = method; self.p = path
        self.b = try JSONValue(encoding: body)
    }

    public var method: String { m }
    public var path: String { p }
    /// The body as the REST endpoint takes it ("{}" when there is none).
    public func bodyData() throws -> Data { try b?.data() ?? Data("{}".utf8) }
}

/// `resync`: "send me what I'm missing after `from`". Without `from` (or with another `epoch` than the Mac's), the
/// Mac sends a `snap`.
public struct LiveResync: Codable, Hashable, Sendable {
    public var from: UInt64?
    public var epoch: String?
    public init(from: UInt64? = nil, epoch: String? = nil) { self.from = from; self.epoch = epoch }
}

/// `snap`: the whole entity set at `seq`. Usually sent compressed (`LiveCodec`).
public struct LiveSnap: Codable, Hashable, Sendable {
    public var epoch: String
    public var seq: UInt64
    public var state: LiveEntities
    public init(epoch: String, seq: UInt64, state: LiveEntities) { self.epoch = epoch; self.seq = seq; self.state = state }
}

/// `resume`: the `d` frames `from…to` follow.
public struct LiveResume: Codable, Hashable, Sendable {
    public var epoch: String
    public var from: UInt64
    public var to: UInt64
    public init(epoch: String, from: UInt64, to: UInt64) { self.epoch = epoch; self.from = from; self.to = to }
}

/// `d`: one change set, applied atomically. `c` = the command ids whose effects it carries.
public struct LiveDelta: Codable, Hashable, Sendable {
    public var s: UInt64
    public var ops: [LiveOp]
    public var c: [String]?
    public init(s: UInt64, ops: [LiveOp], c: [String]? = nil) { self.s = s; self.ops = ops; self.c = c }
}

/// `ack`: the Mac has the command and accepted it (`st` accepted / running / done for a repeat of a finished one)
/// or refused it (`failed` / `blocked` with `reason`). Sent before the command runs.
public struct LiveAck: Codable, Hashable, Sendable {
    public var cid: String
    public var job: String?
    public var st: JobStatus
    public var reason: String?
    public init(cid: String, job: String? = nil, st: JobStatus, reason: String? = nil) {
        self.cid = cid; self.job = job; self.st = st; self.reason = reason
    }
    /// The ack of a job the Mac made for the command.
    public init(_ job: Job) { self.init(cid: job.requestId, job: job.id, st: job.status, reason: job.reason) }
    public var refused: Bool { st == .failed || st == .blocked }
}

/// `msgs`: the subscribed chat's messages, as today's `messages` event. Outside `seq` (idempotent by message id).
public struct LiveMessages: Codable, Hashable, Sendable {
    public var chatId: String
    public var messages: [ChatMessage]
    public var reset: Bool
    public var before: Int?
    public var cursor: String?
    public init(chatId: String, messages: [ChatMessage], reset: Bool = false, before: Int? = nil, cursor: String? = nil) {
        self.chatId = chatId; self.messages = messages; self.reset = reset; self.before = before; self.cursor = cursor
    }
}

/// One frame of `/v1/live`, either way. The `t` field names it; frames a build doesn't know decode as `.unknown`.
public enum LiveFrame: Hashable, Sendable {
    // Phone → Mac
    case hello(LiveHello)
    case cmd(LiveCommand)
    /// Open a chat's transcript (`cursors`: the phone pages with opaque cursors, as `WSClientMessage`).
    case sub(chat: String, cursors: Bool?)
    case unsub(chat: String)
    case resync(LiveResync)
    case watchSystem
    case unwatchSystem
    // Both ways: the sender's seq (the phone: last applied; the Mac: its head).
    case hb(s: UInt64)
    // Mac → phone
    case snap(LiveSnap)
    case resume(LiveResume)
    case delta(LiveDelta)
    case ack(LiveAck)
    case msgs(LiveMessages)
    case work(chatId: String, work: LiveWork)
    case system(SystemHealth)
    case unknown(String)

    /// The `t` value.
    public var type: String {
        switch self {
        case .hello: "hello"
        case .cmd: "cmd"
        case .sub: "sub"
        case .unsub: "unsub"
        case .resync: "resync"
        case .watchSystem: "watchSystem"
        case .unwatchSystem: "unwatchSystem"
        case .hb: "hb"
        case .snap: "snap"
        case .resume: "resume"
        case .delta: "d"
        case .ack: "ack"
        case .msgs: "msgs"
        case .work: "work"
        case .system: "system"
        case .unknown(let t): t
        }
    }
}

extension LiveFrame: Codable {
    enum CodingKeys: String, CodingKey { case t, chat, cursors, s, chatId, work, system }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let t = try c.decode(String.self, forKey: .t)
        switch t {
        case "hello": self = .hello(try LiveHello(from: decoder))
        case "cmd": self = .cmd(try LiveCommand(from: decoder))
        case "sub": self = .sub(chat: try c.decode(String.self, forKey: .chat), cursors: try c.decodeIfPresent(Bool.self, forKey: .cursors))
        case "unsub": self = .unsub(chat: try c.decode(String.self, forKey: .chat))
        case "resync": self = .resync(try LiveResync(from: decoder))
        case "watchSystem": self = .watchSystem
        case "unwatchSystem": self = .unwatchSystem
        case "hb": self = .hb(s: try c.decodeIfPresent(UInt64.self, forKey: .s) ?? 0)
        case "snap": self = .snap(try LiveSnap(from: decoder))
        case "resume": self = .resume(try LiveResume(from: decoder))
        case "d": self = .delta(try LiveDelta(from: decoder))
        case "ack": self = .ack(try LiveAck(from: decoder))
        case "msgs": self = .msgs(try LiveMessages(from: decoder))
        case "work": self = .work(chatId: try c.decode(String.self, forKey: .chatId), work: try c.decode(LiveWork.self, forKey: .work))
        case "system": self = .system(try c.decode(SystemHealth.self, forKey: .system))
        default: self = .unknown(t)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(type, forKey: .t)
        switch self {
        case .hello(let h): try h.encode(to: encoder)
        case .cmd(let x): try x.encode(to: encoder)
        case .sub(let chat, let cursors):
            try c.encode(chat, forKey: .chat); try c.encodeIfPresent(cursors, forKey: .cursors)
        case .unsub(let chat): try c.encode(chat, forKey: .chat)
        case .resync(let r): try r.encode(to: encoder)
        case .watchSystem, .unwatchSystem, .unknown: break
        case .hb(let s): try c.encode(s, forKey: .s)
        case .snap(let x): try x.encode(to: encoder)
        case .resume(let x): try x.encode(to: encoder)
        case .delta(let x): try x.encode(to: encoder)
        case .ack(let x): try x.encode(to: encoder)
        case .msgs(let x): try x.encode(to: encoder)
        case .work(let id, let w): try c.encode(id, forKey: .chatId); try c.encode(w, forKey: .work)
        case .system(let h): try c.encode(h, forKey: .system)
        }
    }
}
