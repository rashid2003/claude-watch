import XCTest
@testable import WatchBridge
@testable import WatchProtocol

/// The Mac's delta stream (wire protocol 5) without sockets: what phones applying its frames end up with.
final class LiveHubTests: XCTestCase {
    var clock = LiveFixture.t0
    var frames: [LiveHub.Frame] = []
    var scheduled: [TimeInterval] = []

    func hub(timing: LiveHub.Timing = LiveHub.Timing(), limits: LiveHub.Limits = LiveHub.Limits()) -> LiveHub {
        let h = LiveHub(epoch: "test", limits: limits, timing: timing)
        h.now = { [unowned self] in clock }
        h.onFrame = { [unowned self] in frames.append($0) }
        h.schedule = { [unowned self] in scheduled.append($0) }
        h.active = true
        return h
    }

    /// A phone that starts from the hub's snap and applies every frame since.
    func phone(_ h: LiveHub) throws -> LiveState {
        var st = LiveState()
        _ = st.apply(try LiveCodec.decode(json: h.snapJSON()))
        return st
    }

    func apply(_ f: LiveHub.Frame, to st: inout LiveState, patch: Bool = true) throws -> LiveApplyResult {
        st.apply(try LiveCodec.decode(json: f.data(patch: patch)))
    }

    var noThrottle: LiveHub.Timing {
        var t = LiveHub.Timing()
        t.batch = 0; t.p1 = 0; t.p2 = 0
        return t
    }

    func testDeltasRebuildTheSourceSnapshot() throws {
        let h = hub(timing: noThrottle)
        var snap = LiveFixture.snapshot()
        h.update(snapshot: snap)
        XCTAssertEqual(frames.count, 1, "the first snapshot is one frame of upserts")
        var st = LiveState(), plain = LiveState()
        _ = st.apply(.snap(LiveSnap(epoch: "test", seq: 0, state: LiveEntities())))
        _ = plain.apply(.snap(LiveSnap(epoch: "test", seq: 0, state: LiveEntities())))
        _ = try apply(frames[0], to: &st)
        _ = try apply(frames[0], to: &plain, patch: false)

        // A turn ends, a prompt is answered, a chat goes away, a new one comes, usage moves, a draft changes.
        var changes: [(inout Snapshot) -> Void] = []
        changes.append { s in s.accounts[0].sessions[1].activity = .idle }
        changes.append { s in s.prompts = [] }
        changes.append { s in s.accounts[1].sessions.removeLast() }
        changes.append { s in
            var c = s.accounts[2].sessions[0]
            c.info.id = "local_new"; c.info.title = "Brand new chat"
            s.accounts[2].sessions.insert(c, at: 0)
        }
        changes.append { s in s.accounts[3].fiveHour.percent = 77 }
        changes.append { s in s.drafts = [:] }
        changes.append { s in s.accounts[0].sessions[1].tail.lastAt = LiveFixture.t0.addingTimeInterval(9) }
        for (i, change) in changes.enumerated() {
            clock = clock.addingTimeInterval(1)
            change(&snap)
            snap.at = clock
            h.update(snapshot: snap)
            XCTAssertEqual(frames.count, i + 2, "one frame per change")
            guard case .applied = try apply(frames.last!, to: &st), case .applied = try apply(frames.last!, to: &plain, patch: false) else {
                return XCTFail("frame \(i) didn't apply")
            }
        }
        XCTAssertEqual(st.seq, h.head)
        XCTAssertEqual(st.entities, h.published)
        XCTAssertEqual(LiveFixture.json(st.snapshot), LiveFixture.json(snap), "the phone's legacy snapshot equals the source")
        XCTAssertEqual(plain.entities, st.entities, "phones without \"patch\" get whole chats, same result")
    }

    func testOnlyAtMovingIsNoFrame() {
        let h = hub(timing: noThrottle)
        var snap = LiveFixture.snapshot()
        h.update(snapshot: snap)
        frames = []
        snap.at = snap.at.addingTimeInterval(15)
        h.update(snapshot: snap)
        XCTAssertTrue(frames.isEmpty)
    }

    func testFastFieldsAreThrottledAndRideAlongWithActivity() throws {
        let h = hub()
        var snap = LiveFixture.snapshot()
        h.update(snapshot: snap)
        var st = try phone(h)
        frames = []
        // Streaming: only the tail moves, three times within a second → held back, one flush scheduled.
        for i in 1...3 {
            clock = clock.addingTimeInterval(0.2)
            snap.accounts[0].sessions[1].tail.lastAt = LiveFixture.t0.addingTimeInterval(Double(i))
            h.update(snapshot: snap)
        }
        XCTAssertTrue(frames.isEmpty, "P1 fields wait for their 1 s")
        XCTAssertFalse(scheduled.isEmpty)
        // The turn ends: activity is P0 and carries the pending tail with it, in one frame.
        clock = clock.addingTimeInterval(0.1)
        snap.accounts[0].sessions[1].activity = .idle
        h.update(snapshot: snap)
        XCTAssertEqual(frames.count, 1)
        guard case .chatPatch(_, let p) = frames[0].delta.ops.first else { return XCTFail("a chat patch") }
        XCTAssertEqual(p.activity, .idle)
        XCTAssertEqual(p.tail?.lastAt, LiveFixture.t0.addingTimeInterval(3), "the newest tail, no half-old chat")
        _ = try apply(frames[0], to: &st)
        XCTAssertEqual(st.entities.chats[snap.accounts[0].sessions[1].id], snap.accounts[0].sessions[1])
        // A tail-only change a second later goes on the deferred flush.
        clock = clock.addingTimeInterval(0.2)
        snap.accounts[0].sessions[1].tail.lastAt = LiveFixture.t0.addingTimeInterval(4)
        h.update(snapshot: snap)
        XCTAssertEqual(frames.count, 1)
        clock = clock.addingTimeInterval(1)
        h.flush()
        XCTAssertEqual(frames.count, 2)
        XCTAssertLessThan(frames[1].byteCount, 400, "a tail patch is small")
    }

    func testCommandEffectsAreTaggedWithTheirCid() throws {
        let h = hub(timing: noThrottle)
        var snap = LiveFixture.snapshot()
        h.update(snapshot: snap)
        frames = []
        let pid = snap.prompts[0].id
        h.expect(cid: "01CID", LiveRef(.prompt, pid))
        h.update(job: Job(id: "job-1", requestId: "01CID", command: "prompt", target: pid, status: .accepted, at: clock))
        XCTAssertNil(frames.last?.delta.c, "an accepted job isn't the effect")
        snap.prompts = []
        snap.accounts[0].sessions[3].activity = .working
        h.update(snapshot: snap)
        let f = try XCTUnwrap(frames.last)
        XCTAssertEqual(f.delta.c, ["01CID"])
        XCTAssertTrue(f.delta.ops.contains(.remove(.prompt, id: pid, how: .answered, by: "01CID")))
        h.update(job: Job(id: "job-1", requestId: "01CID", command: "prompt", target: pid, status: .done, at: clock))
        XCTAssertEqual(frames.last?.delta.c, ["01CID"])
        h.update(job: Job(id: "job-2", requestId: "01BAD", command: "stop", target: nil, status: .failed, reason: "no", at: clock))
        XCTAssertNil(frames.last?.delta.c, "a failed job must not read as done")
    }

    func testJobsLeaveTheStateAfterTheirLife() {
        var t = noThrottle
        t.jobLife = 60
        let h = hub(timing: t)
        h.update(snapshot: LiveFixture.snapshot())
        h.update(job: Job(id: "job-1", requestId: "c", command: "stop", target: nil, status: .done, at: clock))
        XCTAssertNotNil(h.published.jobs["job-1"])
        clock = clock.addingTimeInterval(61)
        var s = LiveFixture.snapshot(); s.engineOwner = false
        h.update(snapshot: s)
        XCTAssertNil(h.published.jobs["job-1"])
        XCTAssertTrue(frames.last!.delta.ops.contains(.remove(.job, id: "job-1")))
    }

    func testResumeInsideAndOutsideTheRing() throws {
        var limits = LiveHub.Limits()
        limits.maxFrames = 3
        let h = hub(timing: noThrottle, limits: limits)
        var snap = LiveFixture.snapshot()
        h.update(snapshot: snap)                      // s1
        let st = try phone(h)
        for i in 0..<4 {                               // s2…s5
            snap.accounts[0].sessions[0].activity = i % 2 == 0 ? .working : .idle
            h.update(snapshot: snap)
        }
        XCTAssertEqual(h.head, 5)
        XCTAssertEqual(h.ringCount, 3)
        XCTAssertEqual(h.frames(after: 5, epoch: "test")?.count, 0, "up to date: nothing to send")
        XCTAssertEqual(h.frames(after: 2, epoch: "test")?.map(\.seq), [3, 4, 5], "inside the ring")
        XCTAssertNil(h.frames(after: 1, epoch: "test"), "older than the ring: snap")
        XCTAssertNil(h.frames(after: 4, epoch: "other"), "another epoch: snap")
        XCTAssertNil(h.frames(after: nil, epoch: "test"))
        XCTAssertNil(h.frames(after: 9, epoch: "test"), "ahead of the Mac: snap")
        XCTAssertEqual(st.seq, 1)
        // Age limit.
        clock = clock.addingTimeInterval(601)
        snap.accounts[0].sessions[0].activity = .waiting
        h.update(snapshot: snap)
        XCTAssertEqual(h.ringCount, 1, "frames older than 10 minutes are dropped")
    }

    func testInactiveHubMakesOneFrameOnFlush() throws {
        let h = hub(timing: noThrottle)
        h.active = false
        var snap = LiveFixture.snapshot()
        h.update(snapshot: snap)
        snap.accounts[0].sessions[0].activity = .working
        h.update(snapshot: snap)
        XCTAssertTrue(frames.isEmpty, "nobody listening: nothing encoded")
        h.flush()
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(h.head, 1)
    }

    func testFramesAreEncodedOncePerVariant() throws {
        let h = hub(timing: noThrottle)
        var snap = LiveFixture.snapshot()
        h.update(snapshot: snap)
        snap.accounts[0].sessions[0].activity = .working
        h.update(snapshot: snap)
        let f = try XCTUnwrap(frames.last)
        let a = f.message(patch: true, compress: true), b = f.message(patch: true, compress: true)
        XCTAssertEqual(a, b)
        XCTAssertNotEqual(f.data(patch: true), f.data(patch: false), "whole chat for phones without patch")
        XCTAssertEqual(h.snapMessage(compress: true), h.snapMessage(compress: true))
        let snapJSON = h.snapJSON().count, snapWire = h.snapMessage(compress: true).count
        print("LiveHub: snap \(snapJSON) B JSON → \(snapWire) B on the wire; activity patch \(f.byteCount) B")
        XCTAssertLessThan(snapWire, snapJSON / 3, "the snap goes compressed")
    }

    func testDiffSpeed() {
        // T7: converting a 30-chat snapshot and diffing it stays well under 5 ms (one poll's worth of work).
        let a = LiveFixture.snapshot()
        var b = a
        b.accounts[0].sessions[1].activity = .idle
        b.accounts[2].sessions[1].tail.lastAt = LiveFixture.t0.addingTimeInterval(5)
        let old = LiveEntities(snapshot: a)
        let n = 200
        let start = Date()
        var ops = 0
        for _ in 0..<n { ops += old.diff(to: LiveEntities(snapshot: b), patch: true).count }
        let per = Date().timeIntervalSince(start) / Double(n)
        print("LiveHub: convert + diff of a 30-chat snapshot: \(String(format: "%.3f", per * 1000)) ms")
        XCTAssertEqual(ops, 2 * n)
        XCTAssertLessThan(per, 0.005)
    }
}
