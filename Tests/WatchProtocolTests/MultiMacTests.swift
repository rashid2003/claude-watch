import XCTest
@testable import WatchProtocol

final class MultiMacTests: XCTestCase {
    let t = Date(timeIntervalSince1970: 1_790_600_000)

    // MARK: MacScope

    func testScopeRoundTrip() {
        let id = MacScope.scope("terminal:claude-1", "dev-b")
        XCTAssertNotEqual(id, "terminal:claude-1")
        XCTAssertEqual(MacScope.mac(id), "dev-b")
        XCTAssertEqual(MacScope.raw(id), "terminal:claude-1")
        XCTAssertEqual(MacScope.scope(id, "dev-c"), id, "already tagged ids keep their Mac")
    }

    func testNilKeyLeavesIdsAlone() {
        XCTAssertEqual(MacScope.scope("local_1", nil), "local_1")
        XCTAssertNil(MacScope.mac("local_1"))
        XCTAssertEqual(MacScope.raw("local_1"), "local_1")
    }

    func testTagSurvivesInsideCompositeIds() {
        // hideKey, a retry item's id and a chat location's id glue a tagged id into a longer one.
        let profile = MacScope.scope("default", "dev-b")
        let hide = "profile:" + profile
        XCTAssertEqual(MacScope.mac(hide), "dev-b")
        XCTAssertEqual(MacScope.raw(hide), "profile:default")
        let loc = profile + "/" + MacScope.scope("acct/org", "dev-b") + "/org"
        XCTAssertEqual(MacScope.mac(loc), "dev-b")
        XCTAssertEqual(MacScope.raw(loc), "default/acct/org/org")
    }

    func testProfileHelpersSeeThroughTags() {
        XCTAssertTrue(Profile.isTerminalId(MacScope.scope("terminal", "k")))
        XCTAssertTrue(Profile.isTerminalId(MacScope.scope("terminal:claude-2", "k")))
        XCTAssertFalse(Profile.isTerminalId(MacScope.scope("account-1", "k")))
        XCTAssertEqual(NewChatChoice.terminalName(MacScope.scope("terminal:claude-2", "k")), "Terminal (claude-2)")
        XCTAssertTrue(Profile(id: MacScope.scope("default", "k"), name: "d", dataDir: URL(fileURLWithPath: "/")).isDefault)
    }

    // MARK: MacRoute

    func testRouteUntaggedIdsToFirstMac() {
        let keys = ["dev-a", "dev-b"]
        XCTAssertEqual(MacRoute.key(for: "local_1", keys: keys), "dev-a")
        XCTAssertEqual(MacRoute.key(for: MacScope.scope("local_1", "dev-b"), keys: keys), "dev-b")
        XCTAssertNil(MacRoute.key(for: "local_1", keys: []))
        XCTAssertNil(MacRoute.tag(for: "dev-a", keys: keys))
        XCTAssertEqual(MacRoute.tag(for: "dev-b", keys: keys), "dev-b")
    }

    func testScopePushIdsByDevice() {
        let keys = ["dev-a", "dev-b"]
        XCTAssertEqual(MacRoute.scope("local_1", device: nil, keys: keys), "local_1", "older Macs: the first Mac")
        XCTAssertEqual(MacRoute.scope("local_1", device: "dev-a", keys: keys), "local_1")
        let b = MacRoute.scope("local_1", device: "dev-b", keys: keys)
        XCTAssertEqual(MacScope.mac(b), "dev-b")
        XCTAssertEqual(MacScope.raw(b), "local_1")
    }

    func testRepairingTheSameMacReplacesItsPairing() {
        let list = [MacRoute.Identity(deviceId: "dev-a", macId: "mac-1", relayRoom: "room-1"),
                    MacRoute.Identity(deviceId: "dev-b", macId: nil, relayRoom: "room-2")]
        XCTAssertEqual(MacRoute.replaced(by: .init(deviceId: "dev-x", macId: "mac-1", relayRoom: nil), in: list), 0)
        XCTAssertEqual(MacRoute.replaced(by: .init(deviceId: "dev-y", macId: "mac-9", relayRoom: "room-2"), in: list), 1)
        XCTAssertEqual(MacRoute.replaced(by: .init(deviceId: "dev-b", macId: nil, relayRoom: nil), in: list), 1)
        XCTAssertNil(MacRoute.replaced(by: .init(deviceId: "dev-z", macId: "mac-3", relayRoom: "room-3"), in: list))
    }

    // MARK: Snapshots

    private func snapshot(at: Date, chat: String, profile: String = "default", activity: Date,
                          running: Bool = false, promptAt: Date? = nil) -> Snapshot {
        let p = Profile(id: profile, name: "Work", dataDir: URL(fileURLWithPath: "/tmp/p"))
        let info = SessionInfo(id: chat, cliSessionId: "cli-" + chat, priorCliSessionIds: ["old-" + chat], profileId: p.id,
                               accountUuid: "acct/org", title: "Chat " + chat, cwd: "/tmp/x", model: nil, permissionMode: nil,
                               lastActivityAt: activity, isArchived: false, desktopError: nil, desktopErrorAt: nil,
                               hasPendingPermission: false)
        let s = SessionStatus(info: info, activity: .idle, tail: TranscriptTail(), tasks: [], tokens5h: 0, tokens7d: 0)
        let a = AccountStatus(profile: p, memberProfileIds: [p.id, "terminal"], alsoOpenIn: ["Other"], accountUuid: "acct/org",
                              running: running, pid: nil, state: .free, limitedUntil: nil, limitKind: nil,
                              fiveHour: LimitForecast(), weekly: LimitForecast(), tokens5h: 0, tokens7d: 0,
                              tokensPerHourNow: 0, sessions: [s], retryMode: .ui, lastActiveAt: activity)
        let prompts = promptAt.map {
            [PendingPrompt(id: "p-" + chat, chatId: chat, profileId: p.id, chatTitle: "Chat", toolName: "Bash",
                           summary: "ls", source: .desktop, at: $0)]
        } ?? []
        let loc = ChatLocation(profileId: p.id, accountUuid: "acct/org", orgUuid: "org")
        let retry = RetryItem(sessionId: chat, cliSessionId: "cli-" + chat, profileId: p.id, title: "t", cwd: "/",
                              failedAt: t, resetsAt: nil, status: .waiting, attempts: 0, lastAttemptAt: nil,
                              lastMode: nil, note: nil)
        let move = PendingMove(id: "move-1", sessionId: chat, title: "t", from: loc, to: loc, createdAt: t, status: .pending)
        return Snapshot(at: at, accounts: [a], queue: [retry], engineOwner: true, scanning: false, moves: [move],
                        locations: [loc], profiles: [p], prompts: prompts,
                        replies: [QueuedReply(id: "r-1", chatId: chat, text: "hi")],
                        drafts: [chat: ChatDraft(text: "draft", source: .phone, at: t)],
                        hiddenAccounts: [HiddenAccount(id: "acct/hidden", name: "Hidden")],
                        scheduled: [ScheduledContinue(chatId: chat, profileId: p.id, title: "t", fireAt: t)],
                        newChat: NewChatSupport(cliFound: true, cliDirs: [CLIDir(id: "terminal", name: "Terminal",
                                                                                 accountUuid: "acct/org")]))
    }

    func testScopedTagsEveryIdOfTheSnapshot() {
        let s = snapshot(at: t, chat: "local_1", activity: t, promptAt: t).scoped("dev-b")
        func tagged(_ id: String?, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(id.flatMap(MacScope.mac), "dev-b", "\(id ?? "nil") isn't tagged", file: file, line: line)
        }
        let a = s.accounts[0]
        tagged(a.id); tagged(a.accountUuid); tagged(a.hideKey)
        a.memberProfileIds.forEach { tagged($0) }
        XCTAssertEqual(a.alsoOpenIn, ["Other"], "names stay as they are")
        let info = a.sessions[0].info
        tagged(info.id); tagged(info.cliSessionId); tagged(info.profileId); tagged(info.accountUuid)
        info.priorCliSessionIds.forEach { tagged($0) }
        XCTAssertEqual(info.title, "Chat local_1")
        tagged(s.queue[0].id); tagged(s.queue[0].sessionId); tagged(s.queue[0].profileId)
        tagged(s.moves[0].id); tagged(s.moves[0].sessionId); tagged(s.moves[0].to.id)
        tagged(s.locations[0].id); tagged(s.profiles[0].id)
        tagged(s.prompts[0].id); tagged(s.prompts[0].chatId); tagged(s.prompts[0].profileId)
        tagged(s.replies[0].id); tagged(s.replies[0].chatId)
        s.drafts.keys.forEach { tagged($0) }
        tagged(s.hiddenAccounts[0].id)
        tagged(s.scheduled[0].chatId); tagged(s.scheduled[0].profileId)
        tagged(s.newChat?.cliDirs[0].id); tagged(s.newChat?.cliDirs[0].accountUuid)
        // Lookups across the snapshot still line up.
        XCTAssertEqual(s.account(forProfile: s.prompts[0].profileId)?.id, a.id)
        XCTAssertEqual(s.scheduled(forChat: info.id)?.chatId, info.id)
        XCTAssertEqual(s.replies(forChat: info.id).count, 1)
        XCTAssertTrue(s.accounts[0].sessions[0].info.isTerminalChat == false)
    }

    func testScopedNilIsUnchanged() {
        let s = snapshot(at: t, chat: "local_1", activity: t)
        XCTAssertEqual(s.scoped(nil).accounts, s.accounts)
    }

    func testMergeJoinsMacsInRecencyAndProfileOrder() throws {
        let a = snapshot(at: t, chat: "local_a", activity: t.addingTimeInterval(-600), promptAt: t.addingTimeInterval(-10))
        let b = snapshot(at: t.addingTimeInterval(5), chat: "local_b", activity: t.addingTimeInterval(-60), running: true,
                         promptAt: t.addingTimeInterval(-300)).scoped("dev-b")
        let m = try XCTUnwrap(Snapshot.merged([a, b]))
        XCTAssertEqual(m.at, t.addingTimeInterval(5))
        // Both Macs have a "default" account: two entries, the running one (Mac B) first.
        XCTAssertEqual(m.accounts.count, 2)
        XCTAssertEqual(m.accounts.map { MacScope.mac($0.id) }, ["dev-b", nil])
        XCTAssertEqual(Set(m.accounts.map(\.id)).count, 2, "ids stay unique across Macs")
        // Chats newest first across Macs.
        XCTAssertEqual(m.sessions.map { MacScope.raw($0.id) }, ["local_b", "local_a"])
        // Prompts oldest first across Macs.
        XCTAssertEqual(m.prompts.map { MacScope.raw($0.chatId) }, ["local_b", "local_a"])
        XCTAssertEqual(m.queue.count, 2)
        XCTAssertEqual(m.drafts.count, 2)
        XCTAssertEqual(m.newChat?.cliDirs.count, 2)
        XCTAssertEqual(m.hiddenAccounts.count, 2)
        XCTAssertNil(Snapshot.merged([]))
        XCTAssertEqual(Snapshot.merged([a])?.accounts, a.ordered().accounts)
    }

    func testContinueElsewhereStaysOnTheChatsMac() throws {
        // Mac A's chat on a limited account; Mac B has an account with room and a terminal login.
        var a = snapshot(at: t, chat: "local_a", activity: t)
        a.accounts[0].fiveHour = LimitForecast(percent: 100)
        a.accounts[0].sessions[0].tail.lastRateLimit = RateLimitHit(at: t, kind: .fiveHour, text: "limit")
        var b = snapshot(at: t, chat: "local_b", profile: "account-2", activity: t)
        b.accounts[0].accountUuid = "other/org"
        let merged = try XCTUnwrap(Snapshot.merged([a, b.scoped("dev-b")]))
        let chat = try XCTUnwrap(merged.sessions.first { $0.id == "local_a" })
        XCTAssertTrue(LimitPolicy.continueTargets(for: chat, in: merged, now: t).isEmpty)
        // The same account on the chat's own Mac is offered.
        let one = try XCTUnwrap(Snapshot.merged([a, b]))
        XCTAssertEqual(LimitPolicy.continueTargets(for: chat, in: one, now: t).map(\.profileId), ["terminal"])
    }

    func testMergeWorstSystemLevel() throws {
        var a = snapshot(at: t, chat: "a", activity: t)
        var b = snapshot(at: t, chat: "b", activity: t).scoped("k")
        a.systemLevel = .ok
        b.systemLevel = .critical
        b.engineOwner = false
        XCTAssertEqual(Snapshot.merged([a, b])?.systemLevel, .critical)
        XCTAssertEqual(Snapshot.merged([a, b])?.engineOwner, false)
    }

    func testJobScoped() {
        let j = Job(id: "job-1", requestId: "r", command: "reply", target: "local_1", status: .running, at: t)
        XCTAssertEqual(j.scoped(nil), j)
        let s = j.scoped("dev-b")
        XCTAssertEqual(MacScope.mac(s.id), "dev-b")
        XCTAssertEqual(MacScope.raw(s.target ?? ""), "local_1")
    }

    // MARK: Wire

    func testMacIdIsOptionalOnTheWire() throws {
        let old = #"{"token":"t","deviceId":"dev-1","macName":"Mac"}"#
        let r = try WireCoder.decoder.decode(PairResponse.self, from: Data(old.utf8))
        XCTAssertNil(r.macId)
        let status = BridgeStatus(macName: "Mac", version: "1", warnings: [], pushConfigured: false, macId: "mac-1")
        let back = try WireCoder.decoder.decode(BridgeStatus.self, from: WireCoder.encoder.encode(status))
        XCTAssertEqual(back.macId, "mac-1")
        let qr = PairingPayload(macName: "Mac", hosts: [], port: 7433, code: "123456", macId: "mac-1")
        XCTAssertEqual(try WireCoder.decoder.decode(PairingPayload.self, from: WireCoder.encoder.encode(qr)).macId, "mac-1")
    }
}
