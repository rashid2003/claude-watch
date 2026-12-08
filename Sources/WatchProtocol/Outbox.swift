import Foundation

// The phone's optimistic actions (design doc section 5). Every tap becomes an outbox entry with a predicted effect
// (`OutboxEffect`) drawn over the Mac's state at once, and moves through
//
//   local ──write──▶ sent ──ack──▶ accepted ──(d frame with its cid in `c`, or its job done)──▶ done
//     │               │              └──(job failed / refused ack / prompt still open 45 s after the ack)──▶ failed
//     │               │                 (a refusal that says it was already answered counts as done)
//     │               └──(socket lost)──▶ local (replies: queued-offline)
//     └──(30 s without an ack)──▶ failed ──retry (same cid)──▶ local / queued-offline
//   queued-offline ──(connected)──▶ sent            (replies only; they never expire)
//
// Pure and `Codable` (persisted in the app group). Ids: `cid` = the command's `requestId` (a `LiveID` ULID), so
// every resend and retry is idempotent on the Mac.

/// What the user expects to see happen, drawn until the Mac's own state shows it.
public enum OutboxEffect: Codable, Hashable, Sendable {
    /// The prompt card collapses ("✓ allowed") and the chat shows working. `toolUseId` tombstones the
    /// detector's copy of the same question.
    case answer(chatId: String, promptId: String, toolUseId: String?)
    /// A user bubble `local:<cid>` at the end of the open transcript.
    case reply(chatId: String, text: String)
    /// The chat shows "stopping…".
    case stop(chatId: String)
    /// Nothing predicted (keeps today's spinner).
    case other

    public var chatId: String? {
        switch self {
        case .answer(let c, _, _), .reply(let c, _), .stop(let c): c
        case .other: nil
        }
    }
    /// Replies wait offline and resend after a reconnect; everything else expires (a prompt may be gone).
    public var waitsOffline: Bool { if case .reply = self { true } else { false } }
}

public struct OutboxEntry: Codable, Hashable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable {
        /// Shown at once; not written to a socket yet.
        case local
        /// Written to the socket; no ack yet.
        case sent
        /// The Mac acked it (it has it); its effect isn't in the Mac's state yet.
        case accepted
        /// The Mac's state shows the effect: drop the overlay.
        case done
        /// A reply made (or caught) while offline: sent in order once connected.
        case queuedOffline = "queued-offline"
        /// Refused, failed or never confirmed: red, with Retry / Edit / Dismiss.
        case failed
    }

    public var cid: String
    /// The pairing the command goes to (`Credentials.key`); nil = the first Mac.
    public var mac: String?
    public var command: LiveCommand
    public var effect: OutboxEffect
    public var createdAt: Date
    public var state: State
    /// When `state` last changed, or the entry was last written (timeouts count from here).
    public var stateAt: Date
    /// The Mac's job id, from the ack or a job op.
    public var job: String?
    /// Why it failed.
    public var reason: String?
    /// How many times it was written to a socket.
    public var attempts: Int

    public var id: String { cid }
    /// Still on its way (not done, not failed).
    public var isPending: Bool { state != .done && state != .failed }
    /// The overlay is drawn: pending, or failed (shown red). Done entries draw nothing.
    public var showsOverlay: Bool { state != .done }

    public init(command: LiveCommand, effect: OutboxEffect, mac: String?, state: State, now: Date) {
        self.cid = command.cid; self.mac = mac; self.command = command; self.effect = effect
        self.createdAt = now; self.state = state; self.stateAt = now; self.job = nil; self.reason = nil; self.attempts = 0
    }
}

public struct Outbox: Codable, Hashable, Sendable {
    /// Oldest first (the order replies are sent in).
    public private(set) var entries: [OutboxEntry] = []

    /// A command written but not acked within this long fails ("the Mac didn't confirm").
    public static let ackTimeout: TimeInterval = 30
    /// An accepted answer whose prompt is still in the Mac's state this long after the ack, with no result from the Mac,
    /// fails. Only a backstop: the Mac reports each answer's own result (it waits up to ~15 s for a pressed key or button
    /// to close the prompt), and a phone that gave up first said "still open" about answers that went through.
    public static let answerTimeout: TimeInterval = 45

    public static let reasonNoAck = "The Mac didn't confirm."
    public static let reasonUnreachable = "Couldn't reach the Mac."
    public static let reasonStillOpen = DeliveryIssue.notConfirmed.reason
    public static let reasonRefused = "The Mac refused it."

    public init() {}

    public subscript(cid: String) -> OutboxEntry? { entries.first { $0.cid == cid } }

    private func index(_ cid: String) -> Int? { entries.firstIndex { $0.cid == cid } }

    // MARK: Adding and sending

    /// Records a tap. Online → `local` (write it next); offline → replies `queued-offline`, others `local` (sent on
    /// reconnect if they are still fresh, else they fail after `ackTimeout`). Adding a cid that is already here
    /// returns the existing entry unchanged.
    @discardableResult
    public mutating func add(_ command: LiveCommand, effect: OutboxEffect, mac: String? = nil, online: Bool,
                             now: Date = Date()) -> OutboxEntry {
        if let e = self[command.cid] { return e }
        let e = OutboxEntry(command: command, effect: effect, mac: mac,
                            state: !online && effect.waitsOffline ? .queuedOffline : .local, now: now)
        entries.append(e)
        return e
    }

    /// What to write to the Mac's socket now that it is connected, oldest first: `local` and `queued-offline`.
    public func toSend(mac: String? = nil) -> [OutboxEntry] {
        entries.filter { $0.mac == mac && ($0.state == .local || $0.state == .queuedOffline) }
    }

    /// The entry was written to the socket.
    public mutating func markSent(_ cid: String, now: Date = Date()) {
        guard let i = index(cid), entries[i].state == .local || entries[i].state == .queuedOffline else { return }
        entries[i].attempts += 1
        move(i, to: .sent, now: now)
    }

    /// The Mac's socket closed: unacked writes go back to be resent (same cid), replies to `queued-offline`.
    /// Accepted entries stay: the Mac has them, and their job comes back with the next snapshot or resume.
    public mutating func disconnected(mac: String? = nil, now: Date = Date()) {
        for i in entries.indices where entries[i].mac == mac {
            let e = entries[i]
            guard e.state == .sent || e.state == .local else { continue }
            if e.effect.waitsOffline { move(i, to: .queuedOffline, now: now) }
            else if e.state == .sent { entries[i].state = .local }   // keeps its clock: still expires 30 s after the write
        }
    }

    // MARK: What the Mac says

    /// An `ack` frame.
    public mutating func apply(ack: LiveAck, now: Date = Date()) {
        guard let i = index(ack.cid) else { return }
        if let j = ack.job { entries[i].job = j }
        switch ack.st {
        case .failed, .blocked: refused(i, ack.reason, now: now)
        case .done: move(i, to: .done, now: now)
        case .accepted, .running: accept(i, now: now)
        }
    }

    /// A job op (from a `d` frame or a snapshot).
    public mutating func apply(job: Job, now: Date = Date()) {
        guard let i = index(job.requestId) else { return }
        entries[i].job = job.id
        switch job.status {
        case .done: move(i, to: .done, now: now)
        case .failed, .blocked: refused(i, job.reason, now: now)
        case .accepted, .running: accept(i, now: now)
        }
    }

    /// What applying a frame changed: commands named in `c` are done, and its jobs are applied.
    public mutating func apply(_ change: LiveChange, now: Date = Date()) {
        for j in change.jobs { apply(job: j, now: now) }
        for cid in change.causes { if let i = index(cid) { move(i, to: .done, now: now) } }
    }

    /// The result of `LiveState.apply`.
    public mutating func apply(_ result: LiveApplyResult, now: Date = Date()) {
        switch result {
        case .applied(let c), .reset(let c): apply(c, now: now)
        default: break
        }
    }

    /// Timeouts; call every second or so while anything is pending. `state`: the Mac's live state, to notice an
    /// answer whose prompt is still open (nil skips that check).
    public mutating func tick(now: Date = Date(), state: LiveState? = nil, mac: String? = nil) {
        for i in entries.indices {
            let e = entries[i]
            switch e.state {
            case .local, .sent:
                if now.timeIntervalSince(e.stateAt) >= Self.ackTimeout {
                    fail(i, e.attempts == 0 ? Self.reasonUnreachable : Self.reasonNoAck, now: now)
                }
            case .accepted:
                if e.mac == mac, let state, case .answer(_, let promptId, _) = e.effect,
                   state.entities.prompts[promptId] != nil, now.timeIntervalSince(e.stateAt) >= Self.answerTimeout {
                    fail(i, Self.reasonStillOpen, now: now)
                }
            case .done, .queuedOffline, .failed: break
            }
        }
    }

    // MARK: The user

    /// Retry a failed entry with the same cid (idempotent on the Mac).
    public mutating func retry(_ cid: String, online: Bool, now: Date = Date()) {
        guard let i = index(cid), entries[i].state == .failed else { return }
        entries[i].reason = nil
        move(i, to: !online && entries[i].effect.waitsOffline ? .queuedOffline : .local, now: now)
    }

    /// Editing a failed or offline reply is a new command: `dismiss` this one and `add` the edited text with a new
    /// cid (the Mac may already hold the old cid with the old text).
    public mutating func dismiss(_ cid: String) { entries.removeAll { $0.cid == cid } }

    /// Drops done entries (their overlays are gone; the Mac's state shows the effect).
    public mutating func removeDone() { entries.removeAll { $0.state == .done } }

    // MARK: Overlays

    /// Prompts to hide: answered and not failed. While hidden a second tap is impossible.
    public func hiddenPromptIds(mac: String? = nil) -> Set<String> {
        Set(entries.compactMap { e in
            guard e.mac == mac, e.isPending || e.state == .done, case .answer(_, let p, _) = e.effect else { return nil }
            return p
        })
    }

    /// Tool use ids of answered prompts (to hide a detector copy of the same question under another id).
    public func hiddenToolUseIds(mac: String? = nil) -> Set<String> {
        Set(entries.compactMap { e in
            guard e.mac == mac, e.isPending || e.state == .done, case .answer(_, _, let t?) = e.effect else { return nil }
            return t
        })
    }

    /// Replies to draw at the end of a chat's transcript (failed ones too, in red), oldest first.
    public func replies(chat: String, mac: String? = nil) -> [OutboxEntry] {
        entries.filter { e in
            guard e.mac == mac, e.showsOverlay, case .reply(let c, _) = e.effect else { return false }
            return c == chat
        }
    }

    /// Chats with a pending stop ("stopping…").
    public func stoppingChats(mac: String? = nil) -> Set<String> {
        Set(entries.compactMap { e in
            guard e.mac == mac, e.isPending, case .stop(let c) = e.effect else { return nil }
            return c
        })
    }

    /// Chats an answer or reply set going: show "working" until the Mac says otherwise.
    public func workingChats(mac: String? = nil) -> Set<String> {
        Set(entries.compactMap { e in
            guard e.mac == mac, e.isPending else { return nil }
            switch e.effect {
            case .answer(let c, _, _), .reply(let c, _): return c
            default: return nil
            }
        })
    }

    // MARK: Transitions

    /// Which moves the machine allows (anything else is ignored).
    public static func allows(_ from: OutboxEntry.State, _ to: OutboxEntry.State) -> Bool {
        switch (from, to) {
        case (.local, .sent), (.queuedOffline, .sent): true
        case (.local, .queuedOffline), (.sent, .queuedOffline), (.failed, .queuedOffline): true
        case (.sent, .local), (.failed, .local): true
        case (.local, .accepted), (.sent, .accepted), (.queuedOffline, .accepted), (.failed, .accepted): true
        case (_, .done): from != .done
        case (_, .failed): from != .done && from != .failed
        default: false
        }
    }

    private mutating func move(_ i: Int, to s: OutboxEntry.State, now: Date) {
        guard Self.allows(entries[i].state, s) else { return }
        entries[i].state = s
        entries[i].stateAt = now
    }

    private mutating func accept(_ i: Int, now: Date) {
        if entries[i].state == .failed { entries[i].reason = nil }   // a late ack: the Mac did get it
        move(i, to: .accepted, now: now)
    }

    /// The Mac said no. "Already answered" isn't a failure: the prompt is closed, which is what the tap was for.
    private mutating func refused(_ i: Int, _ reason: String?, now: Date) {
        if DeliveryIssue(reason: reason)?.isBenign == true { move(i, to: .done, now: now) }
        else { fail(i, reason ?? Self.reasonRefused, now: now) }
    }

    private mutating func fail(_ i: Int, _ reason: String, now: Date) {
        guard Self.allows(entries[i].state, .failed) else { return }
        entries[i].reason = reason
        move(i, to: .failed, now: now)
    }
}
