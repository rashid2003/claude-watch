import XCTest
@testable import WatchCore
import WatchProtocol

final class CommandRunsTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("cmdruns-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func testCleanStripsEscapesAndKeepsALinesLastDrawing() {
        let raw = "\u{1B}]0;title\u{07}\u{1B}[1;32mok\u{1B}[0m\r\n10%\r50%\r100%\r\nab\u{08}c\r\n^D\u{08}\u{08}done\r\n\r\n"
        XCTAssertEqual(CommandRuns.clean(raw), "ok\n100%\nac\ndone")
    }

    func testCleanDropsZshsLineMarksAndRepeatedBlankLines() {
        let mark = "%" + String(repeating: " ", count: 79)
        let raw = "first\r\n\(mark)\r \r\n\r\n\r\nme@mac dir % echo second\r\n\r\nsecond\r\n\(mark)\r \r\nme@mac dir % "
        XCTAssertEqual(CommandRuns.clean(raw), "first\n\nme@mac dir % echo second\n\nsecond\nme@mac dir % ")
        XCTAssertEqual(CommandRuns.clean("100% done\n#!/bin/sh"), "100% done\n#!/bin/sh")
    }

    func testCleanKeepsTheLastLines() {
        let raw = (1...(CommandRuns.maxOutputLines + 10)).map(String.init).joined(separator: "\n")
        let lines = CommandRuns.clean(raw).split(separator: "\n")
        XCTAssertEqual(lines.count, CommandRuns.maxOutputLines)
        XCTAssertEqual(lines.last, "\(CommandRuns.maxOutputLines + 10)")
    }

    func testFenceIsLongerThanAnyBacktickRunInTheOutput() {
        XCTAssertEqual(CommandRuns.fenced("x"), "```\nx\n```")
        XCTAssertEqual(CommandRuns.fenced("a ```` b"), "`````\na ```` b\n`````")
    }

    func testPrepareWritesTheRunAndAWrapperTheWindowRuns() throws {
        let (run, line) = try CommandRuns.prepare(command: "npm init\n", cwd: "/tmp/it's here", dir: dir)
        XCTAssertTrue(CommandRuns.isId(run.id))
        XCTAssertEqual(run.command, "npm init")
        let script = dir.appendingPathComponent(run.id + ".sh").path
        XCTAssertEqual(line, "cd '/tmp/it'\\''s here' && /bin/zsh '\(script)'")
        let body = try String(contentsOfFile: script, encoding: .utf8)
        // The command runs first, then the login shell takes over and stays open.
        let base = dir.appendingPathComponent(run.id).path
        let inner = "print -r -- \"$(tty) $$\" > '\(base).shell'\nsource '\(base).zsh'\nnpm init\n"
            + "if [[ \"${${SHELL:-/bin/zsh}:t}\" == zsh ]]; then export SESSION_WATCH_ZDOTDIR=\"${ZDOTDIR-}\" ZDOTDIR='\(base).zdot'; fi\n"
            + "exec \"${SHELL:-/bin/zsh}\" -l"
        XCTAssertTrue(body.contains("/usr/bin/script -q -F \"$base.log\" /bin/zsh -c " + TerminalLaunch.quote(inner)), body)
        XCTAssertEqual(run.shell, true)
        // Just started, the window not yet open: running, listed.
        let s = try XCTUnwrap(CommandRuns.state(run.id, dir: dir))
        XCTAssertTrue(s.isRunning)
        XCTAssertNil(s.tty)
        XCTAssertEqual(CommandRuns.all(dir: dir).map(\.run.id), [run.id])
    }

    /// `open` in the first command and, through the user's own zsh files, in the login shell after it.
    func testOpenShowsFilesOnThePhone() throws {
        let home = dir.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        for (f, s) in [(".zshenv", "ENVFILE=1"), (".zprofile", "PROFILE=1"), (".zshrc", "RC=1"), ("a b.pdf", "x"), ("c.md", "y")] {
            try Data(s.utf8).write(to: home.appendingPathComponent(f))
        }
        let (run, _) = try CommandRuns.prepare(command: "cd '\(home.path)'; open 'a b.pdf'", cwd: home.path, dir: dir)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-f", dir.appendingPathComponent(run.id + ".sh").path]
        p.environment = ["SHELL": "/bin/zsh", "PATH": "/usr/bin:/bin", "HOME": home.path, "TERM": "dumb"]
        let input = Pipe()
        p.standardInput = input
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        input.fileHandleForWriting.write(Data("open c.md\nprint got=$ENVFILE$PROFILE$RC-${ZDOTDIR-unset}\nexit\n".utf8))
        p.waitUntilExit()
        let out = CommandRuns.output(run.id, dir: dir)
        XCTAssertEqual(CommandRuns.opened(run.id, dir: dir).map { ($0.path as NSString).lastPathComponent }, ["a b.pdf", "c.md"], out)
        XCTAssertTrue(out.contains("got=111-unset"), out)
        let rows = try XCTUnwrap(CommandRuns.messages(run.id, dir: dir)).filter { $0.toolName == FileView.openTool }
        XCTAssertEqual(rows.map(\.id), [run.id + ":open:0", run.id + ":open:1"])
        XCTAssertEqual(rows.map(\.text), ["Opened a b.pdf", "Opened c.md"])
        guard case .success(.file) = CommandRuns.fileAccess(run.id, dir: dir).find(try XCTUnwrap(rows[0].path)) else { return XCTFail() }
    }

    func testRunTheWrapperEndToEnd() throws {
        let (run, _) = try CommandRuns.prepare(command: "printf 'hello\\n'; exit 3", cwd: dir.path, dir: dir)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = [dir.appendingPathComponent(run.id + ".sh").path]
        p.environment = ["SHELL": "/bin/zsh", "PATH": "/usr/bin:/bin"]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        let s = try XCTUnwrap(CommandRuns.state(run.id, dir: dir))
        XCTAssertFalse(s.isRunning)
        XCTAssertEqual(s.exitStatus, 3)
        XCTAssertEqual(CommandRuns.output(run.id, dir: dir), "hello")
        let m = CommandRuns.messages(s, output: "hello")
        XCTAssertEqual(m.map(\.id), [run.id + ":cmd", run.id + ":out", run.id + ":end"])
        XCTAssertEqual(m[0].text, "$ printf 'hello\\n'; exit 3")
        XCTAssertEqual(m[1].text, "```\nhello\n```")
        XCTAssertEqual(m[2].kind, .error)
    }

    func testAShellSessionStaysOpenAfterTheCommandUntilTheShellExits() throws {
        let (run, _) = try CommandRuns.prepare(command: "printf 'first\\n'", cwd: dir.path, dir: dir)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = [dir.appendingPathComponent(run.id + ".sh").path]
        // `script` reads EOF from stdin and types Ctrl-D into the session: the shell after the command reads it and exits.
        p.environment = ["SHELL": "/bin/sh", "PATH": "/usr/bin:/bin", "ENV": "/dev/null"]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        let deadline = Date().addingTimeInterval(20)
        while p.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        XCTAssertFalse(p.isRunning, "the session never ended")
        if p.isRunning { p.terminate(); return }
        let s = try XCTUnwrap(CommandRuns.state(run.id, dir: dir))
        XCTAssertFalse(s.isRunning)
        XCTAssertEqual(s.exitStatus, 0)
        XCTAssertNotNil(s.shellPid)
        XCTAssertEqual(s.shellTTY?.hasPrefix("/dev/tty"), true)
        XCTAssertTrue(CommandRuns.output(run.id, dir: dir).hasPrefix("first"))
        XCTAssertEqual(CommandRuns.messages(s, output: "first").last?.text, "_session ended_")
    }

    func testAnEmptyCommandOpensJustTheShell() throws {
        let (run, _) = try CommandRuns.prepare(command: "  ", cwd: "/Users/me/Project", dir: dir)
        let body = try String(contentsOfFile: dir.appendingPathComponent(run.id + ".sh").path, encoding: .utf8)
        XCTAssertFalse(body.contains("print -r -- '$ "))
        let s = try XCTUnwrap(CommandRuns.state(run.id, dir: dir))
        let info = CommandRuns.info(s, accountUuid: "a")
        XCTAssertEqual(info.title, "shell · Project")
        XCTAssertEqual(info.isShell, true)
        XCTAssertEqual(CommandRuns.messages(s, output: "").first?.text, "_shell in /Users/me/Project_")
    }

    func testASessionWorksWhileItPrintsAndIdlesAtItsPrompt() throws {
        let (run, _) = try CommandRuns.prepare(command: "", cwd: "/", dir: dir)
        var info = CommandRuns.info(try XCTUnwrap(CommandRuns.state(run.id, dir: dir)), accountUuid: "a")
        let now = Date()
        info.lastActivityAt = now.addingTimeInterval(-1)
        XCTAssertTrue(CommandRuns.isWorking(info, now: now))
        info.lastActivityAt = now.addingTimeInterval(-CommandRuns.quietAfter - 1)
        XCTAssertFalse(CommandRuns.isWorking(info, now: now))
        // A one-shot run from an older build works for as long as it runs.
        info.isShell = nil
        XCTAssertTrue(CommandRuns.isWorking(info, now: now))
        info.openInTerminal = nil
        XCTAssertFalse(CommandRuns.isWorking(info, now: now))
    }

    func testAShellSessionReadsItsOwnTTY() throws {
        let (run, _) = try CommandRuns.prepare(command: "", cwd: "/", dir: dir)
        try "/dev/ttys041 5151\n".write(to: dir.appendingPathComponent(run.id + ".shell"), atomically: true, encoding: .utf8)
        let s = try XCTUnwrap(CommandRuns.state(run.id, dir: dir))
        XCTAssertEqual(s.shellTTY, "/dev/ttys041")
        XCTAssertEqual(s.shellPid, 5151)
    }

    func testAWindowClosedMidRunEndsIt() throws {
        let (run, _) = try CommandRuns.prepare(command: "sleep 100", cwd: "/", dir: dir)
        try "/dev/ttys099 4242\n".write(to: dir.appendingPathComponent(run.id + ".tty"), atomically: true, encoding: .utf8)
        let live = try XCTUnwrap(CommandRuns.state(run.id, dir: dir, isAlive: { _ in true }))
        XCTAssertTrue(live.isRunning)
        XCTAssertEqual(live.tty, "/dev/ttys099")
        XCTAssertEqual(live.pid, 4242)
        let gone = try XCTUnwrap(CommandRuns.state(run.id, dir: dir, isAlive: { _ in false }))
        XCTAssertFalse(gone.isRunning)
        XCTAssertEqual(CommandRuns.messages(gone, output: "").last?.text, "The terminal window was closed")
    }

    func testAWindowThatNeverStartedItEndsAfterTheGrace() throws {
        let (run, _) = try CommandRuns.prepare(command: "ls", cwd: "/", dir: dir,
                                               now: Date().addingTimeInterval(-CommandRuns.startGrace - 1))
        let s = try XCTUnwrap(CommandRuns.state(run.id, dir: dir))
        XCTAssertFalse(s.isRunning)
        XCTAssertEqual(CommandRuns.messages(s, output: "").last?.text, "The terminal window didn't start it")
    }

    func testInfoListsItAsAnOpenTerminalCommand() throws {
        let (run, _) = try CommandRuns.prepare(command: "brew upgrade", cwd: "/tmp", dir: dir)
        let info = CommandRuns.info(try XCTUnwrap(CommandRuns.state(run.id, dir: dir)), accountUuid: "acct")
        XCTAssertEqual(info.id, run.id)
        XCTAssertEqual(info.title, "$ brew upgrade")
        XCTAssertEqual(info.profileId, Profile.terminalId)
        XCTAssertEqual(info.isCommand, true)
        XCTAssertEqual(info.openInTerminal, true)
        XCTAssertTrue(info.isTerminalChat)
        XCTAssertNil(info.cliSessionId)
    }

    func testFeedSendsTheOutputAgainWhenItGrows() throws {
        let (run, _) = try CommandRuns.prepare(command: "make", cwd: "/", dir: dir)
        let feed = CommandFeed(id: run.id, dir: dir)
        XCTAssertEqual(feed.poll(), [])
        try "building\r\n".write(to: dir.appendingPathComponent(run.id + ".log"), atomically: true, encoding: .utf8)
        let first = feed.poll()
        XCTAssertEqual(first.map(\.id), [run.id + ":out"])
        XCTAssertEqual(first.first?.text, "```\nbuilding\n```")
        XCTAssertEqual(feed.poll(), [])
        try "0\n".write(to: dir.appendingPathComponent(run.id + ".exit"), atomically: true, encoding: .utf8)
        XCTAssertEqual(feed.poll().map(\.id), [run.id + ":out", run.id + ":end"])
    }

    func testOldRunsArePrunedWhenANewOneStarts() throws {
        let (old, _) = try CommandRuns.prepare(command: "ls", cwd: "/", dir: dir)
        let past = Date().addingTimeInterval(-CommandRuns.keep - 60)
        for ext in ["json", "sh"] {
            try FileManager.default.setAttributes([.modificationDate: past],
                                                  ofItemAtPath: dir.appendingPathComponent(old.id + "." + ext).path)
        }
        _ = try CommandRuns.prepare(command: "pwd", cwd: "/", dir: dir)
        XCTAssertNil(CommandRuns.state(old.id, dir: dir))
    }

    func testComposerTakesInputOnlyWhileTheCommandRuns() throws {
        let (run, _) = try CommandRuns.prepare(command: "ls", cwd: "/", dir: dir)
        var info = CommandRuns.info(try XCTUnwrap(CommandRuns.state(run.id, dir: dir)), accountUuid: "a")
        let running = SessionStatus(info: info, activity: .working, tail: TranscriptTail(), tasks: [], tokens5h: 0, tokens7d: 0)
        XCTAssertNil(ComposerPolicy.block(chat: running, prompts: []))
        info.openInTerminal = nil
        let done = SessionStatus(info: info, activity: .idle, tail: TranscriptTail(), tasks: [], tokens5h: 0, tokens7d: 0)
        XCTAssertEqual(ComposerPolicy.block(chat: done, prompts: []), .commandEnded)
    }
}
