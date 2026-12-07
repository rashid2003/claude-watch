import XCTest
@testable import WatchBridge
@testable import WatchProtocol

/// A phone on `/v1/live` (URLSession's WebSocket, as the iOS app uses).
final class LiveTestClient: @unchecked Sendable {
    let task: URLSessionWebSocketTask
    private(set) var received = 0

    init(port: UInt16, token: String) {
        var r = URLRequest(url: URL(string: "ws://127.0.0.1:\(port)/v1/live")!)
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        task = URLSession.shared.webSocketTask(with: r)
        task.maximumMessageSize = 4 << 20
        task.resume()
    }

    func send(_ f: LiveFrame) async throws {
        try await task.send(.string(String(decoding: try LiveCodec.data(f), as: UTF8.self)))
    }

    /// The next frame and its size on the wire.
    func next(timeout: TimeInterval = 3) async throws -> (LiveFrame, Int) {
        let task = self.task
        // URLSession's receive ignores task cancellation: on timeout the socket is cancelled, which ends it.
        let timer = DispatchWorkItem { task.cancel(with: .goingAway, reason: nil) }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        defer { timer.cancel() }
        let m: URLSessionWebSocketTask.Message
        do { m = try await task.receive() } catch {
            if timer.isCancelled == false, task.state != .running { throw URLError(.timedOut) }
            throw error
        }
        switch m {
        case .string(let s): return (try LiveCodec.decode(.text(s)), s.utf8.count)
        case .data(let d): return (try LiveCodec.decode(.binary(d)), d.count)
        @unknown default: throw URLError(.cannotDecodeContentData)
        }
    }

    /// Frames until one matches (others are dropped).
    func next(where match: (LiveFrame) -> Bool, timeout: TimeInterval = 3) async throws -> LiveFrame {
        let end = Date().addingTimeInterval(timeout)
        while true {
            let left = end.timeIntervalSinceNow
            guard left > 0 else { throw URLError(.timedOut) }
            let (f, _) = try await next(timeout: left)
            if match(f) { return f }
        }
    }

    func close() { task.cancel(with: .normalClosure, reason: nil) }
}

extension LiveFrame {
    var delta: LiveDelta? { if case .delta(let d) = self { d } else { nil } }
    var ack: LiveAck? { if case .ack(let a) = self { a } else { nil } }
}

/// `/v1/live` end to end against the real server (wire protocol 5).
extension ServerTests {
    func testLiveHelloSnapThenDeltas() async throws {
        let token = try await pair()
        handler.snap = LiveFixture.snapshot()
        server.publish(snapshot: handler.snap)
        let phone = LiveTestClient(port: port, token: token)
        defer { phone.close() }
        try await phone.send(.hello(LiveHello(caps: LiveCaps.all, hb: 10)))
        let (first, bytes) = try await phone.next()
        guard case .snap(let snap) = first else { return XCTFail("a snap first, got \(first)") }
        XCTAssertEqual(snap.epoch, server.hub.epoch)
        XCTAssertLessThan(bytes, 10_000, "compressed")
        var st = LiveState()
        _ = st.apply(first)
        XCTAssertEqual(LiveFixture.json(st.snapshot), LiveFixture.json(handler.snap))

        // A turn ends on the Mac: one small d frame.
        var s = handler.snap
        s.accounts[0].sessions[1].activity = .idle
        s.at = s.at.addingTimeInterval(1)
        server.publish(snapshot: s)
        let (d, dBytes) = try await phone.next()
        guard case .applied = st.apply(d) else { return XCTFail("applies: \(d)") }
        XCTAssertLessThan(dBytes, 300)
        XCTAssertEqual(st.entities.chats[s.accounts[0].sessions[1].id]?.activity, .idle)

        // Heartbeat: the Mac answers with its head.
        try await phone.send(.hb(s: st.seq))
        let hb = try await phone.next(where: { if case .hb = $0 { true } else { false } })
        XCTAssertEqual(hb, .hb(s: st.seq))

        // The old stream still gets whole snapshots.
        XCTAssertNotNil(server.hub.ringTail)
    }

    func testLiveResumeAfterReconnect() async throws {
        let token = try await pair()
        handler.snap = LiveFixture.snapshot()
        server.publish(snapshot: handler.snap)
        var st = LiveState()
        do {
            let phone = LiveTestClient(port: port, token: token)
            try await phone.send(.hello(LiveHello()))
            _ = st.apply(try await phone.next().0)
            phone.close()
        }
        // Changes while the phone is away.
        var s = handler.snap
        for a in [SessionStatus.Activity.idle, .waiting, .working] {
            s.accounts[0].sessions[1].activity = a
            server.publish(snapshot: s)
        }
        try await Task.sleep(for: .milliseconds(100))
        let phone = LiveTestClient(port: port, token: token)
        defer { phone.close() }
        try await phone.send(.hello(st.hello()))
        let (r, rBytes) = try await phone.next()
        guard case .resume(let res) = r else { return XCTFail("resume, got \(r)") }
        XCTAssertEqual(res.from, st.seq + 1)
        XCTAssertLessThan(rBytes, 100)
        _ = st.apply(r)
        while st.seq < res.to {
            guard case .applied = st.apply(try await phone.next().0) else { return XCTFail("missing frames apply") }
        }
        XCTAssertEqual(st.entities, server.hub.published)
        // Another epoch (the Mac restarted): a snap.
        try await phone.send(.resync(LiveResync(from: st.seq, epoch: "old-epoch")))
        guard case .snap = try await phone.next().0 else { return XCTFail("snap for another epoch") }
    }

    func testLiveCommandsAckBeforeRunningAndAreIdempotent() async throws {
        let token = try await pair()
        handler.snap = LiveFixture.snapshot()
        server.publish(snapshot: handler.snap)
        let phone = LiveTestClient(port: port, token: token)
        defer { phone.close() }
        try await phone.send(.hello(LiveHello()))
        var st = LiveState()
        _ = st.apply(try await phone.next().0)

        let cid = LiveID.make()
        // `p` is percent-encoded as REST paths are (the phone builds both the same way).
        let cmd = try LiveCommand(cid: cid, path: "/v1/chats/local%5F1/stop", body: PlainCommand(requestId: cid))
        try await phone.send(.cmd(cmd))
        let f1 = try await phone.next(where: { $0.ack != nil })
        let ack = try XCTUnwrap(f1.ack)
        XCTAssertEqual(ack.cid, cid)
        XCTAssertEqual(ack.st, .accepted)
        let jobId = try XCTUnwrap(ack.job)
        XCTAssertEqual(handler.performed, ["stop"])
        XCTAssertNotNil(server.jobs.job(jobId))

        // Resent (socket hiccup): same job, not run again.
        try await phone.send(.cmd(cmd))
        let f2 = try await phone.next(where: { $0.ack != nil })
        let again = try XCTUnwrap(f2.ack)
        XCTAssertEqual(again.job, jobId)
        XCTAssertEqual(handler.performed, ["stop"], "ran once")

        // Done: the job's frame names the command.
        handler.finish?(.done, nil)
        let f3 = try await phone.next(where: { $0.delta?.c?.contains(cid) == true })
        let d = try XCTUnwrap(f3.delta)
        XCTAssertTrue(d.ops.contains { if case .job(let j) = $0 { j.id == jobId && j.status == .done } else { false } })

        // Refused: acked as failed with the reason, nothing run.
        handler.busy = ["local_1"]
        let refused = LiveID.make()
        try await phone.send(.cmd(try LiveCommand(cid: refused, path: "/v1/chats/local_1/reply",
                                                  body: ReplyBody(requestId: refused, text: "go on"))))
        let f4 = try await phone.next(where: { $0.ack?.cid == refused })
        let no = try XCTUnwrap(f4.ack)
        XCTAssertEqual(no.st, .failed)
        XCTAssertEqual(no.reason, "Claude is still working")
        XCTAssertEqual(handler.performed, ["stop"])

        // Not a job (a draft): acked done. Unknown path: failed.
        let draft = LiveID.make()
        try await phone.send(.cmd(try LiveCommand(cid: draft, path: "/v1/chats/local_1/draft", body: DraftBody(text: "hm"))))
        let f5 = try await phone.next(where: { $0.ack?.cid == draft })
        XCTAssertEqual(f5.ack?.st, .done)
        XCTAssertEqual(handler.drafts["local_1"], "hm")
        let bad = LiveID.make()
        try await phone.send(.cmd(LiveCommand(cid: bad, path: "/v1/nowhere")))
        let f6 = try await phone.next(where: { $0.ack?.cid == bad })
        XCTAssertEqual(f6.ack?.st, .failed)
    }

    func testLiveSubscriptionAndOldStreamSideBySide() async throws {
        let token = try await pair()
        server.publish(snapshot: handler.snap)
        let phone = LiveTestClient(port: port, token: token)
        defer { phone.close() }
        try await phone.send(.hello(LiveHello(sub: "local_1")))
        guard case .snap = try await phone.next().0 else { return XCTFail("snap") }
        guard case .msgs(let first) = try await phone.next().0 else { return XCTFail("msgs") }
        XCTAssertEqual(first.chatId, "local_1")
        XCTAssertTrue(first.reset)
        XCTAssertEqual(first.messages.count, BridgeServer.initialBatch)
        handler.source.queued = [ChatMessage(id: "new", kind: .assistant, at: Date(), text: "fresh")]
        server.pokeFeeds()
        guard case .msgs(let more) = try await phone.next().0 else { return XCTFail("new messages") }
        XCTAssertEqual(more.messages.map(\.id), ["new"])
        XCTAssertFalse(more.reset)
        try await phone.send(.unsub(chat: "local_1"))

        // An old phone on /v1/stream at the same time still gets whole snapshots.
        var r = URLRequest(url: URL(string: "ws://127.0.0.1:\(port)/v1/stream")!)
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let old = URLSession.shared.webSocketTask(with: r)
        old.resume()
        defer { old.cancel(with: .normalClosure, reason: nil) }
        guard case .string(let first4) = try await old.receive(),
              case .snapshot = try WireCoder.decoder.decode(WSServerMessage.self, from: Data(first4.utf8)) else { return XCTFail("v4 snapshot") }
        var s = handler.snap
        s.engineOwner = false
        server.publish(snapshot: s)
        guard case .string(let next4) = try await old.receive(),
              case .snapshot(let got) = try WireCoder.decoder.decode(WSServerMessage.self, from: Data(next4.utf8)) else { return XCTFail("v4 update") }
        XCTAssertFalse(got.engineOwner)
        let f7 = try await phone.next(where: { $0.delta != nil })
        let d = try XCTUnwrap(f7.delta)
        XCTAssertTrue(d.ops.contains { if case .meta(let m) = $0 { m.engineOwner == false } else { false } })
    }

    func testLiveNeedsPairing() async throws {
        let phone = LiveTestClient(port: port, token: "nope")
        defer { phone.close() }
        do { _ = try await phone.next(timeout: 2); XCTFail("refused") } catch {}
    }
}
