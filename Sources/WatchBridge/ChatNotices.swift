import Foundation
import WatchProtocol

/// Which chats just finished or failed, from one snapshot to the next: any chat, whoever started its turn.
public struct ChatNoticeLedger: Sendable {
    public struct Notice: Sendable, Equatable {
        public var session: SessionStatus
        public var event: NotifyEvent   // .finished or .failed
    }

    private var last: [String: SessionStatus.Activity] = [:]
    private var primed = false

    public init() {}

    /// `used`: chats used from the phone; one of those that shows up already failed still counts.
    public mutating func update(_ s: Snapshot, used: Set<String> = []) -> [Notice] {
        var out: [Notice] = []
        let queued = Set(s.replies.map(\.chatId))
        for c in s.accounts.flatMap(\.sessions) {
            let before = last.updateValue(c.activity, forKey: c.id)
            guard primed, before != c.activity, !c.info.isArchived else { continue }
            // An open terminal session goes quiet after every command: nothing until the session itself ends.
            if c.info.isShell == true, c.info.openInTerminal == true { continue }
            switch c.activity {
            case .idle where before == .working || before == .waiting:
                if !queued.contains(c.id) { out.append(Notice(session: c, event: .finished)) }   // else it goes on by itself
            case .failed where before != nil || used.contains(c.id):
                out.append(Notice(session: c, event: .failed))
            default: break
            }
        }
        primed = true
        return out
    }
}

extension Device {
    public func option(_ o: NotifyOption) -> Bool { notify[o.rawValue] ?? o.standard }

    /// What this iPhone chose, with every option filled in: the phone offers the options a Mac names here.
    public var notifySettings: [String: Bool] {
        Dictionary(uniqueKeysWithValues: NotifyOption.allCases.map { ($0.rawValue, option($0)) }).merging(notify) { $1 }
    }

    /// Whether to tell this iPhone that a chat finished or failed. `used`: the chat was used from a phone lately.
    public func wants(_ n: ChatNoticeLedger.Notice, used: Bool, atMac: Bool) -> Bool {
        wants(n.event) && (used || !option(.mineOnly)) && !(atMac && option(.awayOnly))
    }
}

extension PushNote {
    /// The start of Claude's answer as plain words for a notification; nil when nothing is left of it.
    public static func preview(_ markdown: String) -> String? {
        var t = markdown
        for (find, with) in [(#"(?s)```.*?(```|$)"#, " "), (#"\[([^\]]*)\]\([^)]*\)"#, "$1"), (#"(?m)^\s*(#{1,6}|>|[-*+])\s+"#, ""),
                             (#"\*\*|__|`"#, ""), (#"\s+"#, " ")] {
            t = t.replacingOccurrences(of: find, with: with, options: .regularExpression)
        }
        t = t.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : t.count > 180 ? t.prefix(180).trimmingCharacters(in: .whitespaces) + "…" : t
    }
}
