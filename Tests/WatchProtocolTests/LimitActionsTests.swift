import XCTest
@testable import WatchProtocol

final class LimitActionsTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_790_600_000)

    func session(_ id: String = "local_1", profile: String = "account-1", activity: SessionStatus.Activity = .failed,
                 last: TranscriptTail.Last = .rateLimited, resetsAt: Date? = nil, cli: String? = "c1",
                 terminal: Bool = false, open: Bool? = nil, pendingPermission: Bool = false) -> SessionStatus {
        var info = SessionInfo(id: id, cliSessionId: cli, priorCliSessionIds: [], profileId: profile, accountUuid: "a",
                               title: "Fix bug", cwd: "/tmp/x", model: nil, permissionMode: nil, lastActivityAt: now,
                               isArchived: false, desktopError: nil, desktopErrorAt: nil, hasPendingPermission: pendingPermission)
        info.isTerminal = terminal ? true : nil
        info.openInTerminal = open
        let hit = last == .rateLimited ? RateLimitHit(at: now.addingTimeInterval(-60), resetsAt: resetsAt, kind: .fiveHour, text: "Limit reached") : nil
        return SessionStatus(info: info, activity: activity, tail: TranscriptTail(last: last, lastAt: now, lastRateLimit: hit),
                             tasks: [], tokens5h: 0, tokens7d: 0)
    }

    func account(_ id: String, name: String, uuid: String, members: [String], state: AccountState = .free,
                 limitedUntil: Date? = nil, five: Double? = 20, sessions: [SessionStatus] = []) -> AccountStatus {
        AccountStatus(profile: Profile(id: id, name: name, dataDir: URL(fileURLWithPath: "/tmp/" + id)), memberProfileIds: members,
                      alsoOpenIn: [], accountUuid: uuid, running: true, pid: nil, state: state, limitedUntil: limitedUntil,
                      limitKind: state == .limited ? .fiveHour : nil, fiveHour: LimitForecast(percent: five),
                      weekly: LimitForecast(percent: 10), tokens5h: 0, tokens7d: 0, tokensPerHourNow: 0, sessions: sessions,
                      retryMode: .ui)
    }

    /// The chat's account (limited) plus two others with terminal logins and one without.
    func snapshot(_ s: SessionStatus, queue: [RetryItem] = [], scheduled: [ScheduledContinue] = [],
                  others: [AccountStatus]? = nil) -> Snapshot {
        let mine = account("account-1", name: "Work", uuid: "u1", members: ["account-1", "terminal"], state: .limited,
                           limitedUntil: now.addingTimeInterval(3600), five: 100, sessions: [s])
        let accts = others ?? [
            account("account-2", name: "Home", uuid: "u2", members: ["account-2", "terminal:claude-2"], five: 70),
            account("terminal:claude-3", name: "Spare", uuid: "u3", members: ["terminal:claude-3"], five: 5),
            account("account-4", name: "Desktop only", uuid: "u4", members: ["account-4"], five: 0),
        ]
        return Snapshot(at: now, accounts: [mine] + accts, queue: queue, engineOwner: true, scanning: false, scheduled: scheduled)
    }

    func testStoppedOnLimit() {
        XCTAssertTrue(LimitPolicy.isStoppedOnLimit(session()))
        XCTAssertTrue(LimitPolicy.isStoppedOnLimit(session(activity: .idle)))
        XCTAssertFalse(LimitPolicy.isStoppedOnLimit(session(activity: .working)))
        XCTAssertFalse(LimitPolicy.isStoppedOnLimit(session(activity: .idle, last: .assistantDone)))
    }

    func testResetComesFromTheMessageElseTheAccount() {
        let r = now.addingTimeInterval(900)
        XCTAssertEqual(LimitPolicy.resetAt(session(resetsAt: r), account: nil), r)
        let s = session()
        XCTAssertEqual(LimitPolicy.resetAt(s, account: snapshot(s).accounts[0]), now.addingTimeInterval(3600))
        XCTAssertNil(LimitPolicy.resetAt(s, account: nil))
    }

    func testTargetsAreOtherAccountsWithRoomAndATerminalLoginMostRoomFirst() {
        let s = session()
        let t = LimitPolicy.continueTargets(for: s, in: snapshot(s), now: now)
        XCTAssertEqual(t.map(\.profileId), ["terminal:claude-3", "terminal:claude-2"])
        XCTAssertEqual(t.first?.accountName, "Spare")
        // Limited or full accounts don't count; the same login under another card doesn't either.
        let others = [
            account("account-2", name: "Home", uuid: "u2", members: ["terminal:claude-2"], state: .limited, limitedUntil: now.addingTimeInterval(60)),
            account("account-5", name: "Full", uuid: "u5", members: ["terminal:claude-5"], five: 100),
            account("account-6", name: "Same login", uuid: "u1", members: ["terminal:claude-6"]),
        ]
        XCTAssertTrue(LimitPolicy.continueTargets(for: s, in: snapshot(s, others: others), now: now).isEmpty)
        // A limit that already passed is room again.
        let passed = [account("account-2", name: "Home", uuid: "u2", members: ["terminal:claude-2"], state: .limited,
                              limitedUntil: now.addingTimeInterval(-5))]
        XCTAssertEqual(LimitPolicy.continueTargets(for: s, in: snapshot(s, others: passed), now: now).count, 1)
        // Nothing to copy without a CLI session.
        let noCli = session(cli: nil)
        XCTAssertTrue(LimitPolicy.continueTargets(for: noCli, in: snapshot(noCli), now: now).isEmpty)
    }

    func testActionsOfferOnlyWhatCanWork() {
        let s = session()
        XCTAssertEqual(LimitPolicy.actions(for: s, in: snapshot(s), now: now), [.continueNow, .otherAccount, .waitForReset, .openOnMac])
        // No other account, no known reset, no queue item.
        let lone = Snapshot(at: now, accounts: [account("account-1", name: "Work", uuid: "u1", members: ["account-1"], sessions: [s])],
                            queue: [], engineOwner: true, scanning: false)
        XCTAssertEqual(LimitPolicy.actions(for: s, in: lone, now: now), [.continueNow, .openOnMac])
        // A waiting retry item adds "retry now"; a scheduled continue keeps "wait" even with no reset known.
        let item = RetryItem(sessionId: s.id, cliSessionId: "c1", profileId: "account-1", title: "Fix bug", cwd: "/tmp/x",
                             failedAt: now, resetsAt: nil, status: .waiting, attempts: 0, lastAttemptAt: nil, lastMode: nil, note: nil)
        var q = lone; q.queue = [item]
        q.scheduled = [ScheduledContinue(chatId: s.id, profileId: "account-1", title: "Fix bug", fireAt: now.addingTimeInterval(60))]
        XCTAssertEqual(LimitPolicy.actions(for: s, in: q, now: now), [.continueNow, .waitForReset, .retryNow, .openOnMac])
        XCTAssertEqual(LimitPolicy.retryItem(for: s, in: q)?.id, item.id)
        // Not stopped on a limit: nothing.
        let working = session(activity: .working, last: .assistantTool)
        XCTAssertTrue(LimitPolicy.actions(for: working, in: snapshot(working), now: now).isEmpty)
    }

    func testComposerIsHiddenWhenTypingCantWork() {
        let ok = session(activity: .idle, last: .assistantDone)
        XCTAssertTrue(ComposerPolicy.canType(chat: ok, prompts: []))
        XCTAssertNil(ComposerPolicy.block(chat: session(activity: .working, last: .assistantTool), prompts: []), "busy chats queue replies")
        XCTAssertEqual(ComposerPolicy.block(chat: nil, prompts: []), .unknownChat)
        XCTAssertEqual(ComposerPolicy.block(chat: session(), prompts: []), .limitHit)

        let prompt = PendingPrompt(id: "p", chatId: ok.id, profileId: "account-1", chatTitle: "Fix bug", toolName: "ExitPlanMode",
                                   summary: "plan", source: .desktop, kind: .question, at: now)
        XCTAssertEqual(ComposerPolicy.block(chat: ok, prompts: [prompt]), .prompt)
        XCTAssertEqual(ComposerPolicy.block(chat: session(), prompts: [prompt]), .prompt, "the prompt card wins over the limit")
        var other = prompt; other.chatId = "local_9"
        XCTAssertNil(ComposerPolicy.block(chat: ok, prompts: [other]), "another chat's prompt doesn't matter")

        XCTAssertEqual(ComposerPolicy.block(chat: session(activity: .waiting, last: .assistantTool), prompts: []), .waitingOnMac)
        XCTAssertEqual(ComposerPolicy.block(chat: session(activity: .idle, last: .assistantDone, pendingPermission: true), prompts: []),
                       .waitingOnMac)
        // A closed terminal chat resumes by its CLI id; without one nothing can reach it.
        XCTAssertNil(ComposerPolicy.block(chat: session(activity: .idle, last: .assistantDone, terminal: true), prompts: []))
        XCTAssertEqual(ComposerPolicy.block(chat: session(activity: .idle, last: .assistantDone, cli: nil, terminal: true), prompts: []),
                       .unreachable)
        XCTAssertNil(ComposerPolicy.block(chat: session(activity: .idle, last: .assistantDone, cli: nil, terminal: true, open: true),
                                          prompts: []))
        for b in [ComposerPolicy.Block.unknownChat, .prompt, .waitingOnMac, .limitHit, .unreachable, .commandEnded] { XCTAssertFalse(b.reason.isEmpty) }
    }

    func testScheduledTravelsAndOldSnapshotsDecode() throws {
        let s = session()
        let c = ScheduledContinue(chatId: s.id, profileId: "account-1", title: "Fix bug", fireAt: now, createdAt: now, note: "x")
        let snap = snapshot(s, scheduled: [c])
        let back = try WireCoder.decoder.decode(Snapshot.self, from: WireCoder.encoder.encode(snap))
        XCTAssertEqual(back.scheduled, [c])
        XCTAssertEqual(back.scheduled(forChat: s.id)?.text, "continue")
        XCTAssertNil(back.scheduled(forChat: "nope"))
        let old = #"{"at":1790600000,"accounts":[],"queue":[],"engineOwner":false,"scanning":false}"#
        XCTAssertTrue(try WireCoder.decoder.decode(Snapshot.self, from: Data(old.utf8)).scheduled.isEmpty)
    }

    func testBodiesDecodeWithOptionalFieldsMissing() throws {
        let e = try WireCoder.decoder.decode(ContinueElsewhereBody.self, from: Data(#"{"requestId":"r"}"#.utf8))
        XCTAssertNil(e.toProfileId); XCTAssertNil(e.text)
        let s = try WireCoder.decoder.decode(ScheduleContinueBody.self, from: Data(#"{"requestId":"r"}"#.utf8))
        XCTAssertNil(s.at)
        let at = try WireCoder.decoder.decode(ScheduleContinueBody.self, from: WireCoder.encoder.encode(ScheduleContinueBody(at: now)))
        XCTAssertEqual(at.at, now)
    }
}
