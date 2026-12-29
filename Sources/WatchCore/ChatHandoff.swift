import Foundation
import WatchProtocol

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

/// Opens a new terminal window (Terminal, iTerm2, or a tmux window) and types a command into it: resuming a chat,
/// starting a new one, or a command the phone sent.
public enum TerminalLaunch {
    public typealias Exec = @Sendable (String, [String]) -> (status: Int32, out: String)

    /// `cd '<cwd>' && CLAUDE_CONFIG_DIR='<dir>' '<claude>' --resume '<id>'` (no config dir for `~/.claude`).
    public static func command(binary: String, cliSessionId: String, cwd: String, configDir: String?,
                               model: ModelChoice? = nil) -> String {
        claude(binary: binary, args: ["--resume", quote(cliSessionId)] + (model?.arguments ?? []).map(quote), cwd: cwd, configDir: configDir)
    }

    /// `cd '<cwd>' && CLAUDE_CONFIG_DIR='<dir>' '<claude>' -- '<prompt>'`: an interactive chat that starts on the
    /// prompt (none: an empty chat). `--` keeps a prompt that starts with "-" from reading as a flag. `addDirs`
    /// (`--add-dir`): folders outside `cwd` the chat may read without asking (attachments).
    public static func newChat(binary: String, cwd: String, configDir: String?, prompt: String?, addDirs: [String] = [],
                               model: ModelChoice? = nil) -> String {
        let p = prompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let dirs = addDirs.isEmpty ? [] : ["--add-dir"] + addDirs.map(quote)
        return claude(binary: binary, args: (model?.arguments ?? []).map(quote) + dirs + (p.isEmpty ? [] : ["--", quote(p)]), cwd: cwd, configDir: configDir)
    }

    /// `cd '<cwd>' && <command>`: the command as typed, run in the folder.
    public static func inFolder(_ cwd: String, _ command: String) -> String {
        let c = command.trimmingCharacters(in: .whitespacesAndNewlines)
        return cwd.isEmpty ? c : "cd " + quote(cwd) + " && " + c
    }

    private static func claude(binary: String, args: [String], cwd: String, configDir: String?) -> String {
        var parts: [String] = []
        if !cwd.isEmpty { parts.append("cd " + quote(cwd) + " &&") }
        if let configDir { parts.append("CLAUDE_CONFIG_DIR=" + quote(configDir)) }
        parts += [quote(binary)] + args
        return parts.joined(separator: " ")
    }

    /// Single-quoted for zsh/bash: `'` becomes `'\''`.
    static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// Where a new window opens. The setting wins when it can work (tmux needs a running server); with no
    /// setting, iTerm2 when it's running, else Terminal.
    public static func pick(_ preference: TerminalApp?, itermRunning: Bool, tmuxRunning: Bool) -> TerminalApp {
        switch preference {
        case .tmux? where tmuxRunning: .tmux
        case .iterm2?: .iterm2
        case .terminal?: .terminal
        default: itermRunning ? .iterm2 : .terminal
        }
    }

    /// `pick` with what's running on this Mac now.
    public static func app(for preference: TerminalApp?) -> TerminalApp {
        let tmux = preference == .tmux ? TerminalInjector.findTmux() : nil
        return pick(preference, itermRunning: preference == nil && TerminalInjector.isRunning("iTerm2"),
                    tmuxRunning: tmux.map { TerminalInjector.run($0, ["has-session"]).status == 0 } ?? false)
    }

    static let terminalScript = """
    on run argv
      tell application "Terminal"
        activate
        do script (item 1 of argv)
      end tell
      return "ok"
    end run
    """

    static let itermScript = """
    on run argv
      tell application "iTerm2"
        activate
        set w to (create window with default profile)
        tell current session of w to write text (item 1 of argv)
      end tell
      return "ok"
    end run
    """

    /// Runs `command` in a new window of `app`. tmux: a new window in the most recent session, the command typed
    /// into its shell (so the window stays when it ends).
    public static func open(_ command: String, in app: TerminalApp = .terminal, exec: Exec = TerminalInjector.run,
                            tmuxPath: String? = TerminalInjector.findTmux()) -> Result<String, RetryError> {
        switch app {
        case .tmux:
            guard let tmux = tmuxPath else { return .failure(RetryError(message: "tmux isn't installed on the Mac")) }
            let w = exec(tmux, ["new-window", "-P", "-F", "#{pane_id}"])
            let pane = w.out.trimmingCharacters(in: .whitespacesAndNewlines)
            guard w.status == 0, !pane.isEmpty else {
                return .failure(RetryError(message: "tmux couldn't open a window (is a tmux session running?)"))
            }
            let r = exec(tmux, ["send-keys", "-t", pane, "-l", command])
            guard r.status == 0, exec(tmux, ["send-keys", "-t", pane, "Enter"]).status == 0 else {
                return .failure(RetryError(message: "tmux refused the command: \(r.out)"))
            }
            return .success("Opened in a new tmux window")
        case .terminal, .iterm2:
            let r = exec("/usr/bin/osascript", ["-e", app == .iterm2 ? itermScript : terminalScript, command])
            guard r.status == 0 else {
                return .failure(RetryError(message: "Couldn't open \(app.label) (allow Session Watch to control it in "
                                           + "System Settings → Privacy & Security → Automation)"))
            }
            return .success("Opened in a new \(app.label) window")
        }
    }
}
