import Foundation

// Which Claude model a chat runs on, and how hard it thinks (effort): shown in the chat, picked for a new one, and
// changed for a chat that is already going.

/// A model and effort picked on the phone. Nil fields: leave that one as it is (the account's default in a new chat).
public struct ModelChoice: Codable, Hashable, Sendable {
    /// What `claude --model` takes: an alias ("opus") or a full id ("claude-opus-5-6").
    public var model: String?
    /// What `claude --effort` takes: "low" … "max".
    public var effort: String?
    public var isEmpty: Bool { model == nil && effort == nil }

    public init(model: String? = nil, effort: String? = nil) { self.model = model; self.effort = effort }

    /// Nil when a field isn't something to put on a command line or type into a terminal (it comes from the network).
    public var checked: ModelChoice? {
        if let model, model.range(of: #"^[A-Za-z0-9][A-Za-z0-9._\-]{0,79}(\[[0-9a-z]{1,8}\])?$"#, options: .regularExpression) == nil { return nil }
        if let effort, !ModelCatalog.efforts.contains(effort) { return nil }
        return self
    }

    /// `--model opus --effort high`
    public var arguments: [String] { (model.map { ["--model", $0] } ?? []) + (effort.map { ["--effort", $0] } ?? []) }

    /// This choice with the fields it leaves open taken from `old`.
    public func over(_ old: ModelChoice?) -> ModelChoice { ModelChoice(model: model ?? old?.model, effort: effort ?? old?.effort) }

    /// "Opus · high effort"
    public var label: String {
        [model.map(ModelCatalog.name), effort.map { $0 + " effort" }].compactMap { $0 }.joined(separator: " · ")
    }
}

public struct ModelOption: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}

public enum ModelCatalog {
    /// Aliases, so each is always the newest model of its line that the Mac's `claude` knows.
    public static let models = [ModelOption(id: "opus", name: "Opus"), ModelOption(id: "fable", name: "Fable"),
                                ModelOption(id: "sonnet", name: "Sonnet"), ModelOption(id: "haiku", name: "Haiku")]
    public static let efforts = ["low", "medium", "high", "xhigh", "max"]

    /// "claude-opus-5-6" → "Opus 5.6", "claude-haiku-4-5-20251001" → "Haiku 4.5", "claude-opus-4-8[1m]" → "Opus 4.8 1M",
    /// "opus" → "Opus". Anything else as it is.
    public static func name(_ id: String) -> String {
        var s = id, suffix = ""
        if let b = s.firstIndex(of: "["), s.last == "]" {
            suffix = " " + s[s.index(after: b)..<s.index(before: s.endIndex)].uppercased()
            s = String(s[..<b])
        }
        if let m = models.first(where: { $0.id == s }) { return m.name + suffix }
        guard s.hasPrefix("claude-") else { return id }
        let parts = s.dropFirst("claude-".count).split(separator: "-").map(String.init).filter { !($0.count == 8 && Int($0) != nil) }
        let words = parts.filter { Int($0) == nil }, numbers = parts.filter { Int($0) != nil }
        guard !words.isEmpty else { return id }
        return words.map(\.capitalized).joined(separator: " ") + (numbers.isEmpty ? "" : " " + numbers.joined(separator: ".")) + suffix
    }

    /// The alias a full id belongs to ("claude-opus-5-6" → "opus"), to tick it in a picker.
    public static func alias(_ id: String?) -> String? {
        guard let id else { return nil }
        return models.first { $0.id == id || id.hasPrefix("claude-\($0.id)-") }?.id
    }
}

/// `POST /v1/chats/<id>/model`.
public struct SetModelBody: Codable, Sendable {
    public var requestId: String
    public var model: String?
    public var effort: String?
    public init(requestId: String = UUID().uuidString, choice: ModelChoice) {
        self.requestId = requestId; model = choice.model; effort = choice.effort
    }
    public var choice: ModelChoice { ModelChoice(model: model, effort: effort) }
}

extension SessionInfo {
    /// The model to show: the one picked but not answered with yet, else the last one that answered.
    public var shownModel: String? { modelWaiting == true ? modelChoice?.model ?? model : model }
    public var shownEffort: String? { modelWaiting == true ? modelChoice?.effort ?? effort : effort }
}
