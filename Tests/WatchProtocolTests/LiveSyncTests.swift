import XCTest
@testable import WatchProtocol

final class LiveSyncTests: XCTestCase {
    let epoch = "m4q7"

    func json<T: Encodable>(_ v: T) -> Data { LiveFixture.json(v) }
    func wire(_ f: LiveFrame) throws -> LiveFrame { try LiveCodec.decode(json: LiveCodec.data(f)) }

    /// A phone state that has applied a snapshot of `s` at `seq`.
    func loaded(_ s: Snapshot, seq: UInt64 = 100) -> LiveState {
        var st = LiveState()
        _ = st.apply(.snap(LiveSnap(epoch: epoch, seq: seq, state: LiveEntities(snapshot: s))))
        return st
    }

    /// Diffs a → b, sends it through the wire as a `d` frame, applies it to a state holding a, and checks the
    /// result is b, entity for entity and as a legacy snapshot. Returns the frame's JSON size.
    @discardableResult
    func assertRoundTrip(_ a: Snapshot, _ b: Snapshot, patch: Bool = true, file: StaticString = #filePath, line: UInt = #line) throws -> Int {
        let ea = LiveEntities(snapshot: a), eb = LiveEntities(snapshot: b)
        let ops = ea.diff(to: eb, patch: patch)
        var st = loaded(a)
        let frame = LiveFrame.delta(LiveDelta(s: st.seq + 1, ops: ops))
        let bytes = try LiveCodec.data(frame)
        let r = st.apply(try LiveCodec.decode(json: bytes))
        guard case .applied = r else { XCTFail("not applied: \(r)", file: file, line: line); return bytes.count }
        var expected = eb
        if ops.isEmpty { expected.meta.at = ea.meta.at }   // `at` alone is not a change
        XCTAssertEqual(st.entities, expected, file: file, line: line)
        var bs = b
        if ops.isEmpty { bs.at = a.at }
        XCTAssertEqual(json(st.snapshot), json(bs), "derived snapshot", file: file, line: line)
        if !patch { XCTAssertFalse(ops.contains { if case .chatPatch = $0 { true } else { false } }, file: file, line: line) }
        return bytes.count
    }

    // MARK: Entities ↔ Snapshot

    func testSnapshotToEntitiesAndBackIsIdentity() throws {
        let s = LiveFixture.snapshot()
        let e = LiveEntities(snapshot: s)
        XCTAssertEqual(e.accounts.count, 9)
        XCTAssertEqual(e.chats.count, 30)
        XCTAssertTrue(e.accounts.values.allSatisfy { $0.account.sessions.isEmpty })
        XCTAssertEqual(json(e.snapshot), json(s))
        // Through the wire inside a snap.
        let snap = try wire(.snap(LiveSnap(epoch: epoch, seq: 7, state: e)))
        guard case .snap(let back) = snap else { return XCTFail() }
        XCTAssertEqual(back.state, e)
        XCTAssertEqual(json(back.state.snapshot), json(s))
    }

    func testDerivedOrderToleratesMissingAndUnlistedIds() {
        var e = LiveEntities(snapshot: LiveFixture.snapshot())
        let ids = e.meta.acctOrder
        e.meta.acctOrder = ["nope"] + Array(ids.dropFirst(2))   // first two unlisted, a stray id
        let order = e.snapshot.accounts.map(\.id)
        XCTAssertEqual(order.count, 9)
        XCTAssertEqual(Array(order.prefix(7)), Array(ids.dropFirst(2)))
        XCTAssertEqual(Set(order.suffix(2)), Set(ids.prefix(2)))
    }

    func testLiveAccountWireForm() throws {
        let a = LiveFixture.snapshot().accounts[0]
        let la = LiveAccount(a)
        let obj = try JSONSerialization.jsonObject(with: json(la)) as! [String: Any]
        XCTAssertEqual(obj["chats"] as? [String], a.sessions.map(\.id))
        XCTAssertEqual((obj["sessions"] as? [Any])?.count, 0)
        XCTAssertEqual(try WireCoder.decoder.decode(LiveAccount.self, from: json(la)), la)
    }

    // MARK: Frames

    func testEveryFrameRoundTrips() throws {
        let s = LiveFixture.snapshot()
        let chat = s.accounts[0].sessions[0]
        let frames: [LiveFrame] = [
            .hello(LiveHello(epoch: epoch, seq: 48211, sub: "local_a2", hb: 25)),
            .hello(LiveHello()),
            .cmd(try LiveCommand(cid: "01JEXK5Z8Q3N7T2V4W6Y8A0C2E", path: "/v1/chats/local_a2/prompt",
                                 body: PromptAnswerBody(requestId: "01JEXK5Z8Q3N7T2V4W6Y8A0C2E", promptId: "k-1", decision: .allow))),
            .sub(chat: "local_a2", cursors: true), .unsub(chat: "local_a2"),
            .resync(LiveResync(from: 48215, epoch: epoch)), .resync(LiveResync()),
            .watchSystem, .unwatchSystem, .hb(s: 48217),
            .snap(LiveSnap(epoch: epoch, seq: 1, state: LiveEntities(snapshot: s))),
            .resume(LiveResume(epoch: epoch, from: 48212, to: 48214)),
            .delta(LiveDelta(s: 9, ops: [
                .acct(LiveAccount(s.accounts[1])), .chat(chat), .prompt(s.prompts[0]), .reply(s.replies[0]),
                .draft(chatId: chat.id, ChatDraft(text: "x", source: .phone, at: LiveFixture.t0)),
                .job(Job(id: "j-1", requestId: "c-1", command: "prompt", target: chat.id, status: .done, at: LiveFixture.t0)),
                .remove(.prompt, id: "p", how: .answered, by: "c-1"), .remove(.chat, id: "c"),
                .chatPatch(id: chat.id, ChatPatch(activity: .idle, unset: ["work"])),
                .meta({ var m = MetaPatch(); m.scanning = true; m.unset = ["newChat"]; return m }()),
            ], c: ["c-1"])),
            .ack(LiveAck(cid: "c-1", job: "j-81", st: .running)),
            .ack(LiveAck(cid: "c-2", st: .failed, reason: "no such prompt")),
            .msgs(LiveMessages(chatId: chat.id, messages: [ChatMessage(id: "m1", kind: .user, at: LiveFixture.t0, text: "hi")], reset: true, cursor: "c9")),
            .work(chatId: chat.id, work: LiveWork(running: [RunningTool(id: "t", name: "Bash", summary: "ls", startedAt: LiveFixture.t0)])),
            .system(SystemHealth(at: LiveFixture.t0, level: .ok, reasons: [], pressure: .ok, memTotal: 16, memUsed: 8, memCompressed: 1,
                                 swapUsed: 0, swapTotal: 0, diskFree: 7, diskTotal: 926, load1: 1, load5: 1, cores: 10, thermal: "nominal",
                                 apps: [], cleanable: [], history: [],
                                 auto: AutoActSummary(enabled: false, afterSeconds: 60, quitApps: [], closeIdleClaude: false, cleanTargets: []))),
        ]
        for f in frames {
            XCTAssertEqual(try wire(f), f, f.type)
        }
    }

    func testDocExamplesDecode() throws {
        func d(_ s: String) throws -> LiveFrame { try LiveCodec.decode(.text(s)) }
        XCTAssertEqual(try d(#"{"t":"hello","proto":5,"epoch":"m4q7","seq":48211,"caps":["z","cmd"],"sub":"local_a2","hb":25}"#),
                       .hello(LiveHello(proto: 5, epoch: "m4q7", seq: 48211, caps: ["z", "cmd"], sub: "local_a2", hb: 25)))
        XCTAssertEqual(try d(#"{"t":"resume","epoch":"m4q7","from":48212,"to":48214}"#),
                       .resume(LiveResume(epoch: "m4q7", from: 48212, to: 48214)))
        XCTAssertEqual(try d(#"{"t":"d","s":48215,"ops":[{"o":"chat~","id":"local_a2","set":{"activity":"idle"}}]}"#),
                       .delta(LiveDelta(s: 48215, ops: [.chatPatch(id: "local_a2", ChatPatch(activity: .idle))])))
        guard case .cmd(let c) = try d(#"{"t":"cmd","cid":"01JEXK5Z8Q3N7T2V4W6Y8A0C2E","m":"POST","p":"/v1/chats/local_a2/prompt","b":{"promptId":"k-3fa9c2d1","decision":"allow","requestId":"01JEXK5Z8Q3N7T2V4W6Y8A0C2E"}}"#)
        else { return XCTFail() }
        let body = try WireCoder.decoder.decode(PromptAnswerBody.self, from: c.bodyData())
        XCTAssertEqual(body.promptId, "k-3fa9c2d1"); XCTAssertEqual(body.decision, .allow)
        XCTAssertEqual(try d(#"{"t":"ack","cid":"01JEXK5Z8Q3N7T2V4W6Y8A0C2E","job":"j-81","st":"running"}"#),
                       .ack(LiveAck(cid: "01JEXK5Z8Q3N7T2V4W6Y8A0C2E", job: "j-81", st: .running)))
        guard case .delta(let r) = try d(#"{"t":"d","s":48217,"c":["01JEXK"],"ops":[{"o":"prompt-","id":"k-3fa9c2d1","how":"answered"},{"o":"chat~","id":"local_a2","set":{"activity":"working"}},{"o":"job","v":{"id":"j-81","requestId":"01JEXK","command":"prompt","status":"done","at":1796000000}}]}"#)
        else { return XCTFail() }
        XCTAssertEqual(r.c, ["01JEXK"])
        XCTAssertEqual(r.ops.first, .remove(.prompt, id: "k-3fa9c2d1", how: .answered))
        XCTAssertEqual(try d(#"{"t":"hb","s":48217}"#), .hb(s: 48217))
        XCTAssertEqual(try d(#"{"t":"resync","from":48215}"#), .resync(LiveResync(from: 48215)))
    }

    func testUnknownFramesOpsAndFieldsAreSkipped() throws {
        XCTAssertEqual(try LiveCodec.decode(.text(#"{"t":"future","x":1}"#)), .unknown("future"))
        guard case .delta(let d) = try LiveCodec.decode(.text(#"{"t":"d","s":101,"ops":[{"o":"gizmo","v":{}},{"o":"gizmo-","id":"g"},{"o":"chat~","id":"x","set":{"activity":"idle","shiny":true}}]}"#))
        else { return XCTFail() }
        XCTAssertEqual(d.ops[0], .unknown("gizmo"))
        XCTAssertEqual(d.ops[1], .unknown("gizmo-"))
        let removalUnknown = try WireCoder.decoder.decode(LiveOp.self, from: Data(#"{"o":"prompt-","id":"p","how":"vanished"}"#.utf8))
        XCTAssertEqual(removalUnknown, .remove(.prompt, id: "p", how: .gone))

        var st = loaded(LiveFixture.snapshot())
        let chatId = st.entities.chats.keys.sorted()[0]
        let r = st.apply(.delta(LiveDelta(s: 101, ops: [.unknown("gizmo"), .chatPatch(id: chatId, ChatPatch(activity: .failed))])))
        XCTAssertEqual(r, .applied(LiveChange(refs: [LiveRef(.chat, chatId)])))
        XCTAssertEqual(st.entities.chats[chatId]?.activity, .failed)
        XCTAssertEqual(st.apply(.unknown("future")), .ignored)
        // A meta unset this build doesn't know is ignored.
        var m = LiveMeta(); MetaPatch.decodeUnset(["shiny"]).apply(to: &m)
        XCTAssertEqual(m, LiveMeta())
    }

    // MARK: Reducer

    func testSnapThenDeltasApplyInOrder() {
        let s = LiveFixture.snapshot()
        var st = LiveState()
        XCTAssertFalse(st.isLoaded)
        XCTAssertNil(st.hello().seq)
        guard case .reset(let c) = st.apply(.snap(LiveSnap(epoch: epoch, seq: 100, state: LiveEntities(snapshot: s)))) else { return XCTFail() }
        XCTAssertEqual(c.refs.count, 9 + 30 + 1 + 1 + 1 + 1)   // accounts, chats, prompt, reply, draft, meta
        XCTAssertEqual(st.hello(), LiveHello(epoch: epoch, seq: 100))
        let id = s.accounts[0].sessions[0].id
        XCTAssertEqual(st.apply(.delta(LiveDelta(s: 101, ops: [.chatPatch(id: id, ChatPatch(activity: .waiting))]))),
                       .applied(LiveChange(refs: [LiveRef(.chat, id)])))
        XCTAssertEqual(st.apply(.delta(LiveDelta(s: 102, ops: [.remove(.prompt, id: s.prompts[0].id, how: .answered)]))),
                       .applied(LiveChange(refs: [LiveRef(.prompt, s.prompts[0].id)])))
        XCTAssertEqual(st.seq, 102)
        XCTAssertEqual(st.snapshot.accounts[0].sessions[0].activity, .waiting)
        XCTAssertTrue(st.snapshot.prompts.isEmpty)
    }

    func testDuplicatesAreDropped() {
        var st = loaded(LiveFixture.snapshot())
        let id = st.entities.chats.keys.sorted()[0]
        let d = LiveFrame.delta(LiveDelta(s: 101, ops: [.chatPatch(id: id, ChatPatch(tokens5h: 1))]))
        XCTAssertNotEqual(st.apply(d), .duplicate)
        let after = st
        XCTAssertEqual(st.apply(d), .duplicate)
        XCTAssertEqual(st.apply(.delta(LiveDelta(s: 50, ops: [.remove(.chat, id: id)]))), .duplicate)
        XCTAssertEqual(st, after)
    }

    func testGapAsksForResyncOnceThenResumeCatchesUp() {
        var st = loaded(LiveFixture.snapshot())
        let id = st.entities.chats.keys.sorted()[0]
        XCTAssertEqual(st.apply(.delta(LiveDelta(s: 103, ops: [.chatPatch(id: id, ChatPatch(tokens5h: 3))]))),
                       .needsResync(LiveResync(from: 100, epoch: epoch)))
        XCTAssertTrue(st.awaitingResync)
        XCTAssertEqual(st.apply(.delta(LiveDelta(s: 104, ops: []))), .awaitingResync, "asks only once")
        XCTAssertEqual(st.seq, 100)
        // The Mac answers: resume, then 101…104.
        XCTAssertEqual(st.apply(.resume(LiveResume(epoch: epoch, from: 101, to: 104))), .applied(.none))
        XCTAssertFalse(st.awaitingResync)
        for s in UInt64(101)...104 {
            guard case .applied = st.apply(.delta(LiveDelta(s: s, ops: [.chatPatch(id: id, ChatPatch(tokens5h: Double(s)))]))) else { return XCTFail() }
        }
        XCTAssertEqual(st.seq, 104)
        XCTAssertEqual(st.entities.chats[id]?.tokens5h, 104)
    }

    func testResumeChecks() {
        var st = loaded(LiveFixture.snapshot())
        XCTAssertEqual(st.apply(.resume(LiveResume(epoch: "other", from: 101, to: 102))), .needsResync(LiveResync(epoch: epoch)),
                       "another epoch: ask for a snapshot")
        st = loaded(LiveFixture.snapshot())
        XCTAssertEqual(st.apply(.resume(LiveResume(epoch: epoch, from: 105, to: 106))), .needsResync(LiveResync(from: 100, epoch: epoch)),
                       "starts after what we have")
        st = loaded(LiveFixture.snapshot())
        XCTAssertEqual(st.apply(.resume(LiveResume(epoch: epoch, from: 99, to: 101))), .applied(.none), "overlap is fine: old frames are duplicates")
    }

    func testDeltaBeforeAnySnapshotAsksForOne() {
        var st = LiveState()
        XCTAssertEqual(st.apply(.delta(LiveDelta(s: 1, ops: []))), .needsResync(LiveResync()))
        XCTAssertEqual(st.apply(.resume(LiveResume(epoch: epoch, from: 1, to: 1))), .awaitingResync)
    }

    func testHeartbeatAheadOfUsMeansAGap() {
        var st = loaded(LiveFixture.snapshot())
        XCTAssertEqual(st.apply(.hb(s: 100)), .ignored)
        XCTAssertEqual(st.apply(.hb(s: 102)), .needsResync(LiveResync(from: 100, epoch: epoch)))
        var empty = LiveState()
        XCTAssertEqual(empty.apply(.hb(s: 5)), .ignored)
    }

    func testFrameIsAtomic() {
        var st = loaded(LiveFixture.snapshot())
        let before = st
        let id = st.entities.chats.keys.sorted()[0]
        let r = st.apply(.delta(LiveDelta(s: 101, ops: [.remove(.chat, id: id), .chatPatch(id: "local_missing", ChatPatch(activity: .idle))])))
        XCTAssertEqual(r, .needsResync(LiveResync(epoch: epoch)), "patch for a chat we don't have: out of step")
        XCTAssertEqual(st.entities, before.entities, "nothing of the frame applied")
        XCTAssertEqual(st.seq, 100)
        // A snapshot fixes it.
        guard case .reset = st.apply(.snap(LiveSnap(epoch: epoch, seq: 101, state: before.entities))) else { return XCTFail() }
        XCTAssertFalse(st.awaitingResync)
    }

    func testVersionsOnlyGrow() {
        var st = loaded(LiveFixture.snapshot())
        let id = st.entities.chats.keys.sorted()[0]
        let ref = LiveRef(.chat, id)
        XCTAssertEqual(st.version(of: ref), 100)
        XCTAssertEqual(st.version(of: .meta), 100)
        _ = st.apply(.delta(LiveDelta(s: 101, ops: [.chatPatch(id: id, ChatPatch(tokens5h: 1))])))
        XCTAssertEqual(st.version(of: ref), 101)
        _ = st.apply(.delta(LiveDelta(s: 102, ops: [.remove(.chat, id: id)])))
        XCTAssertNil(st.version(of: ref))
        _ = st.apply(.delta(LiveDelta(s: 103, ops: [.chat(LiveFixture.snapshot().accounts[0].sessions[0])])))
        XCTAssertEqual(st.version(of: ref), 103)
        XCTAssertNil(st.version(of: LiveRef(.prompt, "nope")))
        // Many changes fold into the base without any version going down.
        var last: [LiveRef: UInt64] = [:]
        let ids = st.entities.chats.keys.sorted()
        let template = LiveFixture.snapshot().accounts[0].sessions[0]
        for i in 0..<(LiveState.maxVersions + 50) {
            let s = st.seq + 1
            let cid = i < 10 ? ids[i % ids.count] : "local_new_\(i)"
            let chat: SessionStatus = { var c = template; c.info.id = cid; return c }()
            _ = st.apply(.delta(LiveDelta(s: s, ops: [.chat(chat)])))
            for r in [LiveRef(.chat, ids[0]), LiveRef(.chat, ids[1]), ref] {
                if let v = st.version(of: r) { XCTAssertGreaterThanOrEqual(v, last[r] ?? 0); last[r] = v }
            }
        }
    }

    func testCausesAndJobsAreReported() {
        var st = loaded(LiveFixture.snapshot())
        let job = Job(id: "j-81", requestId: "cid-1", command: "prompt", target: "x", status: .done, at: LiveFixture.t0)
        let r = st.apply(.delta(LiveDelta(s: 101, ops: [.job(job)], c: ["cid-1"])))
        XCTAssertEqual(r, .applied(LiveChange(refs: [LiveRef(.job, "j-81")], causes: ["cid-1"], jobs: [job])))
        XCTAssertEqual(st.entities.job(forCommand: "cid-1"), job)
        st.pruneJobs(finishedBefore: LiveFixture.t0.addingTimeInterval(1))
        XCTAssertTrue(st.entities.jobs.isEmpty)
    }

    func testStatePersists() throws {
        var st = loaded(LiveFixture.snapshot())
        _ = st.apply(.delta(LiveDelta(s: 101, ops: [.remove(.reply, id: "r-1")])))
        let back = try WireCoder.decoder.decode(LiveState.self, from: json(st))
        XCTAssertEqual(back, st)
        XCTAssertEqual(back.hello(sub: "x").seq, 101)
        XCTAssertEqual(back.version(of: .meta), 100)
    }

    // MARK: Differ

    func testDifferRoundTrips() throws {
        let a = LiveFixture.snapshot()
        var cases: [(String, (inout Snapshot) -> Void)] = []
        cases.append(("nothing", { _ in }))
        cases.append(("only at", { $0.at = $0.at.addingTimeInterval(15) }))
        cases.append(("activity", { $0.accounts[0].sessions[0].activity = .working; $0.at += 1 }))
        cases.append(("tail + tokens + work", {
            $0.accounts[2].sessions[1].tail.lastAt = LiveFixture.t0.addingTimeInterval(5)
            $0.accounts[2].sessions[1].tokens5h += 50
            $0.accounts[2].sessions[1].work = LiveWork(running: [RunningTool(id: "t1", name: "Read", summary: "Read a.swift", startedAt: LiveFixture.t0)])
        }))
        cases.append(("work ends", { s in
            let i = s.accounts.firstIndex { $0.sessions.contains { $0.work != nil } }!
            let j = s.accounts[i].sessions.firstIndex { $0.work != nil }!
            s.accounts[i].sessions[j].work = nil
        }))
        cases.append(("title (full upsert)", { $0.accounts[1].sessions[0].info.title = "Renamed" }))
        cases.append(("new chat", { s in
            var c = s.accounts[3].sessions[0]; c.info.id = "local_new"; s.accounts[3].sessions.insert(c, at: 0)
        }))
        cases.append(("chat removed", { $0.accounts[5].sessions.removeLast() }))
        cases.append(("chat moves account", { s in
            let c = s.accounts[6].sessions.removeFirst(); s.accounts[7].sessions.append(c)
        }))
        cases.append(("chats reorder", { $0.accounts[0].sessions.reverse() }))
        cases.append(("accounts reorder", { $0.accounts.swapAt(0, 8) }))
        cases.append(("account removed", { $0.accounts.remove(at: 4) }))
        cases.append(("account usage", { $0.accounts[2].fiveHour.percent = 77; $0.accounts[2].state = .limited }))
        cases.append(("prompt added", { s in
            var p = s.prompts[0]; p.id = "k-new"; p.kind = .question; p.questions = [PromptQuestion(question: "Which?", options: [.init(label: "A"), .init(label: "B")])]
            s.prompts.append(p)
        }))
        cases.append(("prompt resolved", { $0.prompts.removeAll() }))
        cases.append(("reply queued and draft cleared", { s in
            s.replies.append(QueuedReply(id: "r-2", chatId: "x", text: "next", at: LiveFixture.t0)); s.drafts = [:]
        }))
        cases.append(("draft typed", { $0.drafts["local_z"] = ChatDraft(text: "hello", source: .phone, at: LiveFixture.t0) }))
        cases.append(("meta optionals cleared", { $0.systemLevel = nil; $0.newChat = nil }))
        cases.append(("meta optionals set", { $0.systemLevel = .critical; $0.newChat?.runCommandAllowed = true }))
        cases.append(("meta lists", { $0.moves.removeFirst(); $0.hiddenAccounts = []; $0.scheduled = []; $0.queue = []; $0.scanning = true }))
        cases.append(("everything at once", { s in
            s.accounts.reverse(); s.accounts[0].sessions.removeAll(); s.prompts = []; s.replies = []; s.engineOwner = false
            s.accounts[1].sessions[0].activity = .failed; s.at += 30
        }))
        for (name, change) in cases {
            var b = a
            change(&b)
            for patch in [true, false] {
                XCTAssertNoThrow(try assertRoundTrip(a, b, patch: patch), "\(name) patch=\(patch)")
            }
        }
    }

    func testDifferOutput() {
        let a = LiveFixture.snapshot()
        let ea = LiveEntities(snapshot: a)
        XCTAssertEqual(ea.diff(to: ea), [])
        var b = a; b.at += 100
        XCTAssertEqual(ea.diff(to: LiveEntities(snapshot: b)), [], "at alone is no change")
        b.accounts[0].sessions[0].activity = .working
        let id = a.accounts[0].sessions[0].id
        var p = MetaPatch(); p.at = b.at
        XCTAssertEqual(ea.diff(to: LiveEntities(snapshot: b)),
                       [.chatPatch(id: id, ChatPatch(activity: .working)), .meta(p)], "at rides along")
        XCTAssertEqual(ea.diff(to: LiveEntities(snapshot: b), patch: false).first, .chat(b.accounts[0].sessions[0]))
        var c = a; c.prompts = []
        var q = MetaPatch(); q.promptOrder = []
        XCTAssertEqual(ea.diff(to: LiveEntities(snapshot: c)), [.remove(.prompt, id: a.prompts[0].id), .meta(q)])
    }

    func testDifferFuzz() throws {
        var rng = SeededRNG(seed: 42)
        var a = LiveFixture.snapshot()
        for step in 0..<150 {
            var b = a
            for k in 0..<Int.random(in: 1...4, using: &rng) { mutate(&b, &rng, step: step * 10 + k) }   // unique keys
            try assertRoundTrip(a, b, patch: Bool.random(using: &rng))
            a = b
        }
    }

    func mutate(_ s: inout Snapshot, _ rng: inout SeededRNG, step: Int) {
        let t = LiveFixture.t0.addingTimeInterval(Double(step))
        let nonEmpty = s.accounts.indices.filter { !s.accounts[$0].sessions.isEmpty }
        switch Int.random(in: 0..<11, using: &rng) {
        case 0, 1, 2:
            guard let i = nonEmpty.randomElement(using: &rng) else { return }
            let j = s.accounts[i].sessions.indices.randomElement(using: &rng)!
            s.accounts[i].sessions[j].activity = [.working, .idle, .waiting, .failed].randomElement(using: &rng)!
            s.accounts[i].sessions[j].info.lastActivityAt = t
            if Bool.random(using: &rng) { s.accounts[i].sessions[j].tasks = [] }
        case 3:
            guard let i = nonEmpty.randomElement(using: &rng) else { return }
            s.accounts[i].sessions[0].info.title = "Title \(step)"
        case 4:
            guard !s.accounts.isEmpty else { return }
            let i = s.accounts.indices.randomElement(using: &rng)!
            var c = LiveFixture.chat(1000 + step, account: i, profileId: s.accounts[i].id, accountUuid: s.accounts[i].accountUuid ?? "")
            c.info.id = "local_fuzz_\(step)"
            s.accounts[i].sessions.insert(c, at: 0)
        case 5:
            guard let i = nonEmpty.randomElement(using: &rng) else { return }
            s.accounts[i].sessions.remove(at: s.accounts[i].sessions.indices.randomElement(using: &rng)!)
        case 6:
            s.accounts.shuffle(using: &rng)
        case 7:
            if s.prompts.isEmpty || Bool.random(using: &rng) {
                s.prompts.append(PendingPrompt(id: "p-\(step)", chatId: "c", profileId: "default", chatTitle: "T", toolName: "Bash",
                                               summary: "ls", source: .headless, at: t))
            } else { s.prompts.removeFirst() }
        case 8:
            if s.replies.isEmpty || Bool.random(using: &rng) { s.replies.append(QueuedReply(id: "r-\(step)", chatId: "c", text: "hi", at: t)) }
            else { s.replies.removeLast() }
            s.drafts["c\(step % 3)"] = Bool.random(using: &rng) ? ChatDraft(text: "d\(step)", source: .phone, at: t) : nil
        case 9:
            s.systemLevel = [nil, .ok, .warn].randomElement(using: &rng)!
            s.scanning.toggle()
            s.at = t
        default:
            guard let i = s.accounts.indices.randomElement(using: &rng) else { return }
            s.accounts[i].fiveHour.percent = Double(Int.random(in: 0...100, using: &rng))
            s.accounts[i].tokens5h += 1
        }
    }

    func testDiffIsFast() {
        let a = LiveFixture.snapshot()
        var b = a
        b.accounts[0].sessions[0].activity = .working
        b.accounts[3].sessions[1].tail.lastAt = LiveFixture.t0.addingTimeInterval(9)
        b.prompts = []
        let ea = LiveEntities(snapshot: a)
        let n = 40
        var count = 0
        var best = Double.infinity   // best of 5 rounds, so a busy machine doesn't fail it
        for _ in 0..<5 {
            let start = Date()
            for _ in 0..<n {
                let eb = LiveEntities(snapshot: b)        // the Mac converts each new snapshot…
                count = ea.diff(to: eb).count             // …and diffs it against what it sent last
            }
            best = min(best, Date().timeIntervalSince(start) / Double(n) * 1000)
        }
        let perDiff = best
        print("live diff, 30 chats / 9 accounts: \(String(format: "%.3f", perDiff)) ms per convert+diff (\(count) ops)")
        XCTAssertEqual(count, 4)
        XCTAssertLessThan(perDiff, 5, "convert + diff of a 30-chat snapshot stays under 5 ms (debug build)")
    }

    // MARK: Sizes

    func testTypicalDeltasAreSmall() throws {
        let a = LiveFixture.snapshot()
        let chat = a.accounts[0].sessions[0]
        func size(_ ops: [LiveOp], c: [String]? = nil) throws -> Int {
            try LiveCodec.data(.delta(LiveDelta(s: 48_216, ops: ops, c: c))).count
        }
        let activity = try size([.chatPatch(id: chat.id, ChatPatch(activity: .idle))])
        let chatSizes = try a.accounts.flatMap(\.sessions).map { try size([.chat($0)]) }.sorted()
        let typicalChat = chatSizes[chatSizes.count / 2], biggestChat = chatSizes.last!
        let promptAdd = try size([.prompt(a.prompts[0]), .chatPatch(id: chat.id, ChatPatch(activity: .waiting)),
                                  .meta({ var m = MetaPatch(); m.promptOrder = [a.prompts[0].id]; return m }())])
        let promptResolve = try size([.remove(.prompt, id: a.prompts[0].id, how: .answered, by: "01JEXK5Z8Q3N7T2V4W6Y8A0C2E"),
                                      .chatPatch(id: chat.id, ChatPatch(activity: .working)),
                                      .job(Job(id: "j-81", requestId: "01JEXK5Z8Q3N7T2V4W6Y8A0C2E", command: "prompt", target: chat.id, status: .done, at: LiveFixture.t0))],
                                     c: ["01JEXK5Z8Q3N7T2V4W6Y8A0C2E"])
        let reply = try size([.reply(QueuedReply(id: "r-9", chatId: chat.id, text: "yes, also run the relay tests", at: LiveFixture.t0)),
                              .meta({ var m = MetaPatch(); m.replyOrder = ["r-1", "r-9"]; return m }())])
        let acct = try size([.acct(LiveAccount(a.accounts[0]))])
        let ack = try LiveCodec.data(.ack(LiveAck(cid: "01JEXK5Z8Q3N7T2V4W6Y8A0C2E", job: "j-81", st: .running))).count
        let hello = try LiveCodec.data(.hello(LiveHello(epoch: "m4q7", seq: 48211, sub: "local_a2", hb: 25))).count
        // A real poll: a chat finishes its turn.
        var b = a
        XCTAssertEqual(a.accounts[0].sessions[1].activity, .working)
        b.accounts[0].sessions[1].activity = .idle
        b.accounts[0].sessions[1].tail.last = .assistantDone
        b.accounts[0].sessions[1].work = nil
        b.at += 2
        let finished = try assertRoundTrip(a, b)
        print("live sizes (B): activity \(activity), chat upsert median \(typicalChat) max \(biggestChat), prompt add \(promptAdd), prompt resolve \(promptResolve), reply \(reply), account \(acct), ack \(ack), hello \(hello), turn finished \(finished)")
        XCTAssertLessThan(activity, 150)
        XCTAssertLessThan(finished, 400)
        XCTAssertGreaterThan(finished, 60, "the turn-finished frame carries a patch")
        XCTAssertLessThan(biggestChat, 2048, "even the fixture's busiest chat (4 tasks, a tool and an agent running)")
        XCTAssertLessThan(promptResolve, 500)
        XCTAssertLessThan(ack, 120)
        XCTAssertLessThan(hello, 150)
        for (name, n) in [("chat upsert", typicalChat), ("prompt add", promptAdd), ("reply", reply), ("account", acct)] {
            XCTAssertLessThan(n, 1536, name)
        }
    }

    // MARK: Compression

    func testCompressionForBigFramesOnly() throws {
        let snap = LiveFrame.snap(LiveSnap(epoch: epoch, seq: 1, state: LiveEntities(snapshot: LiveFixture.snapshot())))
        let raw = try LiveCodec.data(snap).count
        let z = try LiveCodec.encode(snap, compress: true)
        guard case .binary(let bin) = z else { return XCTFail("a snapshot goes compressed") }
        XCTAssertEqual(bin.first, LiveCodec.deflateMarker)
        print("live snap: \(raw) B JSON → \(bin.count) B compressed")
        XCTAssertLessThan(bin.count, raw / 3)
        XCTAssertEqual(try LiveCodec.decode(z), snap)

        guard case .text = try LiveCodec.encode(snap, compress: false) else { return XCTFail("no \"z\": text") }
        let small = LiveFrame.hb(s: 9)
        XCTAssertEqual(try LiveCodec.encode(small, compress: true), .text(#"{"s":9,"t":"hb"}"#))
        // msgs pages ≥ 2 KB compress too.
        let msgs = LiveFrame.msgs(LiveMessages(chatId: "c", messages: (0..<40).map {
            ChatMessage(id: "m\($0)", kind: .assistant, at: LiveFixture.t0, text: "Running the relay tests now, step \($0) of 40.")
        }, reset: true))
        guard case .binary = try LiveCodec.encode(msgs, compress: true) else { return XCTFail() }
        XCTAssertEqual(try LiveCodec.decode(LiveCodec.encode(msgs, compress: true)), msgs)
    }

    func testBadBinaryFramesThrow() {
        XCTAssertThrowsError(try LiveCodec.decode(.binary(Data([0x02, 1, 2])))) {
            XCTAssertEqual($0 as? LiveCodecError, .unknownBinaryMarker(0x02))
        }
        XCTAssertThrowsError(try LiveCodec.decode(.binary(Data())))
        XCTAssertThrowsError(try LiveCodec.decode(.binary(Data([0x01, 0xFF, 0xFF, 0xFF, 0x00, 0x13])))) {
            XCTAssertEqual($0 as? LiveCodecError, .badCompressedBody)
        }
        // Truncated body.
        let z = LiveCompression.deflate(Data(String(repeating: "abcdefgh", count: 2000).utf8))!
        XCTAssertNil(LiveCompression.inflate(z.prefix(z.count / 2)))
        // Inflates past the limit.
        let bomb = LiveCompression.deflate(Data(count: 1 << 20))!
        XCTAssertNil(LiveCompression.inflate(bomb, maxBytes: 1 << 16))
        XCTAssertEqual(LiveCompression.inflate(bomb)?.count, 1 << 20)
    }

    // MARK: Commands, ids, versions

    func testCommandBodiesTravelAsJSON() throws {
        let cid = LiveID.make()
        let body = PromptAnswerBody(requestId: cid, promptId: "k-1", decision: .allowAlways, answers: ["Which?": "A, B"])
        let cmd = try LiveCommand(cid: cid, path: "/v1/chats/local_1/prompt", body: body)
        guard case .cmd(let back) = try wire(.cmd(cmd)) else { return XCTFail() }
        let b = try WireCoder.decoder.decode(PromptAnswerBody.self, from: back.bodyData())
        XCTAssertEqual(b.requestId, cid); XCTAssertEqual(b.decision, .allowAlways); XCTAssertEqual(b.answers, ["Which?": "A, B"])
        XCTAssertEqual(back.b?["requestId"]?.string, cid)
        // Bools, numbers, nulls and dates keep their types.
        let v = try WireCoder.decoder.decode(JSONValue.self, from: Data(#"{"a":1,"b":true,"c":null,"d":[0,false,"x"],"e":1.5}"#.utf8))
        XCTAssertEqual(v, .object(["a": .number(1), "b": .bool(true), "c": .null, "d": .array([.number(0), .bool(false), .string("x")]), "e": .number(1.5)]))
        let sched = try LiveCommand(cid: "x", path: "/p", body: ScheduleContinueBody(requestId: "x", at: LiveFixture.t0))
        XCTAssertEqual(try sched.b?.decode(ScheduleContinueBody.self).at, LiveFixture.t0)
        XCTAssertEqual(try LiveCommand(cid: "x", path: "/p").bodyData(), Data("{}".utf8))
    }

    func testLiveIDs() {
        let t = Date(timeIntervalSince1970: 1_796_000_000.123)
        let a = LiveID.make(at: t), b = LiveID.make(at: t.addingTimeInterval(0.002))
        XCTAssertEqual(a.count, 26)
        XCTAssertTrue(a.allSatisfy { "0123456789ABCDEFGHJKMNPQRSTVWXYZ".contains($0) })
        XCTAssertLessThan(a, b, "time-ordered")
        XCTAssertEqual(LiveID.date(of: a)!.timeIntervalSince1970, 1_796_000_000.123, accuracy: 0.001)
        XCTAssertNil(LiveID.date(of: "short"))
        XCTAssertEqual(Set((0..<1000).map { _ in LiveID.make(at: t) }).count, 1000)
    }

    func testProtocolFiveKeepsV4Decoding() throws {
        XCTAssertEqual(WireProtocol.current, 5)
        XCTAssertEqual(WireProtocol.live, 5)
        XCTAssertEqual(WireProtocol.hint(phone: 4, mac: 5), .updatePhone)
        // The legacy snapshot derived from live state still goes out and decodes as a v4 stream message.
        let st = loaded(LiveFixture.snapshot())
        let msg = try WireCoder.decoder.decode(WSServerMessage.self, from: json(WSServerMessage.snapshot(st.snapshot)))
        guard case .snapshot(let s) = msg else { return XCTFail() }
        XCTAssertEqual(json(s), json(LiveFixture.snapshot()))
        // A v4 snapshot without the newer fields still decodes and converts.
        let old = #"{"at":1796000000,"accounts":[],"queue":[],"engineOwner":true,"scanning":false}"#
        let s4 = try WireCoder.decoder.decode(Snapshot.self, from: Data(old.utf8))
        XCTAssertEqual(LiveEntities(snapshot: s4).snapshot.engineOwner, true)
    }
}

/// A deterministic generator for the fuzz test (SplitMix64).
struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

extension MetaPatch {
    static func decodeUnset(_ fields: [String]) -> MetaPatch { var p = MetaPatch(); p.unset = fields; return p }
}
