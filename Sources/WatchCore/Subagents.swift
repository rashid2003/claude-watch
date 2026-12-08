import Foundation
import WatchProtocol

/// A chat's sub-agents as Claude Code leaves them on disk: `<project>/<session>/subagents/agent-<id>.jsonl`
/// (the sub-agent's own transcript, every line `isSidechain: true`, `sessionId` = the parent chat) next to
/// `agent-<id>.meta.json` (`agentType`, `description`, `toolUseId` = the parent's Agent / Task call,
/// `requestShape` foreground / background, `requestNonInteractive`, `finished` once it ends).
public enum Subagents {
    public struct Meta: Sendable, Equatable {
        /// The sub-agent id ("a6b108e3b300160d3").
        public var id: String
        /// The parent's Agent / Task tool_use id, when the meta file names it.
        public var toolUseId: String?
        public var description: String?
        public var type: String?
        /// Its prompts can't wait on you: Claude Code answers them itself (background and scripted agents).
        public var nonInteractive: Bool
        public var finished: Bool
        public var transcript: URL
        /// When its transcript last changed (nil: not written yet).
        public var mtime: Date?

        /// "Explore: Map the parser" / "Map the parser" / "Explore", what the phone shows as the asker.
        public var label: String { Subagents.label(description: description, type: type) }
    }

    /// "Explore: Map the parser", either part alone, or "sub-agent".
    public static func label(description: String?, type: String?) -> String {
        let d = description.flatMap { $0.isEmpty ? nil : WorkTracker.clip($0, 60) }
        let t = type.flatMap { $0.isEmpty || $0 == "general-purpose" ? nil : $0 }
        switch (t, d) {
        case let (t?, d?): return t + ": " + d
        case let (nil, d?): return d
        case let (t?, nil): return t
        default: return "sub-agent"
        }
    }

    /// The folder holding a chat's sub-agent transcripts.
    public static func dir(transcript main: URL) -> URL {
        main.deletingPathExtension().appendingPathComponent("subagents")
    }

    /// Every sub-agent of a chat, from its meta files (and transcripts without one, from older Claude Codes).
    public static func list(transcript main: URL) -> [Meta] {
        let dir = dir(transcript: main)
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return [] }
        var out: [String: Meta] = [:]
        for f in names where f.hasPrefix("agent-") && f.hasSuffix(".jsonl") {
            let id = String(f.dropFirst(6).dropLast(6))
            let url = dir.appendingPathComponent(f)
            var m = Meta(id: id, toolUseId: nil, description: nil, type: nil, nonInteractive: false, finished: false,
                         transcript: url, mtime: FileStat.mtime(url.path))
            if let data = fm.contents(atPath: dir.appendingPathComponent("agent-\(id).meta.json").path),
               let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                m.toolUseId = o["toolUseId"] as? String
                m.description = o["description"] as? String
                m.type = o["agentType"] as? String
                m.nonInteractive = o["requestNonInteractive"] as? Bool == true
                m.finished = o["finished"] as? Bool == true
            }
            out[id] = m
        }
        return out.values.sorted { ($0.mtime ?? .distantPast) < ($1.mtime ?? .distantPast) }
    }

    /// The sub-agent `key` names: its id, or the parent's Agent tool_use id. Nil when there is none.
    public static func find(transcript main: URL, key: String) -> Meta? {
        let all = list(transcript: main)
        return all.first { $0.id == key } ?? all.first { $0.toolUseId == key }
    }

    /// When a sub-agent of the chat last wrote its transcript, counting only files changed since `since`.
    /// A chat waiting on a foreground sub-agent writes nothing to its own transcript for as long as the
    /// sub-agent runs (38 minutes in one real chat): this is how the Mac knows it is still working.
    public static func lastWrite(transcript main: URL, since: Date) -> Date? {
        let dir = dir(transcript: main)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return nil }
        var newest: Date?
        for f in names where f.hasPrefix("agent-") && f.hasSuffix(".jsonl") {
            guard let m = FileStat.mtime(dir.appendingPathComponent(f).path), m >= since else { continue }
            if newest.map({ m > $0 }) ?? true { newest = m }
        }
        return newest
    }

    /// A page of one sub-agent's transcript, as chat messages (its prompt first). `cursor` is the index of the
    /// first message of the page after (nil: the newest page); the page's own `cursor` leads further back.
    public static func page(transcript url: URL, cursor: String?, limit: Int) -> MessagesPage {
        let data = (try? Data(contentsOf: url)) ?? Data()
        var p = ChatParser()
        p.trackWork = false
        p.sidechain = true
        data.forEachLine { line, _ in _ = p.consume(line) }
        let all = p.messages
        let end = min(cursor.flatMap(Int.init) ?? all.count, all.count)
        let start = max(0, end - max(1, limit))
        return MessagesPage(messages: Array(all[start..<end]), before: nil, cursor: start > 0 ? String(start) : nil)
    }
}

/// A sub-agent's tool call that waits on you, found by `PromptDetector.waiting`.
public struct WaitingTool: Sendable {
    public var tool: OpenToolUse
    /// The sub-agent that asks; nil for the chat's own call.
    public var agent: Subagents.Meta?
}
