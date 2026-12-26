import Foundation
import WatchProtocol

/// Terminal sessions the phone opens in a new terminal window on the Mac ("Run command"). Each one is an interactive
/// login shell under `script`, so the window shows it as usual while its output is recorded. The command the phone
/// sent (if any) runs first, then the shell stays open: the session lists as a terminal chat whose messages are the
/// first command and everything the session printed, and what the phone sends is typed into the window as a line
/// (the next command, a y/n answer, a password). It ends when the shell exits (`exit`, Ctrl-D) or the window closes.
///
/// Per run, in `Paths.commandRuns`: `<id>.json` (what runs, written before the window opens), `<id>.sh` (the
/// wrapper the window runs), `<id>.tty` (the window's tty and the wrapper's pid, from the wrapper), `<id>.shell`
/// (the session shell's own tty and pid, from inside `script`), `<id>.log` (everything the session printed),
/// `<id>.exit` (the shell's exit status, once it ends), and `<id>.open` (files opened with `open`, for the phone to
/// show), written by the function in `<id>.zsh`, which the session gets through `<id>.zdot`.
public enum CommandRuns {
    public static let idPrefix = "cmd-"
    /// Ended runs list this long after their last output.
    public static let window: TimeInterval = 24 * 3600
    /// Files of runs older than this are removed when a new one starts.
    public static let keep: TimeInterval = 7 * 86400
    /// A run whose window hasn't reported its tty after this didn't start.
    static let startGrace: TimeInterval = 30
    /// The output message carries at most this much of the end of the log.
    static let maxOutputBytes = 64 * 1024
    static let maxOutputLines = 400
    /// The latest files opened with `open` that show as rows.
    static let maxOpened = 20
    /// A shell session counts as working while it printed something this recently, else it sits idle at its prompt.
    public static let quietAfter: TimeInterval = 4

    public static func isId(_ id: String) -> Bool { id.hasPrefix(idPrefix) }

    public struct Run: Codable, Equatable, Sendable {
        public var id: String
        public var command: String
        public var cwd: String
        public var startedAt: Date
        /// The run keeps an interactive shell open after the command (nil: a one-shot run from an older build).
        public var shell: Bool?
        public var isShell: Bool { shell == true }
    }

    public struct State: Equatable, Sendable {
        public var run: Run
        /// The window's tty ("/dev/ttys012") once the wrapper started.
        public var tty: String?
        /// The wrapper's pid: the command runs under it.
        public var pid: Int32?
        /// A shell session's own tty (inside `script`) and the shell's pid: Ctrl-C goes to its foreground job.
        public var shellTTY: String?
        public var shellPid: Int32?
        public var exitStatus: Int32?
        /// When it ended: the exit file's time, or the last output when the window went away mid-run.
        public var endedAt: Date?
        public var outputAt: Date?
        public var isRunning: Bool
        public var lastActivityAt: Date { max(run.startedAt, outputAt ?? .distantPast, endedAt ?? .distantPast) }
    }

    // MARK: Starting

    /// Writes the run and its wrapper, and returns the run with the line the new window types. An empty command opens
    /// just the shell.
    public static func prepare(command: String, cwd: String, dir: URL = Paths.commandRuns, now: Date = Date()) throws -> (run: Run, line: String) {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        prune(dir: dir, now: now)
        let run = Run(id: idPrefix + UUID().uuidString.prefix(12).lowercased(),
                      command: command.trimmingCharacters(in: .whitespacesAndNewlines), cwd: cwd, startedAt: now, shell: true)
        try WireCoder.encoder.encode(run).write(to: dir.appendingPathComponent(run.id + ".json"), options: .atomic)
        try writeOpenFunction(run: run, dir: dir)
        let script = dir.appendingPathComponent(run.id + ".sh")
        try Data(wrapper(run: run, dir: dir).utf8).write(to: script, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        return (run, TerminalLaunch.inFolder(cwd, "/bin/zsh " + TerminalLaunch.quote(script.path)))
    }

    /// Notes the window's tty, then runs the session under `script` (output to the log, flushed as it comes): inside
    /// it, notes the session's own tty and pid, runs the command, and replaces itself with the user's login shell,
    /// which stays open for the next command. Records the shell's exit status when it ends.
    static func wrapper(run: Run, dir: URL) -> String {
        let q = TerminalLaunch.quote
        let path = dir.appendingPathComponent(run.id).path
        var inner = ["print -r -- \"$(tty) $$\" > " + q(path + ".shell")]
        inner.append("source " + q(path + ".zsh"))
        if !run.command.isEmpty { inner.append(run.command) }
        inner.append("if [[ \"${${SHELL:-/bin/zsh}:t}\" == zsh ]]; then export SESSION_WATCH_ZDOTDIR=\"${ZDOTDIR-}\" ZDOTDIR=" + q(path + ".zdot") + "; fi")
        inner.append("exec \"${SHELL:-/bin/zsh}\" -l")
        return """
        #!/bin/zsh
        # Session Watch: a terminal session opened from the iPhone. It shows in the chat list until the shell exits.
        base=\(q(path))
        print -r -- "$(tty) $$" > "$base.tty"
        \(run.command.isEmpty ? "" : "print -r -- " + q("$ " + run.command))
        /usr/bin/script -q -F "$base.log" /bin/zsh -c \(q(inner.joined(separator: "\n")))
        s=$?
        print -r -- "$s" > "$base.exit"

        """
    }

    /// `open` in the session shows files on the phone. The function reaches the login shell through a `ZDOTDIR` of
    /// ours: its `.zshenv` puts the user's own back before anything else, so zsh reads all of their files as usual
    /// (it looks `ZDOTDIR` up again for each one). A function, since a login shell puts /usr/bin first on the PATH.
    static func writeOpenFunction(run: Run, dir: URL) throws {
        let q = TerminalLaunch.quote
        let path = dir.appendingPathComponent(run.id).path
        try Data("""
        # Session Watch: `open <file>` shows it on the iPhone. `command open <file>` opens it on this Mac.
        function open {
          local f
          (( $# )) || { command open; return; }
          for f in "$@"; do
            if [[ $f == -* || ! -e $f || ${f:a} == *.app || $f == *$'\\n'* ]]; then command open "$@"; return; fi
          done
          for f in "$@"; do
            print -r -- "$(/bin/date +%s) ${f:a}" >> \(q(path + ".open"))
            print -r -- "Opened on your iPhone: ${f:t}"
          done
        }

        """.utf8).write(to: URL(fileURLWithPath: path + ".zsh"), options: .atomic)
        let zdot = URL(fileURLWithPath: path + ".zdot")
        try FileManager.default.createDirectory(at: zdot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Data("""
        if [[ -n $SESSION_WATCH_ZDOTDIR ]]; then export ZDOTDIR=$SESSION_WATCH_ZDOTDIR; else unset ZDOTDIR; fi
        unset SESSION_WATCH_ZDOTDIR
        source \(q(path + ".zsh"))
        [[ -r ${ZDOTDIR:-$HOME}/.zshenv ]] && source ${ZDOTDIR:-$HOME}/.zshenv

        """.utf8).write(to: zdot.appendingPathComponent(".zshenv"), options: .atomic)
    }

    /// Files opened with `open` in the session, oldest first.
    static func opened(_ id: String, dir: URL = Paths.commandRuns) -> [(at: Date, path: String)] {
        guard let t = try? String(contentsOf: dir.appendingPathComponent(id + ".open"), encoding: .utf8) else { return [] }
        return t.split(separator: "\n").compactMap { l in
            guard let sp = l.firstIndex(of: " "), let s = TimeInterval(l[..<sp]) else { return nil }
            return (Date(timeIntervalSince1970: s), String(l[l.index(after: sp)...]))
        }
    }

    /// What the phone may read from a session: the folder it started in and the one its shell is in now, files opened
    /// with `open`, and files whose full path it printed.
    public static func fileAccess(_ id: String, dir: URL = Paths.commandRuns) -> FileAccess {
        let s = state(id, dir: dir)
        let now = s?.isRunning == true ? s?.shellPid.flatMap(currentFolder) : nil
        return FileAccess(folders: [now, s?.run.cwd].compactMap { $0 }, record: isId(id) && !id.contains("/") ? dir.appendingPathComponent(id + ".log") : nil,
                          opened: opened(id, dir: dir).map(\.path))
    }

    static func currentFolder(of pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let p = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return p.isEmpty ? nil : p
    }

    /// Removes the files of runs started before `keep`.
    static func prune(dir: URL, now: Date) {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where name.hasPrefix(idPrefix) {
            let url = dir.appendingPathComponent(name)
            let at = (try? fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? now
            if now.timeIntervalSince(at) > keep { try? fm.removeItem(at: url) }
        }
    }

    // MARK: Reading

    public static func isAlive(_ pid: Int32) -> Bool { pid > 0 && (kill(pid, 0) == 0 || errno == EPERM) }

    public static func state(_ id: String, dir: URL = Paths.commandRuns, now: Date = Date(),
                             isAlive: (Int32) -> Bool = isAlive) -> State? {
        guard isId(id), !id.contains("/"),
              let data = try? Data(contentsOf: dir.appendingPathComponent(id + ".json")),
              let run = try? WireCoder.decoder.decode(Run.self, from: data) else { return nil }
        let base = dir.appendingPathComponent(id)
        var s = State(run: run, tty: nil, pid: nil, exitStatus: nil, endedAt: nil,
                      outputAt: mtime(base.appendingPathExtension("log")), isRunning: false)
        if let t = try? String(contentsOf: base.appendingPathExtension("tty"), encoding: .utf8) {
            let f = t.split(whereSeparator: \.isWhitespace)
            if f.count >= 2 { s.tty = String(f[0]).hasPrefix("/dev/") ? String(f[0]) : nil; s.pid = Int32(f[1]) }
        }
        if let t = try? String(contentsOf: base.appendingPathExtension("shell"), encoding: .utf8) {
            let f = t.split(whereSeparator: \.isWhitespace)
            if f.count >= 2 { s.shellTTY = String(f[0]).hasPrefix("/dev/") ? String(f[0]) : nil; s.shellPid = Int32(f[1]) }
        }
        let exitURL = base.appendingPathExtension("exit")
        if let e = try? String(contentsOf: exitURL, encoding: .utf8) {
            s.exitStatus = Int32(e.trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
            s.endedAt = mtime(exitURL)
        } else if let pid = s.pid {
            s.isRunning = isAlive(pid)
            if !s.isRunning { s.endedAt = s.outputAt ?? run.startedAt }
        } else {
            // The window is still opening, or it never ran the wrapper.
            s.isRunning = now.timeIntervalSince(run.startedAt) < startGrace
            if !s.isRunning { s.endedAt = run.startedAt }
        }
        return s
    }

    /// Runs still going, and those that ended within `window`, newest first.
    public static func all(dir: URL = Paths.commandRuns, now: Date = Date(), window: TimeInterval = window,
                           isAlive: (Int32) -> Bool = isAlive) -> [State] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { $0.hasPrefix(idPrefix) && $0.hasSuffix(".json") }
            .compactMap { state(String($0.dropLast(5)), dir: dir, now: now, isAlive: isAlive) }
            .filter { $0.isRunning || now.timeIntervalSince($0.lastActivityAt) < window }
            .sorted { $0.lastActivityAt > $1.lastActivityAt }
    }

    /// The run as a terminal chat filed under `profileId` / `accountUuid`. A shell session is titled by its first
    /// command, or by its folder when it opened with none.
    public static func info(_ s: State, accountUuid: String, profileId: String = Profile.terminalId) -> SessionInfo {
        var info = SessionInfo(id: s.run.id, cliSessionId: nil, priorCliSessionIds: [], profileId: profileId,
                               accountUuid: accountUuid, title: title(s.run), cwd: s.run.cwd, model: nil,
                               permissionMode: nil, lastActivityAt: s.lastActivityAt, isArchived: false, desktopError: nil,
                               desktopErrorAt: nil, hasPendingPermission: false, recordModifiedAt: s.lastActivityAt)
        info.isTerminal = true
        info.isCommand = true
        info.openInTerminal = s.isRunning ? true : nil
        info.isShell = s.run.isShell ? true : nil
        return info
    }

    static func title(_ run: Run) -> String {
        run.command.isEmpty ? "shell · " + ((run.cwd as NSString).lastPathComponent.isEmpty ? run.cwd : (run.cwd as NSString).lastPathComponent)
                            : "$ " + clip(run.command, 80)
    }

    /// A command run is working while it runs; a shell session only while it prints (else it waits at its prompt).
    public static func isWorking(_ info: SessionInfo, now: Date = Date()) -> Bool {
        guard info.openInTerminal == true else { return false }
        return info.isShell != true || now.timeIntervalSince(info.lastActivityAt) < quietAfter
    }

    static func clip(_ s: String, _ n: Int) -> String {
        let one = s.split(whereSeparator: \.isNewline).first.map(String.init) ?? s
        return one.count > n ? String(one.prefix(n - 1)) + "…" : (one.count < s.count ? one + " …" : one)
    }

    // MARK: Messages

    /// The command (as you sent it), what it printed so far (the end of it), and how it ended.
    public static func messages(_ s: State, output: String, opened: [(at: Date, path: String)] = []) -> [ChatMessage] {
        let id = s.run.id
        let first = s.run.command.isEmpty ? "_shell in " + s.run.cwd + "_" : "$ " + s.run.command
        var out = [ChatMessage(id: id + ":cmd", kind: .user, at: s.run.startedAt, text: first)]
        let text = output.isEmpty ? (s.isRunning ? "_no output yet_" : "_no output_") : fenced(output)
        out.append(ChatMessage(id: id + ":out", kind: .assistant, at: s.outputAt ?? s.run.startedAt, text: text))
        // Numbered from the first, so a file keeps its id as more are opened.
        for (n, f) in opened.enumerated().suffix(maxOpened) {
            out.append(ChatMessage(id: id + ":open:\(n)", kind: .tool, at: f.at, text: "Opened " + (f.path as NSString).lastPathComponent,
                                   toolName: FileView.openTool, toolOK: true, path: f.path))
        }
        if !s.isRunning {
            let at = s.endedAt ?? s.run.startedAt
            switch s.exitStatus {
            case 0?: out.append(ChatMessage(id: id + ":end", kind: .assistant, at: at, text: s.run.isShell ? "_session ended_" : "_finished_"))
            case let code?: out.append(ChatMessage(id: id + ":end", kind: .error, at: at, text: "Exited with status \(code)"))
            case nil: out.append(ChatMessage(id: id + ":end", kind: .error, at: at,
                                             text: s.pid == nil ? "The terminal window didn't start it" : "The terminal window was closed"))
            }
        }
        return out
    }

    public static func messages(_ id: String, dir: URL = Paths.commandRuns) -> [ChatMessage]? {
        guard let s = state(id, dir: dir) else { return nil }
        return messages(s, output: output(id, dir: dir), opened: opened(id, dir: dir))
    }

    /// A code block that the output can't close early.
    static func fenced(_ text: String) -> String {
        var longest = 0, run = 0
        for c in text { if c == "`" { run += 1; longest = max(longest, run) } else { run = 0 } }
        let fence = String(repeating: "`", count: max(3, longest + 1))
        return fence + "\n" + text + "\n" + fence
    }

    /// The end of what the command printed, as the window shows it.
    public static func output(_ id: String, dir: URL = Paths.commandRuns) -> String {
        guard let h = try? FileHandle(forReadingFrom: dir.appendingPathComponent(id + ".log")) else { return "" }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        let start = size > UInt64(maxOutputBytes) ? size - UInt64(maxOutputBytes) : 0
        try? h.seek(toOffset: start)
        var data = (try? h.readToEnd()) ?? Data()
        if start > 0, let nl = data.firstIndex(of: 0x0A) { data = data[(nl + 1)...] }   // from a whole line
        return clean(String(decoding: data, as: UTF8.self))
    }

    /// Terminal output as text: escape sequences out, a redrawn line shows its last drawing, a backspace takes back
    /// a character, the last `maxOutputLines` lines kept.
    static func clean(_ raw: String) -> String {
        var s = raw
        for pattern in [#"\x{1B}\][^\x{07}\x{1B}]*(\x{07}|\x{1B}\\)"#,     // OSC (titles, links)
                        #"\x{1B}\[[0-?]*[ -/]*[@-~]"#,                    // CSI (colours, cursor)
                        #"\x{1B}[()*+][0-9A-Za-z]"#, #"\x{1B}[@-_]"#] {   // charsets, other two-byte escapes
            s = s.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        s = s.replacingOccurrences(of: "\r\n", with: "\n")
        var lines: [String] = []
        for line in s.split(separator: "\n", omittingEmptySubsequences: false) {
            // After a carriage return the line is redrawn (a progress bar): its last drawing is what shows.
            let drawings = line.split(separator: "\r", omittingEmptySubsequences: true)
            // zsh's mark for output without a final newline (PROMPT_SP: "%" or "#" padded to the width, then blanked)
            // says nothing.
            if let f = drawings.first, isPromptMark(String(f)),
               drawings.dropFirst().allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) { continue }
            let last = drawings.last ?? ""
            var cur: [Character] = []
            for c in last {
                if c == "\u{08}" { if !cur.isEmpty { cur.removeLast() }; continue }
                if let a = c.asciiValue, a < 0x20, c != "\t" { continue }
                cur.append(c)
            }
            let text = String(cur)
            // Blank lines (a shell redrawing its prompt leaves several) count once.
            if text.trimmingCharacters(in: .whitespaces).isEmpty {
                if lines.last?.isEmpty == true { continue }
                lines.append("")
                continue
            }
            lines.append(text)
        }
        while lines.first?.isEmpty == true { lines.removeFirst() }
        while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
        return lines.suffix(maxOutputLines).joined(separator: "\n")
    }

    static func isPromptMark(_ line: String) -> Bool {
        guard let f = line.first, f == "%" || f == "#", line.count >= 20 else { return false }
        return line.dropFirst().allSatisfy { $0 == " " }
    }

    static func mtime(_ url: URL) -> Date? {
        try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
    }

    // MARK: Acting

    /// Types a line (and Return) into the run's window: whatever the command is asking for.
    public static func type(_ text: String, id: String, dir: URL = Paths.commandRuns,
                            injector: TerminalInjector = TerminalInjector()) -> Result<String, RetryError> {
        guard let s = state(id, dir: dir), s.isRunning else {
            return .failure(RetryError(message: "That command has finished", permanent: true))
        }
        guard let tty = s.tty else { return .failure(RetryError(message: "Its terminal window is still opening. Try again")) }
        return injector.typeLine(text, tty: tty)
    }

    /// Ctrl-C. A shell session: SIGINT to the foreground job of the session's tty (as the key would), so the shell
    /// itself stays. An older one-shot run: SIGINT to everything running under its wrapper.
    public static func interrupt(id: String, dir: URL = Paths.commandRuns) -> Result<String, RetryError> {
        guard let s = state(id, dir: dir), s.isRunning, let pid = s.pid else {
            return .failure(RetryError(message: "That command has finished", permanent: true))
        }
        if s.run.isShell {
            guard let shell = s.shellPid, let group = foregroundGroup(of: shell) else {
                return .failure(RetryError(message: "Couldn't reach the session's shell"))
            }
            if group == shell { return .success("Nothing is running: the shell is at its prompt") }
            guard killpg(group, SIGINT) == 0 else { return .failure(RetryError(message: "Couldn't send Ctrl-C")) }
            return .success("Sent Ctrl-C")
        }
        let procs = ProcessTree.all()
        var kids: [Int32] = [], frontier: Set<Int32> = [pid]
        while !frontier.isEmpty {
            let next = procs.filter { frontier.contains($0.ppid) }.map(\.pid)
            kids += next
            frontier = Set(next)
        }
        guard !kids.isEmpty else { return .failure(RetryError(message: "Nothing is running under it any more", permanent: true)) }
        for k in kids { kill(k, SIGINT) }
        return .success("Sent Ctrl-C")
    }

    /// Ends a running session as closing its window would: SIGHUP to the session's shell (it hangs up its jobs and
    /// exits; the window stays, showing that it ended). An older one-shot run: SIGHUP to everything under its wrapper.
    public static func end(id: String, dir: URL = Paths.commandRuns) -> Result<String, RetryError> {
        guard let s = state(id, dir: dir), s.isRunning else {
            return .failure(RetryError(message: "That session has already ended", permanent: true))
        }
        if let shell = s.shellPid, isAlive(shell) {
            guard kill(shell, SIGHUP) == 0 else {
                return .failure(RetryError(message: "Couldn't end the session's shell: \(String(cString: strerror(errno)))"))
            }
            return .success("Ended the session. Its window on the Mac stays open, showing it ended")
        }
        guard let pid = s.pid else { return .failure(RetryError(message: "Its terminal window is still opening. Try again")) }
        let procs = ProcessTree.all()
        var kids: [Int32] = [], frontier: Set<Int32> = [pid]
        while !frontier.isEmpty {
            let next = procs.filter { frontier.contains($0.ppid) }.map(\.pid)
            kids += next
            frontier = Set(next)
        }
        guard !kids.isEmpty else { return .failure(RetryError(message: "Nothing is running under it any more", permanent: true)) }
        for k in kids { kill(k, SIGHUP) }
        return .success("Ended the session")
    }

    /// Removes an ended session from the list: deletes its files (what ran, its recorded output, its exit status).
    public static func remove(id: String, dir: URL = Paths.commandRuns) -> Result<String, RetryError> {
        guard let s = state(id, dir: dir) else {
            return .failure(RetryError(message: "That session isn't on the Mac any more", permanent: true))
        }
        guard !s.isRunning else { return .failure(RetryError(message: "End the session first", permanent: true)) }
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasPrefix(id + ".") }
        var failed: [String] = []
        // The record goes last: until it's gone the run still lists, so a half-removed run can be removed again.
        for n in names.sorted(by: { ($0.hasSuffix(".json") ? 1 : 0, $0) < ($1.hasSuffix(".json") ? 1 : 0, $1) }) {
            do { try fm.removeItem(at: dir.appendingPathComponent(n)) } catch { failed.append(n) }
        }
        if !failed.isEmpty { return .failure(RetryError(message: "Couldn't remove " + failed.joined(separator: ", "))) }
        return .success("Removed the session and its recorded output")
    }

    /// The foreground process group of the terminal `pid` runs on (`ps`'s tpgid), nil when it has none.
    static func foregroundGroup(of pid: Int32) -> Int32? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-o", "tpgid=", "-p", String(pid)]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0,
              let g = Int32(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)), g > 0 else { return nil }
        return g
    }
}

/// A run's messages for a phone that has the chat open: the output message again (same id) whenever the log grows,
/// and how it ended once it does.
public final class CommandFeed: @unchecked Sendable {
    public let id: String
    private let dir: URL
    private var seen: (size: UInt64, running: Bool)?

    public init(id: String, dir: URL = Paths.commandRuns) {
        self.id = id; self.dir = dir
        seen = Self.mark(id: id, dir: dir)
    }

    static func mark(id: String, dir: URL) -> (size: UInt64, running: Bool)? {
        guard let s = CommandRuns.state(id, dir: dir) else { return nil }
        func size(_ ext: String) -> UInt64 {
            (try? FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent(id + ext).path)[.size] as? UInt64) ?? 0
        }
        return (size(".log") + size(".open"), s.isRunning)
    }

    public func poll() -> [ChatMessage] {
        guard let now = Self.mark(id: id, dir: dir) else { return [] }
        if let seen, seen.size == now.size, seen.running == now.running { return [] }
        seen = now
        return CommandRuns.messages(id, dir: dir).map { Array($0.dropFirst()) } ?? []
    }
}
