import Foundation
#if canImport(WatchProtocol)
import WatchProtocol
#endif

// What the screens draw over the Mac's state while the phone's own actions are on their way (design doc section 5):
// an answered prompt collapses to "✓ allowed" in the same frame as the tap, a sent reply shows as a bubble at once,
// and an answered question never comes back, even while an older Mac still lists it for a moment. Pure functions over
// the `Outbox` entries and the state, so they're tested on macOS (iOS/Tests/run-live-tests.sh).

/// An answered prompt kept hidden for a while after its outbox entry is gone: the Mac (older ones especially) can
/// list it, or a detector copy of the same question, for a few more seconds.
struct PromptTombstone: Codable, Hashable, Sendable {
    var chatId: String
    var promptId: String
    var toolUseId: String?
    /// A question or plan: a look-alike copy under another id is hidden too (older Macs re-add one, 0–15 s).
    var question: Bool
    var toolName: String
    var summary: String
    /// The answered prompt's own `at`: a copy asked after the answer is a new question and shows.
    var promptAt: Date
    /// When the answer went through.
    var at: Date
}

enum Overlay {
    /// How long an answered prompt's id (and tool use id) stays hidden.
    static let tombstoneLifetime: TimeInterval = 60
    /// How long a look-alike copy of an answered question stays hidden.
    static let lookalikeLifetime: TimeInterval = 20
    /// A delivered reply's bubble waits this long at most for the transcript line that replaces it.
    static let replyLinger: TimeInterval = 30
    /// Clock skew allowed between the phone's tap and the Mac's timestamp on the transcript line.
    static let replySkew: TimeInterval = 120

    /// The tool use id in a prompt id of the form `chatId:toolUseId` (design doc 4.6), else nil.
    static func toolUseId(promptId: String, chatId: String) -> String? {
        let p = MacScope.raw(promptId), prefix = MacScope.raw(chatId) + ":"
        guard p.hasPrefix(prefix), p.count > prefix.count else { return nil }
        return String(p.dropFirst(prefix.count))
    }

    // MARK: Prompt cards

    /// How a prompt card draws.
    enum Card: Equatable {
        /// The prompt with its buttons.
        case normal
        /// Collapsed to "✓ allowed" while the answer travels; `state` drives the small glyph.
        case sent(label: String, denied: Bool, state: OutboxEntry.State)
        /// The answer didn't go through: the full card again, with the reason.
        case failed(reason: String, cid: String)
    }

    /// "allowed", "always allowed", "answered", "plan approved", "denied", "skipped", "kept planning".
    static func answerLabel(_ c: LiveCommand, prompt: PendingPrompt?) -> (text: String, denied: Bool) {
        let decision = c.b?["decision"]?.string.flatMap(PromptDecision.init(rawValue:)) ?? .allow
        let answered: Bool = if case .object? = c.b?["answers"] { true } else { false }
        let plan = prompt?.isPlan ?? false, question = prompt?.kind == .question
        switch decision {
        case .deny: return (plan ? "kept planning" : question ? "skipped" : "denied", true)
        case .allowAlways: return ("always allowed", false)
        case .allow: return (answered ? "answered" : plan ? "plan approved" : question ? "answered" : "allowed", false)
        }
    }

    private static func answerParts(_ e: OutboxEntry) -> (chat: String, prompt: String, toolUse: String?)? {
        if case .answer(let c, let p, let t) = e.effect { return (c, p, t) }
        return nil
    }

    /// The newest answer entry for this prompt (by id, or by its tool use id in the same chat).
    static func answerEntry(for p: PendingPrompt, in entries: [OutboxEntry]) -> OutboxEntry? {
        let tool = toolUseId(promptId: p.id, chatId: p.chatId)
        return entries.last { e in
            guard let a = answerParts(e) else { return false }
            return a.prompt == p.id || (tool != nil && a.toolUse == tool && a.chat == p.chatId)
        }
    }

    static func card(for p: PendingPrompt, in entries: [OutboxEntry]) -> Card {
        guard let e = answerEntry(for: p, in: entries) else { return .normal }
        switch e.state {
        case .failed: return .failed(reason: e.reason ?? Outbox.reasonRefused, cid: e.cid)
        case .done: return .normal   // `visible` leaves it out
        case .local, .sent, .accepted, .queuedOffline:
            let l = answerLabel(e.command, prompt: p)
            return .sent(label: l.text, denied: l.denied, state: e.state)
        }
    }

    /// The Mac's prompts minus the answered ones it still lists: done answers, tombstones (by id or tool use id), and
    /// look-alike copies of an answered question asked no later than it. A prompt with a pending or failed answer
    /// stays (its card shows that); another copy of it (same tool use id, other id) doesn't.
    /// `prompt(cid)`: the prompt an answer was for, as it was when tapped (for look-alikes of answers on their way).
    static func visible(_ prompts: [PendingPrompt], entries: [OutboxEntry], tombstones: [PromptTombstone],
                        prompt: (String) -> PendingPrompt? = { _ in nil }, now: Date) -> [PendingPrompt] {
        var hiddenIds = Set<String>(), hiddenTools = Set<String>(), keep = Set<String>()
        var lookalikes = tombstones.filter { $0.question && now.timeIntervalSince($0.at) < lookalikeLifetime }
        for e in entries {
            guard let a = answerParts(e) else { continue }
            if e.state != .failed, let p = prompt(e.cid), p.kind == .question,
               let t = tombstone(for: e, prompt: p, now: now) { lookalikes.append(t) }
            if e.state == .done {
                hiddenIds.insert(a.prompt)
                if let t = a.toolUse { hiddenTools.insert(a.chat + "\u{0}" + t) }
            } else if e.state != .failed {
                keep.insert(a.prompt)
                if let t = a.toolUse { hiddenTools.insert(a.chat + "\u{0}" + t) }
            } else {
                keep.insert(a.prompt)
            }
        }
        let live = tombstones.filter { now.timeIntervalSince($0.at) < tombstoneLifetime }
        for t in live {
            hiddenIds.insert(t.promptId)
            if let tu = t.toolUseId { hiddenTools.insert(t.chatId + "\u{0}" + tu) }
        }
        return prompts.filter { p in
            if keep.contains(p.id) { return true }
            if hiddenIds.contains(p.id) { return false }
            if let tu = toolUseId(promptId: p.id, chatId: p.chatId), hiddenTools.contains(p.chatId + "\u{0}" + tu) { return false }
            if p.kind == .question, lookalikes.contains(where: { t in
                t.chatId == p.chatId && t.toolName == p.toolName && t.summary == p.summary && p.at <= t.promptAt.addingTimeInterval(1)
            }) { return false }
            return true
        }
    }

    static func tombstone(for e: OutboxEntry, prompt: PendingPrompt?, now: Date) -> PromptTombstone? {
        guard let a = answerParts(e) else { return nil }
        return PromptTombstone(chatId: a.chat, promptId: a.prompt, toolUseId: a.toolUse ?? prompt.flatMap { toolUseId(promptId: $0.id, chatId: $0.chatId) },
                               question: prompt?.kind == .question, toolName: prompt?.toolName ?? "",
                               summary: prompt?.summary ?? "", promptAt: prompt?.at ?? e.createdAt, at: now)
    }

    // MARK: Replies

    static func normalized(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// The Mac already shows this reply: a user line with its text in the open transcript (no earlier than the tap,
    /// give or take clock skew), or a reply queued on the Mac with it.
    static func isShown(_ e: OutboxEntry, messages: [ChatMessage], queued: [QueuedReply]) -> Bool {
        guard case .reply(let chat, let text) = e.effect else { return false }
        let t = normalized(text)
        if queued.contains(where: { $0.chatId == chat && normalized($0.text) == t }) { return true }
        let since = e.createdAt.addingTimeInterval(-replySkew)
        return messages.reversed().prefix(60).contains { $0.kind == .user && $0.at >= since && normalized($0.text) == t }
    }

    /// The reply bubbles to draw at the end of a chat's transcript, oldest first: every reply entry for the chat that
    /// the Mac's side doesn't show yet (failed ones too, in red).
    static func bubbles(chat: String, entries: [OutboxEntry], messages: [ChatMessage], queued: [QueuedReply]) -> [OutboxEntry] {
        entries.filter { e in
            guard case .reply(let c, _) = e.effect, c == chat else { return false }
            return e.state == .failed || !isShown(e, messages: messages, queued: queued)
        }
    }

    // MARK: Housekeeping

    /// Accepted commands whose effect the Mac's state already shows, though no frame named their cid (a Mac that
    /// doesn't tag causes, or a REST command): the answered prompt is gone (and no copy with its tool use id is
    /// left), the stopped chat no longer works, the reply's line or queued copy is there. They count as done.
    static func settled(_ entries: [OutboxEntry], prompts: [PendingPrompt], working: Set<String>,
                        messages: [ChatMessage], queued: [QueuedReply]) -> [String] {
        entries.compactMap { e in
            guard e.state == .accepted else { return nil }
            switch e.effect {
            case .answer(let chat, let pid, let tool):
                let open = prompts.contains { p in
                    p.id == pid || (tool != nil && p.chatId == chat && toolUseId(promptId: p.id, chatId: p.chatId) == tool)
                }
                return open ? nil : e.cid
            case .stop(let chat):
                return working.contains(chat) ? nil : e.cid
            case .reply:
                return isShown(e, messages: messages, queued: queued) ? e.cid : nil
            case .other:
                return nil
            }
        }
    }

    struct Sweep: Equatable {
        /// Entries whose overlay has nothing left to show.
        var dismiss: [String] = []
        /// Answered prompts to keep hidden a while longer.
        var tombstones: [PromptTombstone] = []
    }

    /// What to clear out after a change: done answers become tombstones; done replies go once the transcript (or the
    /// Mac's queue) shows them, when their chat isn't open, or after `replyLinger`; done stops and others go at once.
    /// `prompt(cid)`: the prompt an answer was for, as it was when tapped.
    static func sweep(_ entries: [OutboxEntry], openChat: String?, messages: [ChatMessage], queued: [QueuedReply],
                      prompt: (String) -> PendingPrompt?, now: Date) -> Sweep {
        var s = Sweep()
        for e in entries where e.state == .done {
            switch e.effect {
            case .answer:
                s.dismiss.append(e.cid)
                if let t = tombstone(for: e, prompt: prompt(e.cid), now: now) { s.tombstones.append(t) }
            case .reply(let chat, _):
                if chat != openChat || isShown(e, messages: messages, queued: queued)
                    || now.timeIntervalSince(e.stateAt) >= replyLinger {
                    s.dismiss.append(e.cid)
                }
            case .stop, .other:
                s.dismiss.append(e.cid)
            }
        }
        return s
    }

    /// The chat's activity as the phone shows it: "stopping…" while a stop is on its way and the chat still works;
    /// "working" after an answer or reply until the Mac says otherwise.
    enum Shown: Equatable { case mac, working, stopping }

    static func shown(chat: String, working: Bool, entries: [OutboxEntry]) -> Shown {
        var answering = false
        for e in entries where e.isPending && e.state != .queuedOffline && e.effect.chatId == chat {
            switch e.effect {
            case .stop: if working { return .stopping }
            case .answer, .reply: answering = true
            case .other: break
            }
        }
        return answering && !working ? .working : .mac
    }
}
