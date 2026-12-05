import Foundation

// Tests for the phone's live-sync logic that doesn't need UIKit (iOS/Shared/LiveCore.swift, iOS/ClaudeRemote/Live/*): run on macOS by
// iOS/Tests/run-live-tests.sh, compiled in one module with Sources/WatchProtocol (the Xcode project has no test
// target). A tiny harness instead of XCTest so plain `swiftc` builds it.

nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var checks = 0
nonisolated(unsafe) var current = ""

func check(_ ok: Bool, _ what: @autoclosure () -> String, line: Int = #line) {
    checks += 1
    if !ok { failures += 1; print("  ✗ \(current): \(what()) (line \(line))") }
}

func equal<T: Equatable>(_ a: T, _ b: T, _ what: String = "", line: Int = #line) {
    check(a == b, "\(what) expected \(b), got \(a)", line: line)
}

// MARK: - Fake socket

final class FakeTransport: LiveTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [Result<LiveFrame, Error>] = []
    private var waiter: CheckedContinuation<LiveFrame, Error>?
    private var _sent: [LiveFrame] = []
    private var _closed = false
    /// Answers `hello` with these frames.
    var onHello: ((LiveHello) -> [LiveFrame])?
    /// Fails `receive` with this (e.g. a 404) instead of answering.
    var failWith: Error?
    var delay: Duration = .zero

    var sent: [LiveFrame] { lock.withLock { _sent } }
    var closed: Bool { lock.withLock { _closed } }
    var closeInfo: String? { closed ? "closed" : nil }
    var lastBytes: Int { 0 }

    func push(_ f: LiveFrame) { deliver(.success(f)) }
    func fail(_ e: Error) { deliver(.failure(e)) }

    private func deliver(_ r: Result<LiveFrame, Error>) {
        let w: CheckedContinuation<LiveFrame, Error>? = lock.withLock {
            if let w = waiter { waiter = nil; return w }
            queue.append(r)
            return nil
        }
        w?.resume(with: r)
    }

    func send(_ frame: LiveFrame) async throws {
        lock.withLock { _sent.append(frame) }
        if case .hello(let h) = frame {
            if delay != .zero { try await Task.sleep(for: delay) }
            if let failWith { fail(failWith); return }
            for f in onHello?(h) ?? [] { push(f) }
        }
    }

    func receive() async throws -> LiveFrame {
        try await withCheckedThrowingContinuation { c in
            let r: Result<LiveFrame, Error>? = lock.withLock {
                if !queue.isEmpty { return queue.removeFirst() }
                waiter = c
                return nil
            }
            if let r { c.resume(with: r) }
        }
    }

    func close() {
        let w: CheckedContinuation<LiveFrame, Error>? = lock.withLock {
            _closed = true
            let w = waiter
            waiter = nil
            return w
        }
        w?.resume(throwing: LiveError.closed("closed"))
    }
}

// MARK: - Fixtures

let t0 = LiveFixture.t0

func prompt(_ id: String, chat: String, kind: PendingPrompt.Kind = .permission, tool: String = "Bash",
            summary: String = "swift test", at: Date = t0) -> PendingPrompt {
    PendingPrompt(id: id, chatId: chat, profileId: "default", chatTitle: "t", toolName: tool, summary: summary,
                  source: .headless, kind: kind, at: at, viewOnly: kind == .question ? false : nil)
}

func answerCommand(chat: String, prompt: String, decision: PromptDecision = .allow, answers: [String: String]? = nil,
                   cid: String = LiveID.make()) -> LiveCommand {
    try! LiveCommand(cid: cid, path: "/v1/chats/\(chat)/prompt",
                     body: PromptAnswerBody(requestId: cid, promptId: prompt, decision: decision, answers: answers))
}

func replyCommand(chat: String, text: String, cid: String = LiveID.make()) -> LiveCommand {
    try! LiveCommand(cid: cid, path: "/v1/chats/\(chat)/reply", body: ReplyBody(requestId: cid, text: text))
}

func loadedState() -> LiveState {
    var s = LiveState()
    _ = s.apply(.snap(LiveSnap(epoch: "e1", seq: 10, state: LiveEntities(snapshot: LiveFixture.snapshot(accounts: 2, chats: 4)))))
    return s
}

// MARK: - Tests

@MainActor
func testHandshake() async {
    current = "handshake"
    let t = FakeTransport()
    var state = loadedState()
    t.onHello = { h in
        equal(h.epoch, "e1", "hello epoch")
        equal(h.seq, 10, "hello seq")
        equal(h.hb, 25, "hello hb")
        return [.resume(LiveResume(epoch: "e1", from: 11, to: 12))]
    }
    let first = try? await LiveHandshake.run(t, hello: state.hello(sub: "c1", hb: 25), timeout: .seconds(2))
    equal(first, .resume(LiveResume(epoch: "e1", from: 11, to: 12)), "first frame")
    if let first { equal(state.apply(first), .applied(.none), "resume accepted") }
    if case .hello(let h)? = t.sent.first { equal(h.sub, "c1", "sub") } else { check(false, "hello sent first") }

    // Nothing comes back: timeout, socket closed.
    let silent = FakeTransport()
    do {
        _ = try await LiveHandshake.run(silent, hello: LiveHello(), timeout: .milliseconds(50))
        check(false, "should time out")
    } catch { equal(error as? LiveError, .timeout, "timeout error") }
    check(silent.closed, "closed after timeout")

    // A 404 on the upgrade: notSupported comes through.
    let old = FakeTransport()
    old.failWith = LiveError.notSupported
    do {
        _ = try await LiveHandshake.run(old, hello: LiveHello(), timeout: .seconds(1))
        check(false, "should fail")
    } catch { equal(error as? LiveError, .notSupported, "404") }
}

func testRace() async {
    current = "race"
    // The fastest route wins even when it started later; the slow one is cancelled.
    let start = Date()
    let r = try? await Race.first(["slow", "fast"], stagger: .milliseconds(20)) { name -> String in
        try await Task.sleep(for: name == "slow" ? .seconds(2) : .milliseconds(10))
        return name
    }
    equal(r?.0, "fast", "winner")
    check(Date().timeIntervalSince(start) < 1, "slow one didn't hold the race")

    // A failing first route doesn't stop the next.
    let r2 = try? await Race.first(["a", "b"], stagger: .milliseconds(5)) { name -> String in
        if name == "a" { throw LiveError.timeout }
        return name
    }
    equal(r2?.0, "b", "second route after the first failed")

    // A fatal error ends it at once.
    do {
        _ = try await Race.first(["a", "b"], stagger: .milliseconds(200), fatal: { ($0 as? LiveError) == .notSupported }) { name -> String in
            if name == "a" { throw LiveError.notSupported }
            try await Task.sleep(for: .seconds(5))
            return name
        }
        check(false, "fatal should throw")
    } catch { equal(error as? LiveError, .notSupported, "fatal error") }

    // All fail: the last real error.
    do {
        _ = try await Race.first(["a", "b"], stagger: .milliseconds(1)) { _ -> String in throw LiveError.timeout }
        check(false, "all failed should throw")
    } catch { equal(error as? LiveError, .timeout, "all failed") }

    // Stagger: the second starts only after the gap, so a quick first route wins without starting it.
    let started = Counter()
    _ = try? await Race.first(["a", "b"], stagger: .milliseconds(300)) { name -> String in
        started.add(name)
        return name
    }
    equal(started.names, ["a"], "second route never started")
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var _names: [String] = []
    func add(_ n: String) { lock.withLock { _names.append(n) } }
    var names: [String] { lock.withLock { _names } }
}

func testRoutes() {
    current = "routes"
    let d = ["lan", "ts"]
    equal(LiveRoutes.order(direct: d, relay: "relay", mode: .auto, network: .wifi), ["lan", "ts", "relay"], "wifi")
    equal(LiveRoutes.order(direct: d, relay: "relay", mode: .auto, network: .cellular), ["relay", "lan", "ts"], "cellular")
    equal(LiveRoutes.order(direct: d, relay: "relay", mode: .relayOnly, network: .wifi), ["relay"], "relay only")
    equal(LiveRoutes.order(direct: d, relay: "relay", mode: .directOnly, network: .cellular), d, "direct only")
    equal(LiveRoutes.order(direct: d, relay: nil, mode: .relayOnly, network: .cellular), d, "no relay paired")
}

func testHeartbeat() {
    current = "heartbeat"
    let hb = LiveHeartbeat.direct
    equal(hb.action(now: t0.addingTimeInterval(10), lastHeard: t0), .send, "fresh")
    equal(hb.action(now: t0.addingTimeInterval(20), lastHeard: t0), .send, "one missed")
    equal(hb.action(now: t0.addingTimeInterval(22), lastHeard: t0), .dead, "two missed")
    equal(LiveHeartbeat.relay.action(now: t0.addingTimeInterval(50), lastHeard: t0), .send, "relay one missed")
    equal(LiveHeartbeat.relay.action(now: t0.addingTimeInterval(52), lastHeard: t0), .dead, "relay two missed")
}

func testPersistedResume() {
    current = "persisted resume"
    var s = loadedState()
    let chatId = s.entities.chats.keys.sorted()[0]
    _ = s.apply(.delta(LiveDelta(s: 11, ops: [.chatPatch(id: chatId, ChatPatch(activity: .working))])))
    // Saved with the snapshot cache, loaded at the next launch.
    let data = try! WireCoder.encoder.encode(s)
    var back = try! WireCoder.decoder.decode(LiveState.self, from: data)
    equal(back, s, "round trip")
    let h = back.hello(hb: 10)
    equal(h.epoch, "e1"); equal(h.seq, 11)
    equal(back.apply(.resume(LiveResume(epoch: "e1", from: 12, to: 13))), .applied(.none), "resume")
    if case .applied(let c) = back.apply(.delta(LiveDelta(s: 12, ops: [.chatPatch(id: chatId, ChatPatch(activity: .idle))]))) {
        check(c.refs.contains(LiveRef(.chat, chatId)), "change names the chat")
    } else { check(false, "delta applies") }
    equal(back.snapshot.sessions.first { $0.id == chatId }?.activity, .idle, "derived snapshot follows")
    // A gap asks once, then waits.
    equal(back.apply(.delta(LiveDelta(s: 15, ops: []))), .needsResync(LiveResync(from: 12, epoch: "e1")), "gap")
    equal(back.apply(.delta(LiveDelta(s: 16, ops: []))), .awaitingResync, "asks once")
    // Another epoch (the Mac restarted): a snap replaces everything.
    if case .reset = back.apply(.snap(LiveSnap(epoch: "e2", seq: 3, state: LiveEntities()))) {} else { check(false, "snap resets") }
    equal(back.seq, 3); equal(back.epoch, "e2")
}

func testCards() {
    current = "prompt cards"
    let p = prompt("c1:toolu_1", chat: "c1")
    var box = Outbox()
    equal(Overlay.card(for: p, in: box.entries), .normal, "no answer yet")
    let cmd = answerCommand(chat: "c1", prompt: p.id)
    box.add(cmd, effect: .answer(chatId: "c1", promptId: p.id, toolUseId: "toolu_1"), mac: "m", online: true, now: t0)
    equal(Overlay.card(for: p, in: box.entries), .sent(label: "allowed", denied: false, state: .local), "collapses at the tap")
    box.markSent(cmd.cid, now: t0)
    box.apply(ack: LiveAck(cid: cmd.cid, job: "j1", st: .running), now: t0)
    equal(Overlay.card(for: p, in: box.entries), .sent(label: "allowed", denied: false, state: .accepted), "acked")
    // Labels.
    equal(Overlay.answerLabel(answerCommand(chat: "c", prompt: "p", decision: .deny), prompt: p).text, "denied")
    let q = prompt("q", chat: "c1", kind: .question, tool: "AskUserQuestion", summary: "Which db?")
    equal(Overlay.answerLabel(answerCommand(chat: "c", prompt: "q", answers: ["Which db?": "Postgres"]), prompt: q).text, "answered")
    equal(Overlay.answerLabel(answerCommand(chat: "c", prompt: "q", decision: .deny), prompt: q).text, "skipped")
    let plan = prompt("pl", chat: "c1", kind: .question, tool: "ExitPlanMode", summary: "plan")
    equal(Overlay.answerLabel(answerCommand(chat: "c", prompt: "pl"), prompt: plan).text, "plan approved")
    equal(Overlay.answerLabel(answerCommand(chat: "c", prompt: "p", decision: .allowAlways), prompt: p).text, "always allowed")
    // Refused: the full card again, with the reason.
    box.apply(job: Job(id: "j1", requestId: cmd.cid, command: "prompt", target: "c1", status: .failed, reason: "gone", at: t0), now: t0)
    equal(Overlay.card(for: p, in: box.entries), .failed(reason: "gone", cid: cmd.cid), "failed")
    equal(Overlay.visible([p], entries: box.entries, tombstones: [], now: t0).map(\.id), [p.id], "failed stays visible")
}

/// The whole point: the card collapses at the tap, goes away in the same frame that carries the cid, and never comes
/// back — not under its id, not as a detector copy with the same tool use id, not as an older Mac's look-alike copy.
func testAnswerFlowNeverReappears() {
    current = "answer flow"
    var state = loadedState()
    let chat = state.entities.chats.keys.sorted()[0]
    let q = prompt(chat + ":toolu_9", chat: chat, kind: .question, tool: "AskUserQuestion", summary: "Which db?", at: t0)
    _ = state.apply(.delta(LiveDelta(s: 11, ops: [.prompt(q), .chatPatch(id: chat, ChatPatch(activity: .waiting))])))
    var box = Outbox()
    func shown(_ now: Date = t0, _ tombs: [PromptTombstone] = []) -> [String] {
        Overlay.visible(state.snapshot.prompts.filter { $0.chatId == chat }, entries: box.entries, tombstones: tombs,
                        prompt: { $0 == cmd.cid ? q : nil }, now: now).map(\.id)
    }
    let cmd = answerCommand(chat: chat, prompt: q.id, answers: ["Which db?": "Postgres"])
    equal(shown(), [q.id], "asked")
    box.add(cmd, effect: .answer(chatId: chat, promptId: q.id, toolUseId: "toolu_9"), mac: "m", online: true, now: t0)
    equal(shown(), [q.id], "still listed, drawn collapsed")
    equal(Overlay.shown(chat: chat, working: false, entries: box.entries), .working, "chat shows working")
    box.markSent(cmd.cid, now: t0)
    // An older Mac's copy of the same question under another id arrives before the answer lands: hidden.
    let copy = prompt("broker-77", chat: chat, kind: .question, tool: "AskUserQuestion", summary: "Which db?", at: t0)
    _ = state.apply(.delta(LiveDelta(s: 12, ops: [.prompt(copy)])))
    equal(shown(), [q.id], "copy hidden while the answer travels")
    box.apply(ack: LiveAck(cid: cmd.cid, job: "j9", st: .running), now: t0)
    // The frame with the cid: prompt removed, chat working, job done — in one apply.
    let r = state.apply(.delta(LiveDelta(s: 13, ops: [.remove(.prompt, id: q.id, how: .answered, by: cmd.cid),
                                                     .remove(.prompt, id: copy.id),
                                                     .chatPatch(id: chat, ChatPatch(activity: .working)),
                                                     .job(Job(id: "j9", requestId: cmd.cid, command: "prompt", target: chat, status: .done, at: t0))],
                                         c: [cmd.cid])))
    box.apply(r, now: t0)
    equal(box[cmd.cid]?.state, .done, "done in the same frame")
    check(!shown().contains(q.id), "gone in the same frame")
    // Housekeeping turns it into a tombstone.
    let sweep = Overlay.sweep(box.entries, openChat: chat, messages: [], queued: [], prompt: { _ in q }, now: t0)
    equal(sweep.dismiss, [cmd.cid], "dismissed")
    equal(sweep.tombstones.count, 1, "tombstone")
    for cid in sweep.dismiss { box.dismiss(cid) }
    // An older Mac re-adds the question: same id, or a look-alike copy under a new id with the old `at`.
    _ = state.apply(.delta(LiveDelta(s: 14, ops: [.prompt(q)])))
    check(!shown(t0.addingTimeInterval(1), sweep.tombstones).contains(q.id), "same id hidden")
    let lookalike = prompt("k-new", chat: chat, kind: .question, tool: "AskUserQuestion", summary: "Which db?", at: t0)
    _ = state.apply(.delta(LiveDelta(s: 15, ops: [.remove(.prompt, id: q.id), .prompt(lookalike)])))
    check(!shown(t0.addingTimeInterval(5), sweep.tombstones).contains("k-new"), "look-alike hidden")
    // A new question asked after the answer shows.
    let fresh = prompt("k-2", chat: chat, kind: .question, tool: "AskUserQuestion", summary: "Which db?", at: t0.addingTimeInterval(30))
    _ = state.apply(.delta(LiveDelta(s: 16, ops: [.prompt(fresh)])))
    check(shown(t0.addingTimeInterval(31), sweep.tombstones).contains("k-2"), "a later question shows")
}

func testReplies() {
    current = "replies"
    var box = Outbox()
    let cmd = replyCommand(chat: "c1", text: "yes, also run  the tests")
    box.add(cmd, effect: .reply(chatId: "c1", text: "yes, also run  the tests"), mac: "m", online: true, now: t0)
    equal(Overlay.bubbles(chat: "c1", entries: box.entries, messages: [], queued: []).map(\.cid), [cmd.cid], "bubble at once")
    equal(Overlay.bubbles(chat: "c2", entries: box.entries, messages: [], queued: []).count, 0, "only its chat")
    box.markSent(cmd.cid, now: t0)
    box.apply(ack: LiveAck(cid: cmd.cid, st: .accepted), now: t0)
    box.apply(LiveChange(causes: [cmd.cid]), now: t0)
    equal(box[cmd.cid]?.state, .done)
    // Delivered but the transcript line hasn't come: the bubble stays.
    equal(Overlay.bubbles(chat: "c1", entries: box.entries, messages: [], queued: []).count, 1, "waits for its line")
    equal(Overlay.sweep(box.entries, openChat: "c1", messages: [], queued: [], prompt: { _ in nil }, now: t0).dismiss, [], "kept")
    // The line arrives (whitespace differs, Mac clock a bit behind): replaced in place.
    let line = ChatMessage(id: "u1", kind: .user, at: t0.addingTimeInterval(-3), text: "yes, also run the tests")
    equal(Overlay.bubbles(chat: "c1", entries: box.entries, messages: [line], queued: []).count, 0, "replaced by the line")
    equal(Overlay.sweep(box.entries, openChat: "c1", messages: [line], queued: [], prompt: { _ in nil }, now: t0).dismiss, [cmd.cid])
    // An old identical line from long before doesn't count.
    let old = ChatMessage(id: "u0", kind: .user, at: t0.addingTimeInterval(-3600), text: "yes, also run the tests")
    equal(Overlay.bubbles(chat: "c1", entries: box.entries, messages: [old], queued: []).count, 1, "old line ignored")
    // Queued on the Mac (busy chat): the queued row takes over.
    let qr = QueuedReply(id: "r1", chatId: "c1", text: "yes, also run the tests", at: t0)
    equal(Overlay.bubbles(chat: "c1", entries: box.entries, messages: [], queued: [qr]).count, 0, "queued row instead")
    // Gives up waiting after a while.
    equal(Overlay.sweep(box.entries, openChat: "c1", messages: [], queued: [], prompt: { _ in nil },
                        now: t0.addingTimeInterval(31)).dismiss, [cmd.cid], "linger ends")
    // Chat not open: nothing to draw.
    equal(Overlay.sweep(box.entries, openChat: nil, messages: [], queued: [], prompt: { _ in nil }, now: t0).dismiss, [cmd.cid])

    // Offline: queued, not "working"; sent on reconnect in order.
    var off = Outbox()
    let a = replyCommand(chat: "c1", text: "one"), b = replyCommand(chat: "c1", text: "two")
    off.add(a, effect: .reply(chatId: "c1", text: "one"), mac: "m", online: false, now: t0)
    off.add(b, effect: .reply(chatId: "c1", text: "two"), mac: "m", online: false, now: t0)
    equal(off[a.cid]?.state, .queuedOffline)
    equal(Overlay.shown(chat: "c1", working: false, entries: off.entries), .mac, "offline reply isn't working")
    equal(off.toSend(mac: "m").map(\.cid), [a.cid, b.cid], "in order")
    // Failed: drawn red, retried with the same cid.
    off.markSent(a.cid, now: t0)
    off.tick(now: t0.addingTimeInterval(31))
    equal(off[a.cid]?.state, .failed)
    equal(Overlay.bubbles(chat: "c1", entries: off.entries, messages: [], queued: []).first?.cid, a.cid, "failed bubble")
    off.retry(a.cid, online: true, now: t0.addingTimeInterval(32))
    equal(off[a.cid]?.state, .local, "retry same cid")
}

func testSettled() {
    current = "settled"
    var box = Outbox()
    let p = prompt("c1:toolu_1", chat: "c1")
    let a = answerCommand(chat: "c1", prompt: p.id), st = try! LiveCommand(cid: LiveID.make(), path: "/v1/chats/c2/stop", body: PlainCommand())
    let r = replyCommand(chat: "c3", text: "hi")
    box.add(a, effect: .answer(chatId: "c1", promptId: p.id, toolUseId: "toolu_1"), mac: "m", online: true, now: t0)
    box.add(st, effect: .stop(chatId: "c2"), mac: "m", online: true, now: t0)
    box.add(r, effect: .reply(chatId: "c3", text: "hi"), mac: "m", online: true, now: t0)
    // Not accepted yet: nothing settles, even if the state looks done.
    equal(Overlay.settled(box.entries, prompts: [], working: [], messages: [], queued: []), [], "only accepted ones")
    for c in [a.cid, st.cid, r.cid] { box.markSent(c, now: t0); box.apply(ack: LiveAck(cid: c, st: .accepted), now: t0) }
    equal(Overlay.settled(box.entries, prompts: [p], working: ["c2"], messages: [], queued: []), [], "still open, still working")
    let line = ChatMessage(id: "u", kind: .user, at: t0, text: "hi")
    equal(Overlay.settled(box.entries, prompts: [], working: [], messages: [line], queued: []), [a.cid, st.cid, r.cid], "all shown")
}

func testStop() {
    current = "stop"
    var box = Outbox()
    let cmd = try! LiveCommand(cid: LiveID.make(), path: "/v1/chats/c1/stop", body: PlainCommand())
    box.add(cmd, effect: .stop(chatId: "c1"), mac: "m", online: true, now: t0)
    equal(Overlay.shown(chat: "c1", working: true, entries: box.entries), .stopping, "stopping while it works")
    equal(Overlay.shown(chat: "c1", working: false, entries: box.entries), .mac, "stopped: the Mac's word")
}

@MainActor
func testCoalescer() async {
    current = "coalescer"
    var got: [Int] = []
    let c = TrailingCoalescer<Int>(interval: 0.15) { got.append($0) }
    c.submit(1)
    equal(got, [1], "leading edge")
    c.submit(2); c.submit(3)
    equal(got, [1], "merged")
    check(c.isPending, "pending")
    try? await Task.sleep(for: .milliseconds(300))
    equal(got, [1, 3], "trailing call with the latest")
    try? await Task.sleep(for: .milliseconds(200))
    c.submit(4)
    equal(got, [1, 3, 4], "after a quiet interval: at once")
}

func testLogLines() {
    current = "log lines"
    equal(LiveLogLine.describe(.resume(LiveResume(epoch: "e", from: 5, to: 7)), bytes: 50), "resume · 3 changes (seq 5–7)")
    equal(LiveLogLine.describe(.resume(LiveResume(epoch: "e", from: 8, to: 7)), bytes: 50), "resume · up to date (seq 7)")
    equal(LiveLogLine.describe(.snap(LiveSnap(epoch: "e", seq: 9, state: LiveEntities())), bytes: 6450), "snap · seq 9 · 0 chats · 6.3 KB")
}

@main
struct Main {
    static func main() async {
        await testHandshake()
        await testRace()
        testRoutes()
        testHeartbeat()
        testPersistedResume()
        testCards()
        testAnswerFlowNeverReappears()
        testReplies()
        testStop()
        testSettled()
        await testCoalescer()
        testLogLines()
        print(failures == 0 ? "live tests: \(checks) checks passed" : "live tests: \(failures) of \(checks) checks failed")
        exit(failures == 0 ? 0 : 1)
    }
}
