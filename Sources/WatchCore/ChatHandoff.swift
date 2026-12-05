import Foundation

/// Continues a chat under another account: copies its transcript into that account's `claude` config dir under a
/// fresh session id (the source is never touched), so `claude --resume <new id>` there picks it up.
public enum TranscriptCopier {
    public struct Copy: Equatable, Sendable {
        public var newSessionId: String
        public var target: URL
    }

    /// Copies `source` (`<dir>/projects/<key>/<old>.jsonl`) to `<toConfigDir>/projects/<key>/<new>.jsonl`, rewriting
    /// `sessionId` on every record, plus its sidecar folder (`<old>/`, subagent transcripts) when there is one.
    /// Writes a new file, never a hard link: terminal transcripts are often links into the desktop store.
    public static func copy(source: URL, oldSessionId: String, toConfigDir: URL,
                            newSessionId: String = UUID().uuidString.lowercased()) -> Result<Copy, RetryError> {
        let fm = FileManager.default
        guard fm.fileExists(atPath: source.path) else {
            return .failure(RetryError(message: "The chat's transcript wasn't found on the Mac", permanent: true))
        }
        let key = source.deletingLastPathComponent().lastPathComponent   // keep Claude Code's own folder name
        let folder = toConfigDir.appendingPathComponent("projects").appendingPathComponent(key)
        let target = folder.appendingPathComponent(newSessionId + ".jsonl")
        guard !fm.fileExists(atPath: target.path) else {
            return .failure(RetryError(message: "A transcript with that id already exists", permanent: true))
        }
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let data = try Data(contentsOf: source)
            let out = rewrite(data, from: oldSessionId, to: newSessionId)
            let tmp = folder.appendingPathComponent("." + newSessionId + ".jsonl.tmp")
            try out.write(to: tmp)
            try fm.moveItem(at: tmp, to: target)
            let side = source.deletingLastPathComponent().appendingPathComponent(oldSessionId)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: side.path, isDirectory: &isDir), isDir.boolValue {
                try? fm.copyItem(at: side, to: folder.appendingPathComponent(newSessionId))
            }
        } catch {
            return .failure(RetryError(message: "Couldn't copy the chat: \(error.localizedDescription)"))
        }
        return .success(Copy(newSessionId: newSessionId, target: target))
    }

    /// Each JSON line whose `sessionId` is `old` gets `new`; other lines (and lines that aren't JSON) stay as they are.
    static func rewrite(_ data: Data, from old: String, to new: String) -> Data {
        var out = Data()
        out.reserveCapacity(data.count + 64)
        let lines = data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
        for (i, line) in lines.enumerated() {
            if i > 0 { out.append(UInt8(ascii: "\n")) }
            guard line.contains(UInt8(ascii: "{")),
                  var o = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  o["sessionId"] as? String == old else { out.append(contentsOf: line); continue }
            o["sessionId"] = new
            if let d = try? JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes]) {
                out.append(d)
            } else {
                out.append(contentsOf: line)
            }
        }
        return out
    }
}

/// Opens a new Terminal window that resumes a chat with the `claude` CLI.
public enum TerminalLaunch {
    /// `cd '<cwd>' && CLAUDE_CONFIG_DIR='<dir>' '<claude>' --resume '<id>'` (no config dir for `~/.claude`).
    public static func command(binary: String, cliSessionId: String, cwd: String, configDir: String?) -> String {
        var parts: [String] = []
        if !cwd.isEmpty { parts.append("cd " + quote(cwd) + " &&") }
        if let configDir { parts.append("CLAUDE_CONFIG_DIR=" + quote(configDir)) }
        parts += [quote(binary), "--resume", quote(cliSessionId)]
        return parts.joined(separator: " ")
    }

    /// Single-quoted for zsh/bash: `'` becomes `'\''`.
    static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    static let script = """
    on run argv
      tell application "Terminal"
        activate
        do script (item 1 of argv)
      end tell
      return "ok"
    end run
    """

    /// Runs `command` in a new Terminal window.
    public static func open(_ command: String) -> Result<String, RetryError> {
        let r = TerminalInjector.run("/usr/bin/osascript", ["-e", script, command])
        guard r.status == 0 else {
            return .failure(RetryError(message: "Couldn't open Terminal (allow Session Watch to control it in System Settings → Privacy → Automation)"))
        }
        return .success("Opened in a new Terminal window")
    }
}
