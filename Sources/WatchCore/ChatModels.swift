import Foundation
import WatchProtocol

/// The model and effort picked on the phone for chats that are already going. Claude Code keeps them per run, not per
/// chat, so Session Watch remembers them and gives them to every run it starts for the chat (`SessionInfo.modelChoice`).
public final class ChatModelStore: @unchecked Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var choice: ModelChoice
        public var at: Date
        /// Still to be typed into the chat's open terminal (`TerminalModelSwitch`).
        public var toType: Bool
    }

    /// Claude Code's own note of the switch we typed is a moment newer than our entry.
    static let slack: TimeInterval = 5
    private let url: URL
    private let lock = NSLock()
    private var entries: [String: Entry]

    public init(url: URL = Paths.support.appendingPathComponent("chat-models.json")) {
        self.url = url
        entries = (try? Data(contentsOf: url)).flatMap { try? JSONCoder.decoder.decode([String: Entry].self, from: $0) } ?? [:]
    }

    public func entry(_ id: String) -> Entry? { lock.withLock { entries[id] } }
    public var toType: [String] { lock.withLock { entries.filter(\.value.toType).map(\.key).sorted() } }

    /// Fields `choice` leaves open keep what was picked before.
    public func set(_ choice: ModelChoice, for id: String, toType: Bool, now: Date = Date()) {
        change { $0[id] = Entry(choice: choice.over($0[id]?.choice), at: now, toType: toType) }
    }

    /// The terminal took `entry`. A newer pick made meanwhile stays to be typed.
    public func typed(_ id: String, _ entry: Entry, now: Date = Date()) {
        change { if $0[id] == entry { $0[id]?.toType = false; $0[id]?.at = now } }
    }

    public func remove(_ id: String) { change { $0[id] = nil } }

    /// The chat's entry, dropped when `/model` or `/effort` was used on the Mac after it (`changedAt`): the newer wins.
    public func current(_ id: String, changedAt: Date?) -> Entry? {
        guard let e = entry(id) else { return nil }
        if !e.toType, let changedAt, changedAt > e.at.addingTimeInterval(Self.slack) { remove(id); return nil }
        return e
    }

    private func change(_ body: (inout [String: Entry]) -> Void) {
        lock.withLock {
            var next = entries
            body(&next)
            guard next != entries else { return }
            entries = next
            if let d = try? JSONCoder.encoder.encode(next) { try? d.write(to: url, options: .atomic); chmod(url.path, 0o600) }
        }
    }
}

/// Switches the model and effort of a `claude` open in a terminal by typing `/model` and `/effort` into it.
///
/// Claude Code also saves what is typed there as the default of every new chat on that login. The phone asked about one
/// chat, so the settings file is put back afterwards; the open chat keeps its new model (it reads the file at start).
public struct TerminalModelSwitch {
    /// Types one line into the chat's terminal and presses return.
    var type: (String) -> Result<String, RetryError>
    /// The config dir's `settings.json`.
    var settings: URL
    /// The chat's transcript, where Claude Code notes what each command did.
    var transcript: URL
    var timeout: TimeInterval

    public init(settings: URL, transcript: URL, timeout: TimeInterval = 8, type: @escaping (String) -> Result<String, RetryError>) {
        self.settings = settings.resolvingSymlinksInPath(); self.transcript = transcript; self.timeout = timeout; self.type = type
    }

    public static let noTranscript = RetryError(message: "The chat's transcript wasn't found on the Mac", permanent: true)
    static let keys = ["model", "effortLevel", "modelSettings"]

    public func run(_ choice: ModelChoice) -> Result<String, RetryError> {
        let before = try? Data(contentsOf: settings)
        defer { restore(before) }
        // The model first: Claude Code keeps an effort per model.
        for line in [choice.model.map { "/model " + $0 }, choice.effort.map { "/effort " + $0 }].compactMap({ $0 }) {
            let offset = FileStat.get(transcript.path)?.size ?? 0
            if case .failure(let e) = type(line) { return .failure(e) }
            guard let said = answer(after: UInt64(offset)) else {
                return .failure(RetryError(message: "Typed \(line) in the terminal, but Claude didn't confirm it. Check the chat on the Mac", permanent: true))
            }
            guard Self.accepted(said) else { return .failure(RetryError(message: "Claude didn't switch: \(said)", permanent: true)) }
        }
        return .success("Switched to \(choice.label)")
    }

    static func accepted(_ said: String) -> Bool {
        ["Set model to", "Kept model as", "Set effort level to"].contains { said.hasPrefix($0) }
    }

    /// The first command output written to the transcript past `offset`.
    private func answer(after offset: UInt64) -> String? {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if let h = try? FileHandle(forReadingFrom: transcript) {
                defer { try? h.close() }
                try? h.seek(toOffset: offset)
                let text = String(decoding: (try? h.readToEnd()) ?? Data(), as: UTF8.self)
                for line in text.split(separator: "\n") { if let said = Self.output(in: Data(line.utf8)) { return said } }
            }
            if Date() >= deadline { return nil }
            Thread.sleep(forTimeInterval: 0.15)
        }
    }

    /// What a `/model` or `/effort` printed, from its transcript line; nil for other lines.
    static func output(in line: Data) -> String? {
        guard line.range(of: Data("<local-command-stdout>".utf8)) != nil,
              let d = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let c = d["content"] as? String ?? (d["message"] as? [String: Any])?["content"] as? String,
              let a = c.range(of: "<local-command-stdout>") else { return nil }
        let end = c.range(of: "</local-command-stdout>")?.lowerBound ?? c.endIndex
        return String(c[a.upperBound..<max(a.upperBound, end)])
            .replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Puts back the default model and effort. The file's own bytes when nothing else changed in it meanwhile, else only
    /// those keys.
    func restore(_ before: Data?) {
        guard let now = try? Data(contentsOf: settings), now != before,
              let new = (try? JSONSerialization.jsonObject(with: now)) as? [String: Any] else { return }
        let old: [String: Any]
        if let before {
            guard let o = (try? JSONSerialization.jsonObject(with: before)) as? [String: Any] else { return }
            old = o
        } else { old = [:] }
        func rest(_ d: [String: Any]) -> NSDictionary { d.filter { !Self.keys.contains($0.key) } as NSDictionary }
        var out = before
        if before == nil || !rest(old).isEqual(rest(new)) {
            var merged = new
            for k in Self.keys { merged[k] = old[k] }
            out = try? JSONSerialization.data(withJSONObject: merged, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        }
        guard let out else { return }
        let mode = (try? FileManager.default.attributesOfItem(atPath: settings.path))?[.posixPermissions]
        try? out.write(to: settings, options: .atomic)
        if let mode { try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: settings.path) }
    }
}
