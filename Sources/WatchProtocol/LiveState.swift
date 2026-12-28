import Foundation

// The live state as entities (`LiveEntities`), the bridge between it and the legacy `Snapshot` (both ways), the
// differ the Mac uses to turn two snapshots into ops, and the phone's pure reducer (`LiveState.apply`).

// MARK: - Entity set

/// Every entity of one Mac's state, by kind and key. Built from a `Snapshot` on the Mac (`init(snapshot:)`),
/// turned back into one on the phone (`snapshot`). On the wire (inside `snap`) each kind is a list sorted by key.
public struct LiveEntities: Hashable, Sendable {
    public var accounts: [String: LiveAccount]
    public var chats: [String: SessionStatus]
    public var prompts: [String: PendingPrompt]
    public var replies: [String: QueuedReply]
    public var drafts: [String: ChatDraft]
    public var jobs: [String: Job]
    public var meta: LiveMeta

    public init(accounts: [String: LiveAccount] = [:], chats: [String: SessionStatus] = [:],
                prompts: [String: PendingPrompt] = [:], replies: [String: QueuedReply] = [:],
                drafts: [String: ChatDraft] = [:], jobs: [String: Job] = [:], meta: LiveMeta = LiveMeta()) {
        self.accounts = accounts; self.chats = chats; self.prompts = prompts; self.replies = replies
        self.drafts = drafts; self.jobs = jobs; self.meta = meta
    }

    /// The entities of a snapshot. `jobs` are not in snapshots: pass the ones the Mac tracks, if any.
    /// Keys must be unique per kind; a chat listed under two accounts is kept once (the first copy) and both
    /// accounts list its id.
    public init(snapshot s: Snapshot, jobs: [Job] = []) {
        var accounts: [String: LiveAccount] = [:], chats: [String: SessionStatus] = [:]
        accounts.reserveCapacity(s.accounts.count)
        var acctOrder: [String] = []
        acctOrder.reserveCapacity(s.accounts.count)
        for a in s.accounts {
            if accounts[a.id] == nil { acctOrder.append(a.id) }
            accounts[a.id] = LiveAccount(a)
            for c in a.sessions where chats[c.id] == nil { chats[c.id] = c }
        }
        var prompts: [String: PendingPrompt] = [:], promptOrder: [String] = []
        for p in s.prompts where prompts[p.id] == nil { prompts[p.id] = p; promptOrder.append(p.id) }
        var replies: [String: QueuedReply] = [:], replyOrder: [String] = []
        for r in s.replies where replies[r.id] == nil { replies[r.id] = r; replyOrder.append(r.id) }
        var jobsById: [String: Job] = [:]
        for j in jobs { jobsById[j.id] = j }
        let meta = LiveMeta(at: s.at, queue: s.queue, engineOwner: s.engineOwner, scanning: s.scanning,
                            moves: s.moves, locations: s.locations, profiles: s.profiles, systemLevel: s.systemLevel,
                            hiddenAccounts: s.hiddenAccounts, scheduled: s.scheduled, newChat: s.newChat, buddy: s.buddy,
                            acctOrder: acctOrder, promptOrder: promptOrder, replyOrder: replyOrder)
        self.init(accounts: accounts, chats: chats, prompts: prompts, replies: replies, drafts: s.drafts,
                  jobs: jobsById, meta: meta)
    }

    /// The legacy snapshot, for screens and code that still read one. Ordered by `meta`'s order lists; entities
    /// missing from a list follow, sorted by key, and ids without an entity are skipped.
    public var snapshot: Snapshot {
        let m = meta
        return Snapshot(at: m.at,
                        accounts: Self.ordered(accounts, m.acctOrder).map { $0.status(chats: chats) },
                        queue: m.queue, engineOwner: m.engineOwner, scanning: m.scanning, moves: m.moves,
                        locations: m.locations, profiles: m.profiles, prompts: Self.ordered(prompts, m.promptOrder),
                        systemLevel: m.systemLevel, replies: Self.ordered(replies, m.replyOrder), drafts: drafts,
                        hiddenAccounts: m.hiddenAccounts, scheduled: m.scheduled, newChat: m.newChat, buddy: m.buddy)
    }

    static func ordered<V>(_ byId: [String: V], _ order: [String]) -> [V] {
        var out: [V] = []
        out.reserveCapacity(byId.count)
        var seen = Set<String>()
        for id in order where seen.insert(id).inserted { if let v = byId[id] { out.append(v) } }
        if out.count < byId.count {
            for id in byId.keys.sorted() where !seen.contains(id) { out.append(byId[id]!) }
        }
        return out
    }

    /// Every entity's ref (meta included).
    public var refs: Set<LiveRef> {
        var r: Set<LiveRef> = [.meta]
        for k in accounts.keys { r.insert(LiveRef(.acct, k)) }
        for k in chats.keys { r.insert(LiveRef(.chat, k)) }
        for k in prompts.keys { r.insert(LiveRef(.prompt, k)) }
        for k in replies.keys { r.insert(LiveRef(.reply, k)) }
        for k in drafts.keys { r.insert(LiveRef(.draft, k)) }
        for k in jobs.keys { r.insert(LiveRef(.job, k)) }
        return r
    }

    /// The job made for a command (`Job.requestId` = the command's `cid`).
    public func job(forCommand cid: String) -> Job? { jobs.values.first { $0.requestId == cid } }

    // MARK: Differ

    /// The ops that turn `self` into `new`, in a stable order (accounts, chats, prompts, replies, drafts, jobs,
    /// meta; by key within a kind). Empty when nothing but `meta.at` changed; otherwise `meta.at` rides along.
    /// `patch`: send `chat~` for chats where only the fast-changing fields moved (the phone advertised "patch").
    /// Compares values with `==` (no encoding), so a 30-chat state diffs in well under a millisecond.
    public func diff(to new: LiveEntities, patch: Bool = true) -> [LiveOp] {
        var ops: [LiveOp] = []
        Self.diff(accounts, new.accounts, into: &ops, upsert: LiveOp.acct, kind: .acct)
        // Chats: patch when possible.
        for id in new.chats.keys.sorted() {
            let n = new.chats[id]!
            guard let o = chats[id] else { ops.append(.chat(n)); continue }
            if o == n { continue }
            if patch, let p = ChatPatch.between(o, n) { ops.append(.chatPatch(id: id, p)) } else { ops.append(.chat(n)) }
        }
        for id in chats.keys.sorted() where new.chats[id] == nil { ops.append(.remove(.chat, id: id)) }
        Self.diff(prompts, new.prompts, into: &ops, upsert: LiveOp.prompt, kind: .prompt)
        Self.diff(replies, new.replies, into: &ops, upsert: LiveOp.reply, kind: .reply)
        for id in new.drafts.keys.sorted() where drafts[id] != new.drafts[id] { ops.append(.draft(chatId: id, new.drafts[id]!)) }
        for id in drafts.keys.sorted() where new.drafts[id] == nil { ops.append(.remove(.draft, id: id)) }
        Self.diff(jobs, new.jobs, into: &ops, upsert: LiveOp.job, kind: .job)
        if let m = MetaPatch.between(meta, new.meta, includeAt: !ops.isEmpty) {
            var m = m
            if m.at == nil, meta.at != new.meta.at { m.at = new.meta.at }   // other meta fields changed
            ops.append(.meta(m))
        }
        return ops
    }

    private static func diff<V: Equatable>(_ old: [String: V], _ new: [String: V], into ops: inout [LiveOp],
                                           upsert: (V) -> LiveOp, kind: LiveEntityKind) {
        for id in new.keys.sorted() where old[id] != new[id] { ops.append(upsert(new[id]!)) }
        for id in old.keys.sorted() where new[id] == nil { ops.append(.remove(kind, id: id)) }
    }

    // MARK: Applying ops

    /// Applies one op. Returns false when it can't be applied (a patch for a chat that isn't there): the state is
    /// out of step and needs a snapshot.
    @discardableResult
    public mutating func apply(_ op: LiveOp) -> Bool {
        switch op {
        case .acct(let a): accounts[a.id] = a
        case .chat(let c): chats[c.id] = c
        case .prompt(let p): prompts[p.id] = p
        case .reply(let r): replies[r.id] = r
        case .draft(let id, let d): drafts[id] = d
        case .job(let j): jobs[j.id] = j
        case .remove(let k, let id, _, _):
            switch k {
            case .acct: accounts[id] = nil
            case .chat: chats[id] = nil
            case .prompt: prompts[id] = nil
            case .reply: replies[id] = nil
            case .draft: drafts[id] = nil
            case .job: jobs[id] = nil
            case .meta: break
            }
        case .chatPatch(let id, let p):
            guard var c = chats[id] else { return false }
            p.apply(to: &c)
            chats[id] = c
        case .meta(let p): p.apply(to: &meta)
        case .unknown: break
        }
        return true
    }
}

extension LiveEntities: Codable {
    enum CodingKeys: String, CodingKey { case acct, chat, prompt, reply, draft, job, meta }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func byId<V: Decodable & Identifiable>(_ k: CodingKeys) throws -> [String: V] where V.ID == String {
            let list = try c.decodeIfPresent([V].self, forKey: k) ?? []
            return Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        }
        accounts = try byId(.acct)
        chats = try byId(.chat)
        prompts = try byId(.prompt)
        replies = try byId(.reply)
        jobs = try byId(.job)
        drafts = try c.decodeIfPresent([String: ChatDraft].self, forKey: .draft) ?? [:]
        meta = try c.decodeIfPresent(LiveMeta.self, forKey: .meta) ?? LiveMeta()
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        func sorted<V>(_ d: [String: V]) -> [V] { d.keys.sorted().map { d[$0]! } }
        try c.encode(sorted(accounts), forKey: .acct)
        try c.encode(sorted(chats), forKey: .chat)
        try c.encode(sorted(prompts), forKey: .prompt)
        try c.encode(sorted(replies), forKey: .reply)
        try c.encode(drafts, forKey: .draft)
        try c.encode(sorted(jobs), forKey: .job)
        try c.encode(meta, forKey: .meta)
    }
}

// MARK: - Reducer

/// What applying one frame did.
public struct LiveChange: Hashable, Sendable {
    /// The entities that changed (removed ones included).
    public var refs: Set<LiveRef>
    /// The commands whose effects the frame carries (`d.c`).
    public var causes: [String]
    /// Jobs the frame upserted (for the outbox).
    public var jobs: [Job]
    public init(refs: Set<LiveRef> = [], causes: [String] = [], jobs: [Job] = []) {
        self.refs = refs; self.causes = causes; self.jobs = jobs
    }
    public static let none = LiveChange()
}

/// The outcome of `LiveState.apply(_:)`.
public enum LiveApplyResult: Hashable, Sendable {
    /// A `d` frame was applied (or a `resume` accepted, with no change).
    case applied(LiveChange)
    /// A `snap` replaced everything; `refs` holds every entity before and after.
    case reset(LiveChange)
    /// An old or repeated `d` frame: dropped.
    case duplicate
    /// A gap or an inconsistency: send `.resync(resync)` to the Mac. Only returned once per gap.
    case needsResync(LiveResync)
    /// Still waiting for the answer to a resync already asked for: the frame was dropped.
    case awaitingResync
    /// Not a state frame (ack, msgs, work, system, phone-side frames, unknown): nothing to do here.
    case ignored
}

/// One Mac's live state on the phone: the entities, the Mac's `epoch` and the last applied `seq`, and each
/// entity's version (the `seq` that last changed it). Pure and `Codable`, so it is unit-tested here and persisted
/// with the snapshot cache for a cold-launch resume.
///
/// Rules (design doc 4.4): a `d` frame applies only when `s == seq + 1`; `s <= seq` is a duplicate; a gap asks for a
/// resync once. Versions only grow: an op whose version isn't above the entity's current one is skipped. Ops in a
/// frame apply atomically: if one can't apply, none do.
public struct LiveState: Codable, Hashable, Sendable {
    public private(set) var epoch: String?
    public private(set) var seq: UInt64
    public private(set) var entities: LiveEntities
    /// Versions of entities changed (or removed) since the last snapshot, by `LiveRef.description`. Entities not
    /// here have version `base`.
    private var versions: [String: UInt64]
    /// The version of every entity not in `versions` (the last snapshot's seq, raised when `versions` is trimmed).
    private var base: UInt64
    /// A resync was asked for and not answered yet.
    public private(set) var awaitingResync: Bool

    /// Most per-entity versions kept before they are folded into `base`.
    public static let maxVersions = 4096

    public init() {
        epoch = nil; seq = 0; entities = LiveEntities(); versions = [:]; base = 0; awaitingResync = false
    }

    /// A state at a known point (e.g. the Mac's own view, or a test).
    public init(epoch: String, seq: UInt64, entities: LiveEntities) {
        self.epoch = epoch; self.seq = seq; self.entities = entities
        versions = [:]; base = seq; awaitingResync = false
    }

    /// Has a snapshot been applied yet.
    public var isLoaded: Bool { epoch != nil }

    /// The legacy snapshot of this state (compute once per `seq`; it isn't cached here).
    public var snapshot: Snapshot { entities.snapshot }

    /// The entity's version, nil when it doesn't exist.
    public func version(of ref: LiveRef) -> UInt64? {
        guard exists(ref) else { return nil }
        return versions[ref.description] ?? base
    }

    private func exists(_ ref: LiveRef) -> Bool {
        switch ref.kind {
        case .acct: entities.accounts[ref.id] != nil
        case .chat: entities.chats[ref.id] != nil
        case .prompt: entities.prompts[ref.id] != nil
        case .reply: entities.replies[ref.id] != nil
        case .draft: entities.drafts[ref.id] != nil
        case .job: entities.jobs[ref.id] != nil
        case .meta: isLoaded
        }
    }

    /// The `hello` that resumes from here (or asks for a snapshot when nothing is loaded).
    public func hello(caps: [String] = LiveCaps.all, sub: String? = nil, hb: Int? = nil) -> LiveHello {
        LiveHello(proto: WireProtocol.current, epoch: epoch, seq: isLoaded ? seq : nil, caps: caps, sub: sub, hb: hb)
    }

    /// Applies a frame from the Mac.
    public mutating func apply(_ frame: LiveFrame) -> LiveApplyResult {
        switch frame {
        case .snap(let s): return applySnap(s)
        case .resume(let r): return applyResume(r)
        case .delta(let d): return applyDelta(d)
        case .hb(let s):
            guard isLoaded, s > seq else { return .ignored }
            return askResync(LiveResync(from: seq, epoch: epoch))
        default: return .ignored
        }
    }

    private mutating func applySnap(_ s: LiveSnap) -> LiveApplyResult {
        let refs = entities.refs.union(s.state.refs)
        epoch = s.epoch; seq = s.seq; entities = s.state
        versions = [:]; base = s.seq; awaitingResync = false
        return .reset(LiveChange(refs: refs, jobs: Array(s.state.jobs.values)))
    }

    private mutating func applyResume(_ r: LiveResume) -> LiveApplyResult {
        guard isLoaded, r.epoch == epoch else { return askResync(LiveResync(epoch: epoch)) }
        guard r.from <= seq + 1 else { return askResync(LiveResync(from: seq, epoch: epoch)) }
        awaitingResync = false
        return .applied(.none)
    }

    private mutating func applyDelta(_ d: LiveDelta) -> LiveApplyResult {
        guard isLoaded else { return askResync(LiveResync()) }
        if d.s <= seq { return .duplicate }
        if d.s > seq + 1 { return askResync(LiveResync(from: seq, epoch: epoch)) }
        // Check first, then apply in place (no copy of the entity maps per frame): a patch needs its chat, either
        // already here and not removed earlier in the frame, or upserted earlier in it.
        var added = Set<String>(), dropped = Set<String>()
        for op in d.ops {
            switch op {
            case .chat(let c): added.insert(c.id); dropped.remove(c.id)
            case .remove(.chat, let id, _, _): dropped.insert(id); added.remove(id)
            case .chatPatch(let id, _):
                guard added.contains(id) || (entities.chats[id] != nil && !dropped.contains(id)) else {
                    return askResync(LiveResync(epoch: epoch))
                }
            default: break
            }
        }
        var change = LiveChange(causes: d.c ?? [])
        var stamped: [String] = []
        for op in d.ops {
            guard let ref = op.ref else { continue }   // unknown op: skipped
            let key = ref.description
            if let v = versions[key], v >= d.s { continue }   // versions only grow
            entities.apply(op)
            change.refs.insert(ref)
            stamped.append(key)
            if case .job(let j) = op { change.jobs.append(j) }
        }
        seq = d.s
        for k in stamped { versions[k] = d.s }
        awaitingResync = false
        if versions.count > Self.maxVersions { versions = [:]; base = seq }   // still monotonic: base only rises
        return .applied(change)
    }

    private mutating func askResync(_ r: LiveResync) -> LiveApplyResult {
        if awaitingResync { return .awaitingResync }
        awaitingResync = true
        return .needsResync(r)
    }

    /// Drops final jobs last changed before `date` (the Mac remembers command ids 24 h; the phone needs far less).
    public mutating func pruneJobs(finishedBefore date: Date) {
        for (id, j) in entities.jobs where j.status.isFinal && j.at < date { entities.jobs[id] = nil }
    }

    /// Forgets everything (the Mac was unpaired). The next frame must be a `snap`.
    public mutating func reset() { self = LiveState() }
}

// MARK: - Ids

/// Command ids: ULIDs (26 characters of Crockford base32: 48 bits of milliseconds, then 80 random bits), so they
/// sort by time and never collide in practice. Used as `cid` and as the REST body's `requestId`.
public enum LiveID {
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ".utf8)

    public static func make(at date: Date = Date()) -> String {
        var g = SystemRandomNumberGenerator()
        return make(at: date, using: &g)
    }

    public static func make<G: RandomNumberGenerator>(at date: Date, using g: inout G) -> String {
        let ms = UInt64(max(0, date.timeIntervalSince1970 * 1000)) & 0xFFFF_FFFF_FFFF
        var out = [UInt8](repeating: 0, count: 26)
        var t = ms
        for i in stride(from: 9, through: 0, by: -1) { out[i] = alphabet[Int(t & 31)]; t >>= 5 }
        var hi = g.next() & 0xFF_FFFF_FFFF, lo = g.next() & 0xFF_FFFF_FFFF   // 40 + 40 random bits
        for i in stride(from: 25, through: 18, by: -1) { out[i] = alphabet[Int(lo & 31)]; lo >>= 5 }
        for i in stride(from: 17, through: 10, by: -1) { out[i] = alphabet[Int(hi & 31)]; hi >>= 5 }
        return String(decoding: out, as: UTF8.self)
    }

    /// The time a ULID was made, nil when it isn't one.
    public static func date(of id: String) -> Date? {
        let b = Array(id.utf8)
        guard b.count == 26 else { return nil }
        var t: UInt64 = 0
        for c in b.prefix(10) {
            guard let i = alphabet.firstIndex(of: c) else { return nil }
            t = t << 5 | UInt64(i)
        }
        return Date(timeIntervalSince1970: Double(t) / 1000)
    }
}
