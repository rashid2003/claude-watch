import Foundation
import WatchProtocol

/// A tool call in the main transcript that has no result yet.
public struct OpenToolUse: Sendable, Hashable {
    public var id: String
    public var name: String
    public var fields: [String: String]   // top-level string inputs (+ "question" for AskUserQuestion)
    public var at: Date
    /// AskUserQuestion's questions and options.
    public var questions: [PromptQuestion]?
    public init(id: String, name: String, fields: [String: String], at: Date, questions: [PromptQuestion]? = nil) {
        self.id = id; self.name = name; self.fields = fields; self.at = at; self.questions = questions
    }

    /// From a tool call's raw input.
    public init(id: String, name: String, input: [String: Any], at: Date) {
        var fields = input.compactMapValues { $0 as? String }
        let questions = name == "AskUserQuestion" ? PromptQuestion.parse(input) : nil
        if let q = questions?.first?.question { fields["question"] = q }
        self.init(id: id, name: name, fields: fields, at: at, questions: questions)
    }
}

/// Works out whether a desktop chat is waiting on you. The desktop app keeps its permission prompts
/// in memory only, so this looks at what it leaves behind: a tool call with no result, a transcript
/// that has gone quiet, and no process started for the tool.
public enum PromptDetector {
    static let quiet: TimeInterval = 4

    /// The oldest unanswered tool call of the current turn, from the last 256 KB of the transcript.
    public static func openToolUse(url: URL) -> OpenToolUse? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        let window: UInt64 = 256 * 1024
        try? h.seek(toOffset: size > window ? size - window : 0)
        var data = (try? h.readToEnd()) ?? Data()
        if size > window, let nl = data.firstIndex(of: 0x0A) { data = data[data.index(after: nl)...] }

        var open: [(OpenToolUse)] = []
        for raw in data.split(separator: 0x0A) {
            let line = Data(raw)
            guard line.count < 262_144 || line.range(of: Data("\"tool_result\"".utf8)) != nil else { continue }
            if line.count >= 262_144 {
                // Huge results: drop the matching use without a full parse.
                open.removeAll { line.range(of: Data("\"tool_use_id\":\"\($0.id)\"".utf8)) != nil }
                continue
            }
            guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                  let type = obj["type"] as? String, type == "user" || type == "assistant",
                  obj["isSidechain"] as? Bool != true, obj["isMeta"] as? Bool != true else { continue }
            let msg = obj["message"] as? [String: Any] ?? [:]
            let at = (obj["timestamp"] as? String).flatMap(TranscriptScanner.parseISO) ?? Date()
            if obj["isApiErrorMessage"] as? Bool == true { open.removeAll(); continue }
            if msg["content"] is String { if type == "user" { open.removeAll() }; continue }
            for block in (msg["content"] as? [[String: Any]]) ?? [] {
                switch block["type"] as? String {
                case "tool_use" where type == "assistant":
                    guard let id = block["id"] as? String else { continue }
                    open.append(OpenToolUse(id: id, name: block["name"] as? String ?? "Tool",
                                            input: block["input"] as? [String: Any] ?? [:], at: at))
                case "tool_result" where type == "user":
                    let id = block["tool_use_id"] as? String
                    open.removeAll { $0.id == id }
                case "text" where type == "user":
                    open.removeAll()   // a new prompt
                default: continue
                }
            }
        }
        return open.first
    }

    /// Whether an unanswered tool call is waiting on the user rather than still running.
    /// `childStarts` are the start times of the chat's CLI process's children.
    public static func isWaiting(_ t: OpenToolUse, transcriptMtime: Date, childStarts: [Date], now: Date) -> Bool {
        let age = now.timeIntervalSince(t.at)
        if t.name == "AskUserQuestion" || t.name == "ExitPlanMode" { return true }
        guard now.timeIntervalSince(transcriptMtime) >= quiet else { return false }
        if childStarts.contains(where: { $0 >= t.at.addingTimeInterval(-1) }) { return false }
        switch t.name {
        case "Agent", "Task": return false                 // runs in-process for as long as it likes
        case "WebFetch", "WebSearch": return age >= 25
        default: return t.name.hasPrefix("mcp__") ? age >= 20 : age >= quiet
        }
    }

    /// Whether the phone can only look at a prompt found in a transcript. Desktop windows have a button
    /// for every answer. A live terminal takes keys: a permission, or one single-choice question (the
    /// prompt hook answers the rest, and replaces this copy when it's on). Nil: answerable, as older Macs sent it.
    public static func viewOnly(_ p: PendingPrompt, session s: SessionInfo) -> Bool? {
        if s.isTerminalChat {
            guard s.openInTerminal == true else { return true }
            if p.kind == .permission { return false }
            guard !p.isPlan, let qs = p.questions, qs.count == 1, !qs[0].multiSelect else { return true }
            return false
        }
        if p.kind == .permission { return nil }
        return p.isPlan || p.questions != nil ? false : true
    }

    /// Why the phone can only look at a prompt found in a transcript (nil: it can answer it). The Mac app may
    /// say more about a terminal chat's question from what its prompt hook saw (`PromptBroker.hookReason`).
    public static func viewOnlyReason(_ p: PendingPrompt, session s: SessionInfo) -> String? {
        guard !p.isAnswerable else { return nil }
        if s.isTerminalChat {
            guard s.openInTerminal == true else { return ViewOnlyReason.terminalClosed }
            return p.isPlan ? ViewOnlyReason.terminalPlan : ViewOnlyReason.terminalKeys
        }
        return p.kind == .question && !p.isPlan && p.questions == nil ? ViewOnlyReason.unreadQuestion : nil
    }

    public static func prompt(for s: SessionInfo, tool t: OpenToolUse, source: PendingPrompt.Source = .desktop) -> PendingPrompt {
        let question = t.name == "AskUserQuestion" || t.name == "ExitPlanMode"
        let summary: String
        var detail: String?
        func short(_ path: String) -> String { path.split(separator: "/").suffix(2).joined(separator: "/") }
        switch t.name {
        case "Bash":
            let cmd = t.fields["command"] ?? ""
            summary = t.fields["description"].map { "\($0): \(cmd.prefix(100))" } ?? String(cmd.prefix(120))
            detail = cmd
        case "Edit", "MultiEdit", "Write", "Read", "NotebookEdit":
            let path = t.fields["file_path"] ?? t.fields["notebook_path"] ?? ""
            summary = "\(t.name) \(short(path))"
            detail = path
        case "AskUserQuestion":
            let more = (t.questions?.count ?? 0) > 1 ? " (+\(t.questions!.count - 1) more)" : ""
            summary = (t.fields["question"] ?? "Claude has a question") + more
        case "ExitPlanMode": summary = "Claude proposed a plan"; detail = t.fields["plan"]
        default:
            summary = ChatFeed.oneLiner(tool: t.name, input: t.fields)
            detail = t.fields.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n")
        }
        return PendingPrompt(id: s.id + "/" + t.id, chatId: s.id, profileId: s.profileId, chatTitle: s.title,
                             toolName: t.name, summary: summary, detail: detail.map { String($0.prefix(4096)) },
                             source: source, kind: question ? .question : .permission, at: t.at,
                             canAllowAlways: !question, questions: t.questions)
    }
}
