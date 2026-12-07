import Foundation

/// The Mac's stable id: made once, kept in a file next to the paired devices. A phone paired with several Macs
/// tells them apart by it, and replaces its old pairing when the same Mac is paired again.
public enum MacIdentity {
    /// The id stored at `url`, creating it the first time. Falls back to a fresh (unsaved) id if the file can't be written.
    public static func load(at url: URL) -> String {
        if let s = try? String(contentsOf: url, encoding: .utf8) {
            let id = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if !id.isEmpty { return id }
        }
        let id = "mac-" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(16)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(id.utf8).write(to: url, options: .atomic)
        return id
    }
}
