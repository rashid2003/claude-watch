import Foundation
import WatchProtocol

/// The Mac's side of wire protocol 5's state stream (design doc 2026-12-06-live-sync.md, 4.2–4.6): turns the merged
/// snapshot (and command jobs) into entity deltas stamped with a monotonic `seq`, keeps a ring of recent frames for
/// resumes, throttles fast-changing fields, tags frames with the commands whose effects they carry, and encodes
/// each frame once for every socket.
///
/// Not thread-safe: the bridge server uses it on its own queue only. Pure enough to test without sockets: the
/// clock is injectable, frames come out of `onFrame`, and deferred work is asked for through `schedule`.
public final class LiveHub {
    /// The resume ring: whichever limit is hit first (4.4).
    public struct Limits: Sendable {
        public var maxFrames = 4096
        public var maxBytes = 1 << 20
        public var maxAge: TimeInterval = 600
        public init() {}
    }

    /// Coalescing and priorities (4.5). P0 (activity, prompts, replies, drafts, jobs, chats and accounts coming or
    /// going, anything structural) goes at once, with changes in the next `batch` merged into one frame; a chat whose
    /// only changes are P1 fields (tail, work, tokens, tasks, last activity) goes at most once per `p1`; usage-only
    /// account changes and meta `locations` / `profiles` at most once per `p2`. A P0 change of an entity carries its
    /// pending P1 fields with it.
    public struct Timing: Sendable {
        public var batch: TimeInterval = 0.016
        public var p1: TimeInterval = 1
        public var p2: TimeInterval = 5
        /// Jobs stay in the state this long after they started (the phone's outbox needs them across a resume).
        public var jobLife: TimeInterval = 600
        /// A command's expected effect (`expect`) is forgotten after this long.
        public var expectLife: TimeInterval = 60
        public init() {}
    }

    /// One `d` frame, with its encodings made once and shared by every socket.
    public final class Frame {
        public let delta: LiveDelta
        public let at: Date
        /// `chat~` ops replaced by whole chats, for phones that didn't advertise `"patch"` (nil: the frame has none).
        let fullOps: [LiveOp]?
        private var json: [Bool: Data] = [:]
        private var wire: [String: Data] = [:]

        init(delta: LiveDelta, at: Date, fullOps: [LiveOp]?) {
            self.delta = delta; self.at = at; self.fullOps = fullOps
            json[true] = (try? LiveCodec.data(.delta(delta))) ?? Data()
        }

        public var seq: UInt64 { delta.s }
        /// The JSON phones with `"patch"` get.
        public var byteCount: Int { json[true]?.count ?? 0 }

        /// The frame's JSON (`patch`: with `chat~` ops).
        public func data(patch: Bool) -> Data {
            let p = patch || fullOps == nil
            if let d = json[p] { return d }
            let d = (try? LiveCodec.data(.delta(LiveDelta(s: delta.s, ops: fullOps ?? delta.ops, c: delta.c)))) ?? Data()
            json[p] = d
            return d
        }

        /// The WebSocket message bytes (framed), made once per variant.
        public func message(patch: Bool, compress: Bool) -> Data {
            let key = "\(patch || fullOps == nil)\(compress)"
            if let m = wire[key] { return m }
            let m = LiveHub.frameBytes(LiveCodec.wire(for: data(patch: patch), compress: compress))
            wire[key] = m
            return m
        }
    }

    public let epoch: String
    public let limits: Limits
    public let timing: Timing
    /// The clock (tests set it).
    public var now: () -> Date = Date.init
    /// A frame was made: send it to the live sockets.
    public var onFrame: ((Frame) -> Void)?
    /// Asks for `flush()` after this many seconds (deferred fields, batching).
    public var schedule: ((TimeInterval) -> Void)?
    /// Some phone is on `/v1/live`: changes are turned into frames as they come. Otherwise they are only stored, and
    /// the next `flush()` (a phone's hello) makes one frame of everything since: seq stays continuous for resumes.
    public var active = false

    /// The newest seq (the last frame's).
    public private(set) var head: UInt64 = 0
    /// What every phone at `head` has.
    public private(set) var published = LiveEntities()
    /// The newest state (published plus anything deferred or not flushed yet).
    public private(set) var current = LiveEntities()

    private var snapshot: Snapshot?
    private var snapshotDirty = false
    private var jobs: [String: Job] = [:]
    private var jobsDirty = false
    private var ring: [Frame] = []
    private var ringBytes = 0
    private var lastSent: [LiveRef: Date] = [:]
    private var expected: [LiveRef: (cid: String, at: Date)] = [:]
    private var lastFlush = Date.distantPast
    private var flushAt: Date?
    private var snapCache: (seq: UInt64, json: Data, wire: [Bool: Data])?

    public init(epoch: String = LiveHub.makeEpoch(), limits: Limits = Limits(), timing: Timing = Timing()) {
        self.epoch = epoch; self.limits = limits; self.timing = timing
    }

    /// A new epoch per app launch: 8 characters of a ULID's random part.
    public static func makeEpoch() -> String { String(LiveID.make().suffix(8)).lowercased() }

    // MARK: Input

    /// The newest merged snapshot.
    public func update(snapshot s: Snapshot) {
        snapshot = s
        snapshotDirty = true
        changed()
    }

    /// A command's job started or changed.
    public func update(job: Job) {
        jobs[job.id] = job
        jobsDirty = true
        changed()
    }

    /// The command `cid`'s effect is a change of `ref` (a prompt answered, a queued reply cancelled): the frame that
    /// carries it names the cid in `c`, and a prompt removed that way goes as `how: answered, by: cid`.
    public func expect(cid: String, _ ref: LiveRef) {
        expected[ref] = (cid, now())
    }

    /// Rebuilds `current` from the newest snapshot and jobs, if they changed. Returns it.
    @discardableResult
    public func rebuild() -> LiveEntities {
        guard snapshotDirty || jobsDirty, let s = snapshot else { return current }
        let t = now()
        jobs = jobs.filter { !$0.value.status.isFinal || t.timeIntervalSince($0.value.at) < timing.jobLife }
        current = LiveEntities(snapshot: s, jobs: Array(jobs.values))
        snapshotDirty = false; jobsDirty = false
        return current
    }

    private func changed() {
        guard active else { return }
        let t = now()
        let at = lastFlush.addingTimeInterval(timing.batch)
        if at <= t { flush() } else { scheduleFlush(at: at, now: t) }
    }

    private func scheduleFlush(at: Date, now t: Date) {
        if let f = flushAt, f <= at, f > t { return }
        flushAt = at
        schedule?(max(0, at.timeIntervalSince(t)))
    }

    // MARK: Frames

    /// Makes a frame of what changed since the last one (nil when nothing did, or only deferred fields). Call it
    /// when `schedule` asks, and before answering a hello so the phone resumes from the newest state.
    @discardableResult
    public func flush() -> Frame? {
        let t = now()
        flushAt = nil
        rebuild()
        guard snapshot != nil else { return nil }
        let (outgoing, due) = throttled(now: t)
        let ops = published.diff(to: outgoing, patch: true)
        if let due { scheduleFlush(at: due, now: t) }
        guard !ops.isEmpty else { return nil }
        lastFlush = t
        expected = expected.filter { t.timeIntervalSince($0.value.at) < timing.expectLife }
        var causes: [String] = []
        var annotated: [LiveOp] = []
        annotated.reserveCapacity(ops.count)
        for op in ops {
            var op = op
            if let ref = op.ref, let e = expected.removeValue(forKey: ref) {
                if !causes.contains(e.cid) { causes.append(e.cid) }
                if case .remove(.prompt, let id, _, _) = op { op = .remove(.prompt, id: id, how: .answered, by: e.cid) }
            }
            // A job that finished well carries its command's effect; a failed one must not read as done.
            if case .job(let j) = op, j.status == .done, !j.requestId.isEmpty, !causes.contains(j.requestId) {
                causes.append(j.requestId)
            }
            if let ref = op.ref { lastSent[ref] = t }
            annotated.append(op)
        }
        head += 1
        let full: [LiveOp]? = annotated.contains { if case .chatPatch = $0 { true } else { false } }
            ? annotated.map { op in
                if case .chatPatch(let id, _) = op, let c = outgoing.chats[id] { return .chat(c) }
                return op
            } : nil
        let frame = Frame(delta: LiveDelta(s: head, ops: annotated, c: causes.isEmpty ? nil : causes), at: t, fullOps: full)
        published = outgoing
        // Removed entities don't need a throttle clock any more.
        if lastSent.count > 4 * (published.chats.count + published.accounts.count + 64) {
            let live = published.refs
            lastSent = lastSent.filter { live.contains($0.key) }
        }
        ring.append(frame)
        ringBytes += frame.byteCount
        trimRing(now: t)
        onFrame?(frame)
        return frame
    }

    /// `current` with the throttled changes held back at their published value, and when the earliest of them is due.
    private func throttled(now t: Date) -> (LiveEntities, Date?) {
        var out = current
        var due: Date?
        func hold(_ ref: LiveRef, every: TimeInterval) -> Bool {
            guard let last = lastSent[ref], t.timeIntervalSince(last) < every else { return false }
            let d = last.addingTimeInterval(every)
            due = due.map { min($0, d) } ?? d
            return true
        }
        for (id, new) in current.chats {
            guard let old = published.chats[id], old != new, let p = ChatPatch.between(old, new), p.activity == nil,
                  hold(LiveRef(.chat, id), every: timing.p1) else { continue }
            out.chats[id] = old
        }
        for (id, new) in current.accounts {
            guard let old = published.accounts[id], old != new, Self.usageOnly(old, new),
                  hold(LiveRef(.acct, id), every: timing.p2) else { continue }
            out.accounts[id] = old
        }
        let (om, nm) = (published.meta, current.meta)
        if om.locations != nm.locations || om.profiles != nm.profiles, hold(.meta, every: timing.p2) {
            out.meta.locations = om.locations
            out.meta.profiles = om.profiles
        }
        return (out, due)
    }

    /// Only the usage figures of an account changed (percent forecasts, token counts).
    static func usageOnly(_ old: LiveAccount, _ new: LiveAccount) -> Bool {
        var n = new.account
        n.fiveHour = old.account.fiveHour; n.weekly = old.account.weekly
        n.tokens5h = old.account.tokens5h; n.tokens7d = old.account.tokens7d
        n.tokensPerHourNow = old.account.tokensPerHourNow; n.lastActiveAt = old.account.lastActiveAt
        return n == old.account && new.chats == old.chats
    }

    private func trimRing(now t: Date) {
        var drop = 0
        while drop < ring.count - 1,
              ring.count - drop > limits.maxFrames || ringBytes > limits.maxBytes
                || t.timeIntervalSince(ring[drop].at) > limits.maxAge {
            ringBytes -= ring[drop].byteCount
            drop += 1
        }
        if drop > 0 { ring.removeFirst(drop) }
    }

    /// The oldest seq still in the ring (nil when it's empty).
    public var ringTail: UInt64? { ring.first?.seq }
    public var ringCount: Int { ring.count }

    // MARK: Resume and snap

    /// What a phone at (`epoch`, `seq`) needs: the frames after `seq` (empty when it's up to date), or nil when it
    /// must start over with a snap (another epoch, no seq, or older than the ring).
    public func frames(after seq: UInt64?, epoch e: String?) -> [Frame]? {
        guard let seq, e == epoch, seq <= head else { return nil }
        if seq == head { return [] }
        guard let first = ring.first, first.seq <= seq + 1 else { return nil }
        return ring.filter { $0.seq > seq }
    }

    /// The `snap` of the published state at `head` (JSON made once per seq).
    public func snapJSON() -> Data {
        if let c = snapCache, c.seq == head { return c.json }
        let json = (try? LiveCodec.data(.snap(LiveSnap(epoch: epoch, seq: head, state: published)))) ?? Data()
        snapCache = (head, json, [:])
        return json
    }

    /// The `snap` as a WebSocket message (compressed when the phone takes it and it pays), made once per seq.
    public func snapMessage(compress: Bool) -> Data {
        let json = snapJSON()
        if let m = snapCache?.wire[compress] { return m }
        let m = Self.frameBytes(LiveCodec.wire(for: json, compress: compress))
        snapCache?.wire[compress] = m
        return m
    }

    /// A WebSocket message for one wire frame (text or binary).
    static func frameBytes(_ w: LiveWire) -> Data {
        switch w {
        case .text(let s): WebSocket.encode(.text, Data(s.utf8))
        case .binary(let d): WebSocket.encode(.binary, d)
        }
    }

    /// Any other frame (ack, resume, hb, msgs, work, system) as a WebSocket message.
    static func message(_ f: LiveFrame, compress: Bool) -> Data? {
        guard let json = try? LiveCodec.data(f) else { return nil }
        return frameBytes(LiveCodec.wire(for: json, compress: compress))
    }
}
