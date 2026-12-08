import XCTest
@testable import WatchProtocol

final class NewChatTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_790_600_000)

    func account(_ id: String, name: String? = nil, running: Bool = false, uuid: String? = nil, members: [String]? = nil,
                 lastActive: TimeInterval? = nil, state: AccountState? = nil, five: Double? = nil, week: Double? = nil,
                 limitedUntil: Date? = nil, limitKind: LimitKind? = nil) -> AccountStatus {
        let p = Profile(id: id, name: name ?? id, dataDir: URL(fileURLWithPath: "/tmp/" + id))
        return AccountStatus(profile: p, memberProfileIds: members ?? [id], alsoOpenIn: [], accountUuid: uuid,
                             running: running, pid: running ? 42 : nil, state: state ?? (running ? .free : .offline),
                             limitedUntil: limitedUntil, limitKind: limitKind,
                             fiveHour: LimitForecast(percent: five, resetsAt: now.addingTimeInterval(2 * 3600 + 300)),
                             weekly: LimitForecast(percent: week, resetsAt: now.addingTimeInterval(3 * 86400)),
                             tokens5h: 0, tokens7d: 0, tokensPerHourNow: 0, sessions: [], retryMode: .ui,
                             lastActiveAt: lastActive.map { now.addingTimeInterval(-$0) })
    }

    var accounts: [AccountStatus] {
        [account("claude-1", name: "Work", uuid: "u-b", lastActive: 600),
         account("default", name: "Claude", running: true, uuid: "u-a", members: ["default", "terminal"], lastActive: 3600),
         account("terminal:claude-2", name: "Terminal (claude-2)", running: true, uuid: "u-c", lastActive: 60)]
    }

    let dirs = [CLIDir(id: "terminal", name: "Terminal", accountUuid: "u-a", email: "a@x.com"),
                CLIDir(id: "terminal:claude-1", name: "Terminal (claude-1)", accountUuid: "u-b"),
                CLIDir(id: "terminal:claude-2", name: "Terminal (claude-2)", accountUuid: "u-c"),
                CLIDir(id: "terminal:claude-3", name: "Terminal (claude-3)")]

    func snapshot(_ support: NewChatSupport?) -> Snapshot {
        Snapshot(at: now, accounts: accounts, queue: [], engineOwner: true, scanning: false, newChat: support)
    }

    // MARK: Account picker

    func testDesktopListsOnlyClaudeAppAccountsInProfileOrder() {
        let list = NewChatChoice.list(.desktop, snapshot: snapshot(NewChatSupport(cliFound: true, cliDirs: dirs)), now: now)
        XCTAssertEqual(list.map(\.id), ["default", "claude-1"])
        XCTAssertEqual(list.map(\.name), ["Claude", "Work"])
        XCTAssertTrue(list.allSatisfy { $0.cliDir == nil && $0.account != nil })
        XCTAssertEqual(NewChatChoice.list(.desktop, snapshot: nil), [])
    }

    func testTerminalListsTheCLIDirsOrderedByTheirAccounts() {
        let list = NewChatChoice.list(.terminal, snapshot: snapshot(NewChatSupport(cliFound: true, cliDirs: dirs)), now: now)
        XCTAssertEqual(list.map(\.id), ["terminal:claude-2", "terminal", "terminal:claude-1", "terminal:claude-3"])
        XCTAssertEqual(list.map { $0.account?.id }, ["terminal:claude-2", "default", "claude-1", nil],
                       "owner by membership, else by the signed-in account")
        XCTAssertEqual(list.last?.cliDir?.signedIn, false)
    }

    func testTerminalFromAnOlderMacUsesTheAccountsTerminalProfiles() {
        let list = NewChatChoice.list(.terminal, snapshot: snapshot(nil), now: now)
        XCTAssertEqual(list.map(\.id), ["terminal:claude-2", "terminal"])
        XCTAssertEqual(list.map(\.name), ["Terminal (claude-2)", "Terminal"])
        XCTAssertEqual(NewChatChoice.terminalName("terminal:claude-7"), "Terminal (claude-7)")
    }

    // MARK: Pre-flight

    func input(_ target: NewChatTarget = .desktop, window: Bool = false, connected: Bool = true, choice: NewChatChoice?,
               support: NewChatSupport? = NewChatSupport(cliFound: true, cliDirs: []), folder: String = "/tmp/p",
               status: NewChatPreflight.Folder = .trusted, prompt: String = "fix it") -> NewChatPreflight.Input {
        .init(target: target, openWindow: window, connected: connected, choice: choice, support: support, folder: folder,
              folderStatus: status, prompt: prompt, now: now)
    }

    func codes(_ r: NewChatPreflight.Result) -> [NewChatPreflight.Code] { r.blocking.map(\.code) }
    func warnings(_ r: NewChatPreflight.Result) -> [NewChatPreflight.Code] { r.warnings.map(\.code) }

    func testReadyToStart() {
        let c = NewChatChoice(id: "default", name: "Claude", account: account("default", running: true, uuid: "u-a", five: 20))
        let r = NewChatPreflight.check(input(choice: c))
        XCTAssertTrue(r.canStart)
        XCTAssertEqual(r.warnings, [])
    }

    func testMissingInputBlocks() {
        let r = NewChatPreflight.check(input(connected: false, choice: nil, folder: "  ", prompt: " "))
        XCTAssertEqual(codes(r), [.offline, .noAccount, .noFolder, .noPrompt])
        XCTAssertFalse(r.canStart)
        let long = NewChatPreflight.check(input(choice: NewChatChoice(id: "x", name: "X"),
                                                prompt: String(repeating: "a", count: NewChatPreflight.promptLimit + 1)))
        XCTAssertEqual(codes(long), [.promptTooLong])
    }

    func testLimitBlocksAndNearLimitWarns() {
        let limited = account("default", name: "Claude", running: true, uuid: "u-a", state: .limited, five: 100)
        let r = NewChatPreflight.check(input(choice: NewChatChoice(id: "default", name: "Claude", account: limited)))
        XCTAssertEqual(codes(r), [.limited])
        XCTAssertEqual(r.blocking.first?.message, "Claude is at its 5-hour limit · resets in 2h 5m")

        let weekly = account("default", name: "Claude", running: true, uuid: "u-a", five: 10, week: 100)
        XCTAssertEqual(NewChatPreflight.check(input(choice: NewChatChoice(id: "default", name: "Claude", account: weekly)))
                        .blocking.first?.message, "Claude is at its weekly limit · resets in 3d")

        let near = account("default", name: "Claude", running: true, uuid: "u-a", five: 93.6, week: 40)
        let n = NewChatPreflight.check(input(choice: NewChatChoice(id: "default", name: "Claude", account: near)))
        XCTAssertTrue(n.canStart)
        XCTAssertEqual(warnings(n), [.nearLimit])
        XCTAssertEqual(n.warnings.first?.message, "Claude is at 94% of its 5-hour limit")
    }

    func testDesktopWarnsWhenTheAppIsClosedOrTheAccountUnknown() {
        let closed = account("claude-1", name: "Work")
        let r = NewChatPreflight.check(input(choice: NewChatChoice(id: "claude-1", name: "Work", account: closed)))
        XCTAssertTrue(r.canStart)
        XCTAssertEqual(warnings(r), [.accountUnknown, .appClosed])
    }

    func testTerminalNeedsASignedInDirAndTheCLI() {
        let out = NewChatChoice(id: "terminal:claude-3", name: "Terminal (claude-3)", cliDir: dirs[3])
        XCTAssertEqual(codes(NewChatPreflight.check(input(.terminal, choice: out))), [.notSignedIn])

        let ok = NewChatChoice(id: "terminal", name: "Terminal", cliDir: dirs[0])
        XCTAssertTrue(NewChatPreflight.check(input(.terminal, choice: ok)).canStart)
        XCTAssertEqual(codes(NewChatPreflight.check(input(.terminal, choice: ok, support: NewChatSupport(cliFound: false, cliDirs: [])))),
                       [.cliMissing])
        // The desktop never needs the CLI.
        XCTAssertTrue(NewChatPreflight.check(input(.desktop, choice: NewChatChoice(id: "d", name: "D"),
                                                   support: NewChatSupport(cliFound: false, cliDirs: []))).canStart)
    }

    func testTerminalWindowNeedsNoPromptButANewerMac() {
        let ok = NewChatChoice(id: "terminal", name: "Terminal", cliDir: dirs[0])
        XCTAssertTrue(NewChatPreflight.check(input(.terminal, window: true, choice: ok, prompt: "")).canStart)
        XCTAssertEqual(codes(NewChatPreflight.check(input(.terminal, window: false, choice: ok, prompt: ""))), [.noPrompt])
        XCTAssertEqual(codes(NewChatPreflight.check(input(.terminal, window: true, choice: ok, support: nil))), [.macTooOld])
        // `openWindow` means nothing for the desktop.
        XCTAssertEqual(codes(NewChatPreflight.check(input(.desktop, window: true, choice: ok, prompt: ""))), [.noPrompt])
    }

    func testFolderState() {
        let c = NewChatChoice(id: "d", name: "D")
        XCTAssertEqual(codes(NewChatPreflight.check(input(choice: c, status: .missing))), [.folderMissing])
        let u = NewChatPreflight.check(input(choice: c, status: .untrusted))
        XCTAssertTrue(u.canStart)
        XCTAssertEqual(warnings(u), [.folderUntrusted])
        XCTAssertEqual(u.warnings.first?.message, "Not trusted yet · starting will trust it")
        let w = NewChatPreflight.check(input(.terminal, window: true, choice: c, status: .untrusted))
        XCTAssertEqual(w.warnings.first?.message, "Not trusted yet · claude will ask in the terminal")
        XCTAssertTrue(NewChatPreflight.check(input(choice: c, status: .unknown)).canStart)
    }

    func testSpan() {
        XCTAssertEqual(NewChatPreflight.span(10), "1m")
        XCTAssertEqual(NewChatPreflight.span(45 * 60), "45m")
        XCTAssertEqual(NewChatPreflight.span(2 * 3600), "2h")
        XCTAssertEqual(NewChatPreflight.span(26 * 3600), "1d 2h")
    }

    // MARK: Wire

    func testSnapshotAndBodiesStayBackwardCompatible() throws {
        let support = NewChatSupport(cliFound: true, cliDirs: dirs, terminalApp: .iterm2, runCommandAllowed: true)
        let data = try WireCoder.encoder.encode(snapshot(support))
        XCTAssertEqual(try WireCoder.decoder.decode(Snapshot.self, from: data).newChat, support)

        // An older Mac's snapshot has no `newChat`.
        var json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        json.removeValue(forKey: "newChat")
        let old = try WireCoder.decoder.decode(Snapshot.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(old.newChat)

        // An older phone's new chat has no `openWindow`.
        let body = try WireCoder.decoder.decode(NewChatBody.self, from: Data(#"{"requestId":"r","profileId":"p","cwd":"/tmp","prompt":"hi","target":"terminal"}"#.utf8))
        XCTAssertNil(body.openWindow)
        let run = try WireCoder.decoder.decode(RunCommandBody.self, from: WireCoder.encoder.encode(RunCommandBody(cwd: "/tmp", command: "ls")))
        XCTAssertEqual(run.command, "ls")
    }

    // MARK: Attachments

    func testAttachmentsStayOptionalBothWays() throws {
        // An older phone's body has no `attachments`; a newer one round-trips them.
        let old = try WireCoder.decoder.decode(NewChatBody.self, from: Data(#"{"requestId":"r","profileId":"p","cwd":"/tmp","prompt":"hi"}"#.utf8))
        XCTAssertNil(old.attachments)
        let body = NewChatBody(profileId: "p", cwd: "/tmp", prompt: "hi", attachments: ["a1", "b2"])
        let data = try WireCoder.encoder.encode(body)
        XCTAssertEqual(try WireCoder.decoder.decode(NewChatBody.self, from: data).attachments, ["a1", "b2"])
        // An older Mac decodes the newer body with the fields it knows (a decoder without `attachments`).
        struct OldBody: Decodable { var requestId: String; var profileId: String; var cwd: String; var prompt: String }
        XCTAssertEqual(try WireCoder.decoder.decode(OldBody.self, from: data).prompt, "hi")
        // No attachments: the key is left out, so the body is what older phones sent.
        let plain = try JSONSerialization.jsonObject(with: WireCoder.encoder.encode(NewChatBody(profileId: "p", cwd: "/tmp", prompt: "hi"))) as! [String: Any]
        XCTAssertNil(plain["attachments"])

        // Support: older Macs send no `attachmentMaxBytes`, newer ones do.
        let oldSupport = try WireCoder.decoder.decode(NewChatSupport.self, from: Data(
            #"{"cliFound":true,"cliDirs":[],"terminalApp":"terminal","runCommandAllowed":false}"#.utf8))
        XCTAssertNil(oldSupport.attachmentMaxBytes)
        let support = NewChatSupport(cliFound: true, cliDirs: [], attachmentMaxBytes: NewChatAttachments.maxBytes)
        XCTAssertEqual(try WireCoder.decoder.decode(NewChatSupport.self, from: WireCoder.encoder.encode(support)).attachmentMaxBytes,
                       20 * 1024 * 1024)

        let up = UploadResponse(id: "abc", name: "a.png", size: 3)
        XCTAssertEqual(try WireCoder.decoder.decode(UploadResponse.self, from: WireCoder.encoder.encode(up)), up)
    }

    func testAttachmentPromptKeepsTheTextAndListsThePaths() {
        let files = ["/Users/me/Library/Application Support/claude-watch/uploads/ab/shot.jpg", "/u/cd/notes.pdf"]
        XCTAssertEqual(NewChatAttachments.prompt("Fix this bug", files: files), """
            Fix this bug

            Attached files (read them from these paths):
            - /Users/me/Library/Application Support/claude-watch/uploads/ab/shot.jpg
            - /u/cd/notes.pdf
            """)
        // No files: the text as written, whitespace and all.
        XCTAssertEqual(NewChatAttachments.prompt("  hi\n", files: []), "  hi\n")
        // Trailing blank lines don't pile up; an empty prompt is just the list.
        XCTAssertEqual(NewChatAttachments.prompt("look\n\n ", files: ["/a"]), "look\n\n\(NewChatAttachments.heading)\n- /a")
        XCTAssertEqual(NewChatAttachments.prompt("   ", files: ["/a"]), "\(NewChatAttachments.heading)\n- /a")
        // Leading text and inner lines are kept.
        XCTAssertEqual(NewChatAttachments.prompt("  a\n\nb", files: ["/a"]), "  a\n\nb\n\n\(NewChatAttachments.heading)\n- /a")
    }
}
