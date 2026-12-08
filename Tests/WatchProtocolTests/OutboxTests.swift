import XCTest
@testable import WatchProtocol

final class OutboxTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_796_000_000)

    func answer(_ cid: String = LiveID.make(), prompt: String = "local_1:toolu_1") throws -> (LiveCommand, OutboxEffect) {
        (try LiveCommand(cid: cid, path: "/v1/chats/local_1/prompt", body: PromptAnswerBody(requestId: cid, promptId: prompt, decision: .allow)),
         .answer(chatId: "local_1", promptId: prompt, toolUseId: "toolu_1"))
    }

    func reply(_ cid: String = LiveID.make(), text: String = "yes") throws -> (LiveCommand, OutboxEffect) {
        (try LiveCommand(cid: cid, path: "/v1/chats/local_1/reply", body: ReplyBody(requestId: cid, text: text)),
         .reply(chatId: "local_1", text: text))
    }

    func testHappyPathLocalSentAcceptedDone() throws {
        var o = Outbox()
        let (cmd, eff) = try answer("c1")
        let e = o.add(cmd, effect: eff, online: true, now: t0)
        XCTAssertEqual(e.state, .local)
        XCTAssertEqual(e.cid, cmd.cid)
        XCTAssertEqual(o.hiddenPromptIds(), ["local_1:toolu_1"], "the card hides in the same frame as the tap")
        XCTAssertEqual(o.hiddenToolUseIds(), ["toolu_1"])
        XCTAssertEqual(o.workingChats(), ["local_1"])
        XCTAssertEqual(o.toSend().map(\.cid), ["c1"])
        o.markSent("c1", now: t0)
        XCTAssertEqual(o["c1"]?.state, .sent)
        XCTAssertEqual(o["c1"]?.attempts, 1)
        XCTAssertTrue(o.toSend().isEmpty)
        o.apply(ack: LiveAck(cid: "c1", job: "j-1", st: .running), now: t0 + 0.1)
        XCTAssertEqual(o["c1"]?.state, .accepted)
        XCTAssertEqual(o["c1"]?.job, "j-1")
        // The d frame carrying its effect names the cid.
        o.apply(.applied(LiveChange(refs: [LiveRef(.prompt, "local_1:toolu_1")], causes: ["c1"])), now: t0 + 0.2)
        XCTAssertEqual(o["c1"]?.state, .done)
        XCTAssertFalse(o["c1"]!.showsOverlay)
        o.removeDone()
        XCTAssertTrue(o.entries.isEmpty)
    }

    func testJobOpsMoveEntries() throws {
        var o = Outbox()
        let (cmd, eff) = try answer("c1")
        o.add(cmd, effect: eff, online: true, now: t0)
        o.markSent("c1", now: t0)
        let job = Job(id: "j", requestId: "c1", command: "prompt", target: "local_1", status: .running, at: t0)
        o.apply(.applied(LiveChange(jobs: [job])))
        XCTAssertEqual(o["c1"]?.state, .accepted)
        var done = job; done.status = .done
        o.apply(job: done, now: t0)
        XCTAssertEqual(o["c1"]?.state, .done)

        let (c2, e2) = try reply("c2")
        o.add(c2, effect: e2, online: true, now: t0)
        o.markSent("c2", now: t0)
        var failed = job; failed.requestId = "c2"; failed.status = .failed; failed.reason = "chat is gone"
        o.apply(.reset(LiveChange(jobs: [failed])), now: t0)
        XCTAssertEqual(o["c2"]?.state, .failed)
        XCTAssertEqual(o["c2"]?.reason, "chat is gone")
    }

    func testRefusedAckFails() throws {
        var o = Outbox()
        let (cmd, eff) = try answer("c1")
        o.add(cmd, effect: eff, online: true, now: t0)
        o.markSent("c1", now: t0)
        o.apply(ack: LiveAck(cid: "c1", st: .failed, reason: "no such prompt"), now: t0)
        XCTAssertEqual(o["c1"]?.state, .failed)
        XCTAssertEqual(o["c1"]?.reason, "no such prompt")
        XCTAssertTrue(o.hiddenPromptIds().isEmpty, "the card comes back with the error")
        o.apply(ack: LiveAck(cid: "c2", st: .running))   // unknown cid: ignored
        XCTAssertEqual(o.entries.count, 1)
        o.apply(ack: LiveAck(cid: "c1", st: .blocked), now: t0)
        XCTAssertEqual(o["c1"]?.reason, "no such prompt", "failed stays failed")
    }

    func testAckForFinishedJobIsDone() throws {
        var o = Outbox()
        let (cmd, eff) = try reply("c1")
        o.add(cmd, effect: eff, online: true, now: t0)
        o.markSent("c1", now: t0)
        o.apply(ack: LiveAck(cid: "c1", job: "j", st: .done), now: t0)
        XCTAssertEqual(o["c1"]?.state, .done)
        o.apply(ack: LiveAck(cid: "c1", job: "j", st: .running), now: t0)
        XCTAssertEqual(o["c1"]?.state, .done, "done is final")
        o.apply(ack: LiveAck(cid: "c1", job: "j", st: .failed), now: t0)
        XCTAssertEqual(o["c1"]?.state, .done)
    }

    func testNoAckTimesOut() throws {
        var o = Outbox()
        let (cmd, eff) = try answer("c1")
        o.add(cmd, effect: eff, online: true, now: t0)
        o.markSent("c1", now: t0)
        o.tick(now: t0 + 29)
        XCTAssertEqual(o["c1"]?.state, .sent)
        o.tick(now: t0 + 30)
        XCTAssertEqual(o["c1"]?.state, .failed)
        XCTAssertEqual(o["c1"]?.reason, Outbox.reasonNoAck)
        // A late ack: the Mac did get it.
        o.apply(ack: LiveAck(cid: "c1", job: "j", st: .accepted), now: t0 + 31)
        XCTAssertEqual(o["c1"]?.state, .accepted)
        XCTAssertNil(o["c1"]?.reason)
    }

    func testAcceptedAnswerWhosePromptStaysOpenFails() throws {
        var o = Outbox()
        let snap = LiveFixture.snapshot()
        let prompt = snap.prompts[0]
        var st = LiveState()
        _ = st.apply(.snap(LiveSnap(epoch: "e", seq: 1, state: LiveEntities(snapshot: snap))))
        let (cmd, eff) = try answer("c1", prompt: prompt.id)
        o.add(cmd, effect: eff, online: true, now: t0)
        o.markSent("c1", now: t0)
        o.apply(ack: LiveAck(cid: "c1", job: "j", st: .running), now: t0)
        o.tick(now: t0 + 10, state: st)                // the Mac's own check (up to ~15 s) still runs: no verdict yet
        XCTAssertEqual(o["c1"]?.state, .accepted)
        o.tick(now: t0 + 44, state: st)
        XCTAssertEqual(o["c1"]?.state, .accepted)
        o.tick(now: t0 + 600)                       // without state: no prompt check, accepted never times out
        XCTAssertEqual(o["c1"]?.state, .accepted)
        o.tick(now: t0 + 45, state: st)
        XCTAssertEqual(o["c1"]?.state, .failed)
        XCTAssertEqual(o["c1"]?.reason, Outbox.reasonStillOpen)
        // Retry with the same cid.
        o.retry("c1", online: true, now: t0 + 11)
        XCTAssertEqual(o["c1"]?.state, .local)
        XCTAssertEqual(o["c1"]?.cid, "c1")
        XCTAssertNil(o["c1"]?.reason)
        o.markSent("c1", now: t0 + 11)
        XCTAssertEqual(o["c1"]?.attempts, 2)
    }

    func testOfflineRepliesQueueAndSendInOrder() throws {
        var o = Outbox()
        let (r1, e1) = try reply("r1", text: "one")
        let (r2, e2) = try reply("r2", text: "two")
        let (a, ea) = try answer("a1")
        o.add(r1, effect: e1, online: false, now: t0)
        o.add(r2, effect: e2, online: false, now: t0 + 1)
        o.add(a, effect: ea, online: false, now: t0 + 2)
        XCTAssertEqual(o["r1"]?.state, .queuedOffline)
        XCTAssertEqual(o["a1"]?.state, .local, "answers don't queue: they expire")
        XCTAssertEqual(o.replies(chat: "local_1").map(\.cid), ["r1", "r2"], "bubbles drawn while offline")
        o.tick(now: t0 + 600)
        XCTAssertEqual(o["r1"]?.state, .queuedOffline, "offline replies never expire")
        XCTAssertEqual(o["a1"]?.state, .failed)
        XCTAssertEqual(o["a1"]?.reason, Outbox.reasonUnreachable)
        // Connected: in order.
        XCTAssertEqual(o.toSend().map(\.cid), ["r1", "r2"])
        for e in o.toSend() { o.markSent(e.cid, now: t0 + 601) }
        XCTAssertEqual(o["r2"]?.state, .sent)
    }

    func testDisconnectPutsUnackedWritesBack() throws {
        var o = Outbox()
        let (r, er) = try reply("r1")
        let (a, ea) = try answer("a1")
        let (s, _) = try reply("s1")
        o.add(r, effect: er, online: true, now: t0)
        o.add(a, effect: ea, online: true, now: t0)
        o.add(s, effect: .stop(chatId: "local_9"), online: true, now: t0)
        XCTAssertEqual(o.stoppingChats(), ["local_9"])
        for e in o.toSend() { o.markSent(e.cid, now: t0) }
        o.apply(ack: LiveAck(cid: "s1", job: "j", st: .running), now: t0)
        o.disconnected(now: t0 + 5)
        XCTAssertEqual(o["r1"]?.state, .queuedOffline)
        XCTAssertEqual(o["a1"]?.state, .local)
        XCTAssertEqual(o["s1"]?.state, .accepted, "the Mac has it")
        XCTAssertEqual(o.toSend().map(\.cid).sorted(), ["a1", "r1"])
        // The answer's clock keeps running from its write.
        o.tick(now: t0 + 30)
        XCTAssertEqual(o["a1"]?.state, .failed)
        XCTAssertEqual(o["a1"]?.reason, Outbox.reasonNoAck)
    }

    func testMacsAreSeparate() throws {
        var o = Outbox()
        let (r, er) = try reply("r1")
        o.add(r, effect: er, mac: "mac-b", online: true, now: t0)
        XCTAssertTrue(o.toSend().isEmpty)
        XCTAssertEqual(o.toSend(mac: "mac-b").map(\.cid), ["r1"])
        o.markSent("r1", now: t0)
        o.disconnected(now: t0)
        XCTAssertEqual(o["r1"]?.state, .sent, "another Mac's socket")
        o.disconnected(mac: "mac-b", now: t0)
        XCTAssertEqual(o["r1"]?.state, .queuedOffline)
    }

    func testAddingTheSameCidTwiceKeepsOne() throws {
        var o = Outbox()
        let (r, er) = try reply("r1")
        o.add(r, effect: er, online: true, now: t0)
        o.markSent("r1", now: t0)
        let again = o.add(r, effect: er, online: true, now: t0 + 1)
        XCTAssertEqual(again.state, .sent)
        XCTAssertEqual(o.entries.count, 1)
        o.dismiss("r1")
        XCTAssertTrue(o.entries.isEmpty)
    }

    func testTransitionTable() {
        typealias S = OutboxEntry.State
        let all: [S] = [.local, .sent, .accepted, .done, .queuedOffline, .failed]
        for s in all { XCTAssertFalse(Outbox.allows(.done, s), "done is final (\(s))") }
        XCTAssertTrue(Outbox.allows(.local, .sent))
        XCTAssertTrue(Outbox.allows(.sent, .accepted))
        XCTAssertTrue(Outbox.allows(.accepted, .done))
        XCTAssertTrue(Outbox.allows(.failed, .local))
        XCTAssertFalse(Outbox.allows(.accepted, .sent), "never back to sent once acked")
        XCTAssertFalse(Outbox.allows(.accepted, .local))
        XCTAssertFalse(Outbox.allows(.failed, .failed))
        XCTAssertFalse(Outbox.allows(.local, .local))
    }

    func testPersists() throws {
        var o = Outbox()
        let (r, er) = try reply("r1")
        let (a, ea) = try answer("a1")
        o.add(r, effect: er, online: false, now: t0)
        o.add(a, effect: ea, online: true, now: t0)
        o.markSent("a1", now: t0)
        let back = try WireCoder.decoder.decode(Outbox.self, from: WireCoder.encoder.encode(o))
        XCTAssertEqual(back, o)
        XCTAssertEqual(try WireCoder.decoder.decode(OutboxEntry.State.self, from: Data(#""queued-offline""#.utf8)), .queuedOffline)
    }
}
