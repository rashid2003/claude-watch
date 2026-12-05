import Foundation
import WatchProtocol

/// The outbox on disk (Application Support), so a reply typed offline or an answer on its way survives the app being
/// closed: queued replies go out at the next connect, and an answered question stays answered.
enum OutboxStore {
    struct Saved: Codable, Sendable {
        var outbox: Outbox
        var tombstones: [String: [PromptTombstone]]
    }

    private static var url: URL? {
        try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appending(path: "outbox.json")
    }

    static func load() -> Saved? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return try? WireCoder.decoder.decode(Saved.self, from: data)
    }

    static func save(_ s: Saved) {
        guard let url else { return }
        if s.outbox.entries.isEmpty && s.tombstones.isEmpty {
            try? FileManager.default.removeItem(at: url)
            return
        }
        guard let data = try? WireCoder.encoder.encode(s) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func clear() {
        if let url { try? FileManager.default.removeItem(at: url) }
    }
}
