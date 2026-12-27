import Foundation

/// Terminal `claude` chats archived from the phone. The CLI has no archive, so Session Watch keeps its own: an archived
/// chat leaves the lists (its transcript isn't touched) until it is used again.
public final class TerminalArchive: @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()
    private var at: [String: Date]

    public init(url: URL = Paths.support.appendingPathComponent("archived-terminal-chats.json")) {
        self.url = url
        at = (try? Data(contentsOf: url)).flatMap { try? JSONCoder.decoder.decode([String: Date].self, from: $0) } ?? [:]
    }

    /// `lastUsed`: the chat's newest message; one written after it was archived brings it back.
    public func contains(_ id: String, lastUsed: Date) -> Bool {
        lock.withLock { at[id].map { lastUsed <= $0 } ?? false }
    }

    public func set(_ archived: Bool, _ id: String, now: Date = Date()) throws {
        try lock.withLock {
            var next = at
            next[id] = archived ? now : nil
            try JSONCoder.encoder.encode(next).write(to: url, options: .atomic)
            chmod(url.path, 0o600)
            at = next
        }
    }
}
