import CryptoKit
import XCTest
@testable import WatchBridge
import WatchProtocol

final class PusherTests: XCTestCase {
    let key = PushSeal.newKey()
    let identity = RelayIdentity(macId: String(repeating: "a", count: 26), macSecret: "secret", staticKey: "")

    func device(key: String?, token: String? = "abcd", env: String? = "production") -> Device {
        var d = Device(id: "dev-1", name: "iPhone", tokenHash: "", createdAt: Date())
        d.apnsToken = token; d.apnsEnvironment = env; d.pushKey = key
        return d
    }

    func pusher() -> Pusher { Pusher(endpoint: .init(relay: "wss://relay.example", identity: identity)) }

    func body(_ r: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(r.httpBody)) as? [String: Any])
    }

    /// The relay and Apple see that a chat needs you, never which or why; the iPhone opens the whole note.
    func testAlertGoesToTheRelaySealed() throws {
        let p = pusher()
        p.macId = "mac-1"
        let note = PushNote.prompt(prompt("Bash", always: true), account: "Work")
        let r = try XCTUnwrap(p.request(note, to: device(key: key, env: "sandbox")))
        XCTAssertEqual(r.url?.absoluteString, "https://relay.example/v1/push/" + identity.macId)
        XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer secret")
        let raw = String(decoding: try XCTUnwrap(r.httpBody), as: UTF8.self)
        for secret in ["swift build", "Fix bug", "Work", "local_1", "p1\"", "dev-1", "PROMPT"] { XCTAssertFalse(raw.contains(secret), secret) }
        let b = try body(r)
        XCTAssertEqual(b["type"] as? String, "alert")
        XCTAssertEqual(b["kind"] as? String, "prompt")
        XCTAssertEqual(b["env"] as? String, "sandbox")
        let opened = try XCTUnwrap(PushSeal.open(XCTUnwrap(b["sealed"] as? String), key: key, .note))
        XCTAssertEqual(opened, note.payload(extra: [PushKey.device: "dev-1", PushKey.mac: "mac-1"]))
        // The chat's next prompt replaces this one: same blinded id, another chat's differs.
        XCTAssertEqual(b["collapse"] as? String, PushSeal.blind("prompt-local_1", key: key))
        XCTAssertNotEqual(b["collapse"] as? String, PushSeal.blind("prompt-local_2", key: key))
    }

    func testAnOlderAppGetsOnlyThePlainWords() throws {
        let b = try body(XCTUnwrap(pusher().request(PushNote.prompt(prompt("Bash", always: true), account: "Work"), to: device(key: nil))))
        XCTAssertEqual(Set(b.keys), ["type", "kind", "collapse", "token", "env"])
        XCTAssertNil(pusher().clearRequest(["p1"], to: device(key: nil)))
    }

    func testNothingGoesOutWithoutTheRelayOrAToken() {
        let note = PushNote(category: PushCategory.chat, title: "t", body: "b")
        XCTAssertNil(Pusher().request(note, to: device(key: key)))
        XCTAssertFalse(Pusher().isConfigured)
        XCTAssertNil(pusher().request(note, to: device(key: key, token: nil)))
        XCTAssertNil(pusher().request(note, to: device(key: key, token: "")))
    }

    func testKindsTheRelayHasWordsFor() {
        func kind(_ c: String) -> String { PushNote(category: c, title: "", body: "").kind }
        XCTAssertEqual([PushCategory.promptShellAlways, PushCategory.plan, PushCategory.choice, PushCategory.chat,
                        PushCategory.account, PushCategory.system, "TEST"].map(kind),
                       ["prompt", "prompt", "prompt", "chat", "account", "system", "test"])
    }

    /// Text that doesn't compress still fits once sealed.
    func testALongPromptFitsSealed() throws {
        var p = prompt("Bash", always: false)
        p.detail = (0..<3000).map { _ in String(UnicodeScalar(UInt8.random(in: 33...126))) }.joined()
        let note = PushNote.prompt(p, account: "Work", live: ("ep-1", 43))
        XCTAssertNotNil(note.userInfo[PushLiveKey.prompt])
        let b = try body(XCTUnwrap(pusher().request(note, to: device(key: key))))
        XCTAssertLessThanOrEqual(try XCTUnwrap(b["sealed"] as? String).count, PushNote.sealedLimit)
    }

    func testOutcomes() {
        func o(_ http: Int?, _ json: String = "") -> Pusher.Outcome { Pusher.outcome(http: http, body: Data(json.utf8), error: nil) }
        XCTAssertEqual(o(200, #"{"status":200}"#), .init(status: 200))
        XCTAssertTrue(o(200, #"{"status":410,"reason":"Unregistered"}"#).gone)
        XCTAssertTrue(o(200, #"{"status":400,"reason":"BadDeviceToken"}"#).gone)
        XCTAssertFalse(o(200, #"{"status":403,"reason":"InvalidProviderToken"}"#).gone)
        for http in [nil, 401, 404, 429, 502, 503] as [Int?] {
            XCTAssertEqual(o(http).status, 0, "Apple wasn't asked")
            XCTAssertFalse(o(http).gone, "the token stays")
            XCTAssertNotNil(o(http).problem)
        }
        XCTAssertGreaterThan(o(503).pause, 0)
        XCTAssertGreaterThan(o(429).pause, 0)
    }

    func testPayload() throws {
        let n = PushNote(category: "PROMPT", title: "Work · claude-watch", body: "swift build", threadId: "local_1",
                         collapseId: "prompt-local_1", userInfo: ["chatId": "local_1", "promptId": "p1"])
        let obj = try JSONSerialization.jsonObject(with: n.payload()) as! [String: Any]
        let aps = obj["aps"] as! [String: Any]
        XCTAssertEqual(aps["category"] as? String, "PROMPT")
        XCTAssertEqual((aps["alert"] as? [String: String])?["body"], "swift build")
        XCTAssertEqual(obj["promptId"] as? String, "p1")
    }

    func testPayloadCarriesTheDeviceAndMacForMultiMacPhones() throws {
        let n = PushNote(category: "PROMPT", title: "t", body: "b", userInfo: ["chatId": "local_1"])
        let obj = try JSONSerialization.jsonObject(with: n.payload(extra: [PushKey.device: "dev-1", PushKey.mac: "mac-1"]))
            as! [String: Any]
        XCTAssertEqual(obj["deviceId"] as? String, "dev-1")
        XCTAssertEqual(obj["macId"] as? String, "mac-1")
        XCTAssertEqual(obj["chatId"] as? String, "local_1")
    }

    func prompt(_ tool: String, always: Bool, kind: PendingPrompt.Kind = .permission) -> PendingPrompt {
        PendingPrompt(id: "p1", chatId: "local_1", profileId: "account-1", chatTitle: "Fix bug", toolName: tool,
                      summary: "swift build", source: .desktop, kind: kind, at: Date(), canAllowAlways: always)
    }

    func testPromptNoteCarriesIdsAndCategory() throws {
        let n = PushNote.prompt(prompt("Edit", always: true), account: "Work")
        let obj = try JSONSerialization.jsonObject(with: n.payload()) as! [String: Any]
        XCTAssertEqual((obj["aps"] as? [String: Any])?["category"] as? String, "PROMPT_ALWAYS")
        XCTAssertEqual(obj["chatId"] as? String, "local_1")
        XCTAssertEqual(obj["promptId"] as? String, "p1")
        XCTAssertEqual(obj["profileId"] as? String, "account-1")
        XCTAssertEqual(n.title, "Work · Fix bug")
        XCTAssertEqual(n.body, "Edit: swift build")
        XCTAssertEqual(n.threadId, "local_1")
        XCTAssertEqual(n.collapseId, "prompt-local_1")
    }

    func testSubagentPromptNamesTheSubagent() {
        var p = prompt("Bash", always: false)
        p.agent = "Explore: Map the parser"
        let n = PushNote.prompt(p, account: "Work")
        XCTAssertEqual(n.title, "Work · Fix bug")   // still the chat that runs it
        XCTAssertEqual(n.body, "Explore: Map the parser asks · Bash: swift build")
        XCTAssertEqual(n.userInfo["chatId"], "local_1")
    }

    func testPromptCategories() {
        XCTAssertEqual(PushNote.prompt(prompt("Edit", always: false), account: "W").category, PushCategory.prompt)
        XCTAssertEqual(PushNote.prompt(prompt("Edit", always: true), account: "W").category, PushCategory.promptAlways)
        XCTAssertEqual(PushNote.prompt(prompt("Bash", always: false), account: "W").category, PushCategory.promptShell)
        XCTAssertEqual(PushNote.prompt(prompt("Bash", always: true), account: "W").category, PushCategory.promptShellAlways)
        let q = PushNote.prompt(prompt("AskUserQuestion", always: false, kind: .question), account: "W")
        XCTAssertEqual(q.category, PushCategory.promptOpen, "questions from older Macs are answered on the Mac")
        XCTAssertEqual(q.body, "swift build")
        var term = prompt("Bash", always: false)
        term.viewOnly = true
        let t = PushNote.prompt(term, account: "W")
        XCTAssertEqual(t.category, PushCategory.promptOpen, "a terminal's view-only prompt has no Allow / Deny")
        XCTAssertTrue(t.body.hasSuffix("answer in the terminal"))
    }

    func testPlanNote() {
        var plan = prompt("ExitPlanMode", always: false, kind: .question)
        plan.viewOnly = false
        let n = PushNote.prompt(plan, account: "W")
        XCTAssertEqual(n.category, PushCategory.plan)
        XCTAssertEqual(n.body, "Plan ready. Approve it or keep planning.")
        XCTAssertFalse(n.mutableContent)
    }

    func testSingleChoiceNoteCarriesItsOptions() throws {
        var q = prompt("AskUserQuestion", always: false, kind: .question)
        q.viewOnly = false
        q.questions = [PromptQuestion(question: "Which database?", options: [.init(label: "Postgres"), .init(label: "SQLite")])]
        let n = PushNote.prompt(q, account: "W")
        XCTAssertEqual(n.category, PushCategory.choice)
        let obj = try JSONSerialization.jsonObject(with: n.payload()) as! [String: Any]
        XCTAssertEqual((obj["aps"] as? [String: Any])?["mutable-content"] as? Int, 1)
        XCTAssertEqual(obj["question"] as? String, "Which database?")
        XCTAssertEqual(obj["option0"] as? String, "Postgres")
        XCTAssertEqual(obj["option1"] as? String, "SQLite")
        XCTAssertNil(obj["option2"])
        XCTAssertEqual(n.collapseId, "prompt-local_1", "one per chat")
        q.questions?[0].multiSelect = true
        let multi = PushNote.prompt(q, account: "W")
        XCTAssertEqual(multi.category, PushCategory.promptOpen)
        XCTAssertNil(multi.userInfo["option0"])
        XCTAssertFalse(multi.mutableContent)
    }

    /// The largest question a push still carries whole: 1,000-byte question, four 150-byte options, long title.
    func testWorstCaseChoicePushFitsAPNs() {
        var q = prompt("AskUserQuestion", always: false, kind: .question)
        q.viewOnly = false
        q.chatTitle = String(repeating: "پ", count: 400)
        q.summary = String(repeating: "پ", count: 400)
        let opt = String(repeating: "پ", count: 75)   // 150 bytes
        q.questions = [PromptQuestion(question: String(repeating: "پ", count: 500), options: Array(repeating: .init(label: opt), count: 4))]
        let n = PushNote.prompt(q, account: String(repeating: "پ", count: 100))
        XCTAssertEqual(n.category, PushCategory.choice)
        XCTAssertLessThan(n.payload().count, 4096)
        XCTAssertLessThan(PushNote.prompt(q, account: String(repeating: "پ", count: 100), live: ("ep", 1)).payload().count, 4096,
                          "with the live keys too")
    }

    /// Protocol 5: the prompt rides along (as the phone reads it) with the live epoch and seq; a long detail is cut to fit.
    func testPromptNoteCarriesTheLivePrompt() throws {
        var p = prompt("Bash", always: false)
        p.detail = String(repeating: "x", count: 300)
        let n = PushNote.prompt(p, account: "Work", live: ("ep-1", 42))
        let obj = try JSONSerialization.jsonObject(with: n.payload(extra: [PushKey.device: "dev-1", PushKey.mac: "mac-1"])) as! [String: Any]
        XCTAssertEqual(obj["liveEpoch"] as? String, "ep-1")
        XCTAssertEqual(obj["liveSeq"] as? String, "42")
        let json = try XCTUnwrap(obj["livePrompt"] as? String)
        let back = try WireCoder.decoder.decode(PendingPrompt.self, from: Data(json.utf8))
        XCTAssertEqual(back.id, "p1")
        XCTAssertEqual(back.detail, p.detail, "short detail kept whole")
        XCTAssertNil(PushNote.prompt(p, account: "Work").userInfo["livePrompt"], "none without a live mark")

        p.detail = String(repeating: "پ", count: 4000)   // 8 KB
        let big = PushNote.prompt(p, account: "Work", live: ("ep-1", 43))
        let bigPayload = big.payload(extra: [PushKey.device: String(repeating: "d", count: 36), PushKey.mac: String(repeating: "m", count: 36)])
        XCTAssertLessThanOrEqual(bigPayload.count, 4096)
        let cut = try WireCoder.decoder.decode(PendingPrompt.self, from: Data(try XCTUnwrap(big.userInfo["livePrompt"]).utf8))
        XCTAssertTrue(cut.detail?.hasSuffix("…") == true)
        XCTAssertGreaterThan(cut.detail?.count ?? 0, 100, "cut, not dropped")
    }

    func testClearPayloadIsSilent() throws {
        let obj = try JSONSerialization.jsonObject(with: PushNote.clearPayload(["p1", "p2"])) as! [String: Any]
        let aps = obj["aps"] as! [String: Any]
        XCTAssertEqual(aps["content-available"] as? Int, 1)
        XCTAssertNil(aps["alert"])
        XCTAssertEqual(obj["clearPrompts"] as? String, "p1,p2")
    }

    func testClearRequestIsASealedBackgroundPush() throws {
        let b = try body(XCTUnwrap(pusher().clearRequest(["p1"], to: device(key: key))))
        XCTAssertEqual(b["type"] as? String, "background")
        XCTAssertEqual(PushSeal.open(try XCTUnwrap(b["sealed"] as? String), key: key, .note), PushNote.clearPayload(["p1"]))
        XCTAssertNil(pusher().clearRequest([], to: device(key: key)))
    }

    // MARK: Dedupe

    func testLedgerPushesEachPromptOnceAndClearsTheOnesThatWent() {
        var ledger = PromptPushLedger()
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let a = prompt("Edit", always: false), b = { var p = self.prompt("Bash", always: false); p.id = "p2"; return p }()
        var r = ledger.update([a], now: t)
        XCTAssertEqual(r.push.map(\.id), ["p1"])
        XCTAssertEqual(r.cleared, [])
        r = ledger.update([a, b], now: t.addingTimeInterval(2))
        XCTAssertEqual(r.push.map(\.id), ["p2"], "p1 isn't pushed again")
        r = ledger.update([b], now: t.addingTimeInterval(4))
        XCTAssertEqual(r.push.map(\.id), [])
        XCTAssertEqual(r.cleared, ["p1"], "answered elsewhere")
        r = ledger.update([a, b], now: t.addingTimeInterval(6))
        XCTAssertEqual(r.push.map(\.id), [], "a prompt that flickers back isn't pushed twice")
        r = ledger.update([], now: t.addingTimeInterval(8))
        XCTAssertEqual(r.cleared, ["p1", "p2"])
        r = ledger.update([a], now: t.addingTimeInterval(PromptPushLedger.memory + 60))
        XCTAssertEqual(r.push.map(\.id), ["p1"], "forgotten after a day")
    }
}
