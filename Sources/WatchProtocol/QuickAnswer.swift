import Foundation

/// A one-tap answer from the Lock Screen: a notification action or a Live Activity button.
///
/// Both send the same `POST /v1/chats/{id}/prompt` the app's prompt card sends; this maps the tap to its body.
public enum QuickAnswer: Hashable, Sendable {
    /// Allow a permission, approve a plan.
    case allow
    /// Deny a permission, keep planning.
    case deny
    /// The single-choice question's option at this index.
    case option(Int)

    // MARK: Notification actions

    /// The notification action identifier: `ALLOW`, `DENY`, `OPTION_0`…`OPTION_3`.
    public var actionId: String {
        switch self {
        case .allow: "ALLOW"
        case .deny: "DENY"
        case .option(let i): "OPTION_\(i)"
        }
    }

    public init?(actionId: String) {
        switch actionId {
        case "ALLOW": self = .allow
        case "DENY": self = .deny
        default:
            guard actionId.hasPrefix("OPTION_"), let i = Int(actionId.dropFirst(7)),
                  (0..<PendingPrompt.maxQuickOptions).contains(i) else { return nil }
            self = .option(i)
        }
    }

    /// The category of a notification with these options: one per distinct set of labels, so the same choice
    /// (say "Yes" / "No") reuses one and the list of registered categories stays short.
    public static func choiceCategory(options: [String]) -> String {
        // FNV-1a: stable across launches (Swift's `hashValue` isn't).
        var h: UInt64 = 0xcbf29ce484222325
        for b in options.joined(separator: "\u{1F}").utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return PushCategory.choice + "." + String(h, radix: 36)
    }

    // MARK: Live Activity buttons

    /// How a Live Activity button's intent carries it: `allow`, `deny`, `option:2`.
    public var token: String {
        switch self {
        case .allow: "allow"
        case .deny: "deny"
        case .option(let i): "option:\(i)"
        }
    }

    public init?(token: String) {
        switch token {
        case "allow": self = .allow
        case "deny": self = .deny
        default:
            guard token.hasPrefix("option:"), let i = Int(token.dropFirst(7)),
                  (0..<PendingPrompt.maxQuickOptions).contains(i) else { return nil }
            self = .option(i)
        }
    }

    // MARK: The answer to send

    /// What to send: an option becomes `allow` with question → label. Nil when this answer doesn't fit the
    /// question (no such option, no question text).
    public func body(question: String?, options: [String]?) -> (decision: PromptDecision, answers: [String: String]?)? {
        switch self {
        case .allow: return (.allow, nil)
        case .deny: return (.deny, nil)
        case .option(let i):
            guard let question, !question.isEmpty, let options, options.indices.contains(i) else { return nil }
            return (.allow, [question: options[i]])
        }
    }

    /// The answer for a pending prompt as the Mac lists it, checking it is one the Lock Screen may give:
    /// allow / deny for answerable permissions and plans, an option for a single-choice question.
    public func body(for p: PendingPrompt) -> (decision: PromptDecision, answers: [String: String]?)? {
        guard p.isAnswerable else { return nil }
        switch self {
        case .allow, .deny:
            guard p.kind == .permission || p.isPlan else { return nil }
            return body(question: nil, options: nil)
        case .option:
            guard let c = p.singleChoice else { return nil }
            return body(question: c.question, options: c.options)
        }
    }

    /// The answer from a Live Activity's copy of the prompt, or nil when that copy was trimmed (question text
    /// dropped to fit, a label clipped) and the full prompt has to be read from the Mac first.
    public func body(for a: LiveAsk) -> (decision: PromptDecision, answers: [String: String]?)? {
        switch (self, a.kind) {
        case (.allow, .permission), (.deny, .permission), (.allow, .plan), (.deny, .plan):
            return body(question: nil, options: nil)
        case (.option, .choice):
            guard let options = a.options, !options.contains(where: { $0.hasSuffix("…") }) else { return nil }
            return body(question: a.question, options: options)
        default:
            return nil
        }
    }
}
