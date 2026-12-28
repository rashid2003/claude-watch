import Foundation

/// A chat waiting on you, as the Live Activity lists it: enough to show it and answer it from the Lock Screen.
/// Part of `LiveLimits` (the activity's content state), so every string is kept short; `LiveLimits.fitted`
/// keeps the whole state under ActivityKit's 4 KB.
public struct LiveAsk: Codable, Hashable, Sendable, Identifiable {
    /// Which buttons it gets.
    public enum Kind: String, Codable, Sendable {
        case permission   // Allow / Deny
        case plan         // Approve / Keep planning
        case choice       // one button per option (`options`)
        case open         // can't be answered from the Lock Screen: Open

        /// A kind added later reads as `open`, so newer Macs don't break older widgets.
        public init(from decoder: Decoder) throws {
            self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .open
        }
    }

    public static let maxCount = 3
    static let titleLength = 40
    static let accountLength = 24
    static let summaryLength = 80
    static let optionLength = 24

    public var id: String          // the prompt id
    public var chat: String
    public var title: String
    public var account: String
    public var summary: String
    public var kind: Kind
    /// A single-choice question's option labels (at most 4), in order.
    public var options: [String]?
    /// The single-choice question's text: answers are keyed by it. Nil when it didn't fit in the content state;
    /// the phone then reads it from the Mac before answering.
    public var question: String?

    public init(id: String, chat: String, title: String, account: String, summary: String, kind: Kind,
                options: [String]? = nil, question: String? = nil) {
        self.id = id; self.chat = chat; self.title = title; self.account = account; self.summary = summary
        self.kind = kind; self.options = options; self.question = question
    }

    public init(_ p: PendingPrompt, account: String) {
        let choice = p.singleChoice
        let kind: Kind = !p.isAnswerable ? .open
            : p.kind == .permission ? .permission
            : p.isPlan ? .plan
            : choice != nil ? .choice : .open
        let summary = p.kind == .permission ? "\(p.toolName): \(p.summary)" : p.isPlan ? "Plan ready" : p.summary
        self.init(id: p.id, chat: p.chatId, title: Self.clip(p.chatTitle, Self.titleLength),
                  account: Self.clip(account, Self.accountLength), summary: Self.clip(summary, Self.summaryLength),
                  kind: kind, options: kind == .choice ? choice?.options.map { Self.clip($0, Self.optionLength) } : nil,
                  question: kind == .choice ? choice?.question : nil)
    }

    /// The prompts to show, most useful first: ones the Lock Screen can answer, then the longest waiting.
    public static func list(_ snap: Snapshot, max: Int = maxCount) -> [LiveAsk] {
        let sorted = snap.prompts.sorted { a, b in
            a.isAnswerable != b.isAnswerable ? a.isAnswerable : a.at < b.at
        }
        // One per chat: a chat shows its oldest prompt first, the next once that one is answered.
        var seen = Set<String>()
        let firsts = sorted.filter { seen.insert($0.chatId).inserted }
        return firsts.prefix(max).map { p in
            LiveAsk(p, account: LiveLimits.split(snap.account(forProfile: p.profileId)?.profile.name ?? "").title)
        }
    }

    static func clip(_ s: String, _ n: Int) -> String {
        let one = s.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return one.count <= n ? one : String(one.prefix(n - 1)) + "…"
    }
}

extension LiveLimits {
    /// The same state with this prompt answered (from a Live Activity button), until the Mac's next push lists
    /// what still waits.
    public func answered(_ promptId: String) -> LiveLimits {
        guard let asks, asks.contains(where: { $0.id == promptId }) else { return self }
        var l = self
        let left = asks.filter { $0.id != promptId }
        l.asks = left.isEmpty ? nil : left
        l.prompts = max(0, prompts - 1)
        return l
    }

    /// Room for the content state in a 4 KB Live Activity push, leaving space for the `aps` fields around it.
    public static let maxStateBytes = 3200
    /// The same for the sealed state (`PushSeal`), in characters.
    public static let maxSealedLength = 3400

    /// The same content, trimmed to fit `maxBytes` of JSON: first the long question texts go (the phone can
    /// look them up), then accounts past `fitAccounts` (a prompt you can answer beats a fifth meter), then asks
    /// from the end.
    public func fitted(maxBytes: Int = maxStateBytes) -> LiveLimits {
        var l = self
        /// Bytes of JSON; over the limit too when it wouldn't fit once sealed.
        func size() -> Int {
            guard let d = try? JSONEncoder().encode(l) else { return .max }
            return PushSeal.sealedLength(d) > Self.maxSealedLength ? max(d.count, maxBytes + 1) : d.count
        }
        if var asks = l.asks {
            for i in asks.indices.reversed() where asks[i].question != nil && size() > maxBytes {
                asks[i].question = nil
                l.asks = asks
            }
        }
        if size() > maxBytes, l.accounts.count > Self.fitAccounts {
            let kept = Self.keeping(Self.fitAccounts, of: l.accounts)
            l.hidden += l.accounts.count - kept.count
            l.accounts = kept
        }
        while size() > maxBytes, var asks = l.asks, !asks.isEmpty {
            asks.removeLast()
            l.asks = asks.isEmpty ? nil : asks
        }
        return l
    }
}
