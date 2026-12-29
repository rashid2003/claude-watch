import XCTest
@testable import WatchBridge
import WatchProtocol

final class FakeSource: MessageSource {
    var queued: [ChatMessage] = []
    func poll() -> [ChatMessage] { defer { queued = [] }; return queued }
}

final class FakeHandler: BridgeHandler {
    var snap = Snapshot(at: Date(timeIntervalSince1970: 1_790_600_000), accounts: [], queue: [], engineOwner: true, scanning: false)
    var performed: [String] = []
    var commands: [BridgeCommand] = []
    var busy = Set<String>()
    let source = FakeSource()
    var finish: ((JobStatus, String?) -> Void)?

    func snapshot() -> Snapshot? { snap }
    func status(for device: Device) -> BridgeStatus {
        BridgeStatus(macName: "Test Mac", version: "1", warnings: [], pushConfigured: false, deviceId: device.id, notify: device.notify)
    }
    func messages(chatId: String, before: Int?, limit: Int) -> MessagesPage? {
        chatId == "local_1" ? MessagesPage(messages: [ChatMessage(id: "m", kind: .user, at: Date(), text: "hi")], before: nil) : nil
    }
    var cursorsAsked: [String?] = []
    func messages(chatId: String, cursor: String?, limit: Int) -> MessagesPage? {
        guard chatId == "local_1" else { return nil }
        cursorsAsked.append(cursor)
        return MessagesPage(messages: [ChatMessage(id: "c", kind: .user, at: Date(), text: "by cursor")], before: nil, cursor: "o:1:2")
    }
    func subscribe(chatId: String) -> (source: MessageSource, initial: [ChatMessage])? {
        guard chatId == "local_1" else { return nil }
        let initial = (0..<250).map { ChatMessage(id: "m\($0)", kind: .assistant, at: Date(), text: "\($0)") }
        return (source, initial)
    }
    func agentMessages(chatId: String, agent: String, cursor: String?, limit: Int) -> Result<MessagesPage, PageRefusal> {
        guard chatId == "local_1" else { return .failure(PageRefusal(404, "No such chat")) }
        guard agent == "toolu_A1" else { return .failure(PageRefusal(404, "This sub-agent has no transcript on the Mac yet")) }
        return .success(MessagesPage(messages: [ChatMessage(id: "s", kind: .user, at: Date(), text: "sub-agent prompt \(cursor ?? "newest")")],
                                     before: nil, cursor: cursor == nil ? "3" : nil))
    }
    func file(chatId: String, path: String, base: String?) -> Result<ServedFile, PageRefusal> {
        switch path {
        case "/p/گ b.bin": .success(.file(path: path, data: Data(repeating: 7, count: 3 << 20)))
        case "docs": .success(.folder(FolderListing(path: "/p/docs", entries: [.init(name: "a.md", isFolder: false, size: 1)])))
        default: .failure(PageRefusal(403, "outside \(base ?? "-")"))
        }
    }
    func folders(profileId: String) -> [FolderSuggestion] { [FolderSuggestion(cwd: "/tmp", lastUsedAt: Date())] }
    func usage(profileId: String) -> [UsageSample] { [] }
    var health: SystemHealth?
    func systemHealth() -> SystemHealth? { health }
    func check(_ command: BridgeCommand) -> (Int, String)? {
        if case .reply(let c, _) = command, busy.contains(c) { return (409, "Claude is still working") }
        return nil
    }
    func perform(_ command: BridgeCommand, device: Device, done: @escaping (JobStatus, String?) -> Void) {
        performed.append(command.name)
        commands.append(command)
        finish = done
    }
    var drafts: [String: String] = [:]
    func setDraft(chatId: String, text: String, device: Device) -> Bool {
        guard chatId == "local_1" else { return false }
        drafts[chatId] = text
        return true
    }
}

final class ServerTests: XCTestCase {
    var server: BridgeServer!
    var handler: FakeHandler!
    var port: UInt16 = 0
    var devicesURL: URL!

    override func setUp() {
        handler = FakeHandler()
        port = UInt16.random(in: 20000...40000)
        devicesURL = FileManager.default.temporaryDirectory.appendingPathComponent("devices-\(UUID().uuidString).json")
        let audit = AuditLog(url: FileManager.default.temporaryDirectory.appendingPathComponent("audit-\(UUID().uuidString).jsonl"))
        server = BridgeServer(port: port, devices: DeviceStore(url: devicesURL), audit: audit, macName: "Test Mac",
                              handler: handler, hosts: { ["127.0.0.1"] })
        server.start()
        let ready = expectation(description: "listening")
        DispatchQueue.global().async { [self] in
            for _ in 0..<50 { if !server.boundHosts.isEmpty { break }; usleep(20_000) }
            usleep(100_000)
            ready.fulfill()
        }
        wait(for: [ready], timeout: 3)
    }

    override func tearDown() {
        server.stop()
        try? FileManager.default.removeItem(at: devicesURL)
    }

    func request(_ method: String, _ path: String, token: String? = nil, body: Encodable? = nil) async throws -> (Int, Data) {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        r.httpMethod = method
        if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body { r.httpBody = try WireCoder.encoder.encode(body); r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, resp) = try await URLSession.shared.data(for: r)
        return ((resp as! HTTPURLResponse).statusCode, data)
    }

    func pair() async throws -> String {
        let code = server.pairing.open()
        let (status, data) = try await request("POST", "/pair", body: PairRequest(code: code, deviceName: "Test iPhone"))
        XCTAssertEqual(status, 200)
        let r = try WireCoder.decoder.decode(PairResponse.self, from: data)
        XCTAssertEqual(r.macName, "Test Mac")
        return r.token
    }

    func testServesFiles() async throws {
        let token = try await pair()
        func get(_ q: [String: String], token: String?) async throws -> (HTTPURLResponse, Data) {
            var c = URLComponents(string: "http://127.0.0.1:\(port)/v1/chats/local_1/file")!
            c.queryItems = q.map { URLQueryItem(name: $0.key, value: $0.value) }
            var r = URLRequest(url: c.url!)
            if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
            let (d, resp) = try await URLSession.shared.data(for: r)
            return (resp as! HTTPURLResponse, d)
        }
        var (r, d) = try await get(["path": "/p/گ b.bin"], token: token)
        XCTAssertEqual(r.statusCode, 200)
        XCTAssertEqual(d, Data(repeating: 7, count: 3 << 20))
        XCTAssertEqual(r.value(forHTTPHeaderField: FileView.Header.kind), "file")
        XCTAssertEqual(r.value(forHTTPHeaderField: FileView.Header.path)?.removingPercentEncoding, "/p/گ b.bin")
        (r, d) = try await get(["path": "docs"], token: token)
        XCTAssertEqual(r.value(forHTTPHeaderField: FileView.Header.kind), "folder")
        XCTAssertEqual(try WireCoder.decoder.decode(FolderListing.self, from: d).entries.map(\.name), ["a.md"])
        (r, d) = try await get(["path": "x", "base": "/b"], token: token)
        XCTAssertEqual(r.statusCode, 403)
        XCTAssertEqual(try WireCoder.decoder.decode(WireError.self, from: d).error, "outside /b")
        (r, _) = try await get([:], token: token)
        XCTAssertEqual(r.statusCode, 400)
        (r, _) = try await get(["path": "docs"], token: nil)
        XCTAssertEqual(r.statusCode, 401)
    }

    func testUnauthenticatedIsRejected() async throws {
        let (status, _) = try await request("GET", "/v1/snapshot")
        XCTAssertEqual(status, 401)
        let (s2, _) = try await request("GET", "/v1/snapshot", token: "nope")
        XCTAssertEqual(s2, 401)
    }

    func testSubagentMessages() async throws {
        let token = try await pair()
        let (s, data) = try await request("GET", "/v1/chats/local_1/agents/toolu_A1/messages?limit=10&cursor=", token: token)
        XCTAssertEqual(s, 200)
        let page = try WireCoder.decoder.decode(MessagesPage.self, from: data)
        XCTAssertEqual(page.messages.first?.text, "sub-agent prompt newest")
        XCTAssertEqual(page.cursor, "3")
        let (_, older) = try await request("GET", "/v1/chats/local_1/agents/toolu_A1/messages?cursor=3", token: token)
        XCTAssertEqual(try WireCoder.decoder.decode(MessagesPage.self, from: older).messages.first?.text, "sub-agent prompt 3")
        // Unknown sub-agent: a 404 with a sentence the phone shows.
        let (missing, body) = try await request("GET", "/v1/chats/local_1/agents/nope/messages", token: token)
        XCTAssertEqual(missing, 404)
        XCTAssertTrue(String(decoding: body, as: UTF8.self).contains("no transcript on the Mac"))
        let (unauth, _) = try await request("GET", "/v1/chats/local_1/agents/toolu_A1/messages")
        XCTAssertEqual(unauth, 401)
    }

    func testPairingThenReads() async throws {
        let (bad, _) = try await request("POST", "/pair", body: PairRequest(code: "123", deviceName: "x"))
        XCTAssertEqual(bad, 403)
        let token = try await pair()
        let (s, data) = try await request("GET", "/v1/snapshot", token: token)
        XCTAssertEqual(s, 200)
        XCTAssertEqual(try WireCoder.decoder.decode(Snapshot.self, from: data).engineOwner, true)
        let (m, mdata) = try await request("GET", "/v1/chats/local_1/messages?limit=10", token: token)
        XCTAssertEqual(m, 200)
        XCTAssertEqual(try WireCoder.decoder.decode(MessagesPage.self, from: mdata).messages.first?.text, "hi")
        let (missing, _) = try await request("GET", "/v1/chats/nope/messages", token: token)
        XCTAssertEqual(missing, 404)
        // Newer phones page by cursor: empty for the newest page, then the cursor they were given.
        let (_, newest) = try await request("GET", "/v1/chats/local_1/messages?limit=10&cursor=", token: token)
        XCTAssertEqual(try WireCoder.decoder.decode(MessagesPage.self, from: newest).cursor, "o:1:2")
        _ = try await request("GET", "/v1/chats/local_1/messages?limit=10&cursor=o:1:2", token: token)
        XCTAssertEqual(handler.cursorsAsked, [nil, "o:1:2"])
        let (gone, _) = try await request("GET", "/v1/chats/nope/messages?cursor=", token: token)
        XCTAssertEqual(gone, 404)
    }

    func testCommandsAreIdempotentAndCanBeRefused() async throws {
        let token = try await pair()
        let body = ReplyBody(requestId: "req-1", text: "continue")
        let (s1, d1) = try await request("POST", "/v1/chats/local_1/reply", token: token, body: body)
        let (s2, d2) = try await request("POST", "/v1/chats/local_1/reply", token: token, body: body)
        XCTAssertEqual(s1, 202); XCTAssertEqual(s2, 202)
        let j1 = try WireCoder.decoder.decode(Accepted.self, from: d1).job
        let j2 = try WireCoder.decoder.decode(Accepted.self, from: d2).job
        XCTAssertEqual(j1.id, j2.id)
        XCTAssertEqual(handler.performed, ["reply"], "ran once")

        handler.busy = ["local_2"]
        let (s3, d3) = try await request("POST", "/v1/chats/local_2/reply", token: token, body: ReplyBody(text: "hi"))
        XCTAssertEqual(s3, 409)
        XCTAssertEqual(try WireCoder.decoder.decode(WireError.self, from: d3).error, "Claude is still working")

        let (s4, _) = try await request("POST", "/v1/chats/local_1/reply", token: token, body: ReplyBody(text: "   "))
        XCTAssertEqual(s4, 400)
    }

    func testLimitActionRoutes() async throws {
        let token = try await pair()
        let (a, _) = try await request("POST", "/v1/chats/local_1/continue-elsewhere", token: token,
                                       body: ContinueElsewhereBody(toProfileId: "terminal:claude-2"))
        let (b, _) = try await request("POST", "/v1/chats/local_1/schedule-continue", token: token, body: ScheduleContinueBody())
        let (c, _) = try await request("POST", "/v1/chats/local_1/schedule-cancel", token: token, body: PlainCommand())
        let (d, _) = try await request("POST", "/v1/chats/local_1/open", token: token, body: PlainCommand())
        XCTAssertEqual([a, b, c, d], [202, 202, 202, 202])
        XCTAssertEqual(handler.performed, ["continue-elsewhere", "schedule-continue", "schedule-cancel", "open"])
        XCTAssertEqual(handler.commands.first.map { cmd -> String? in
            if case .continueElsewhere(_, let to, let text) = cmd { return (to ?? "-") + "|" + text } else { return nil } } ?? nil,
                       "terminal:claude-2|continue")
        let (bad, _) = try await request("POST", "/v1/chats/local_1/continue-elsewhere", token: token, body: ["nope": 1])
        XCTAssertEqual(bad, 400)
    }

    func testChatManageRoutes() async throws {
        let token = try await pair()
        let (a, _) = try await request("POST", "/v1/chats/local_1/manage", token: token,
                                       body: ManageChatBody(action: .rename, title: "  New\nname  "))
        let (b, _) = try await request("POST", "/v1/chats/local_1/manage", token: token, body: ManageChatBody(action: .archive))
        let (c, _) = try await request("POST", "/v1/chats/cmd-1-ab/manage", token: token, body: ManageChatBody(action: .end))
        let (d, _) = try await request("POST", "/v1/edits/ed-1-ab/restart", token: token, body: PlainCommand())
        let (e, _) = try await request("POST", "/v1/edits/ed-1-ab/cancel", token: token, body: PlainCommand())
        XCTAssertEqual([a, b, c, d, e], [202, 202, 202, 202, 202])
        XCTAssertEqual(handler.performed, ["chat-rename", "chat-archive", "chat-end", "restart-edit", "cancel-edit"])
        guard case .manageChat(let id, .rename, let title) = handler.commands[0] else { return XCTFail("not a rename") }
        XCTAssertEqual(id, "local_1")
        XCTAssertEqual(title, "New name", "one line, trimmed")
        guard case .manageChat(_, .archive, nil) = handler.commands[1] else { return XCTFail("archive carries no title") }
        XCTAssertEqual(handler.commands[0].target, "local_1 → New name")
        // A rename with no name, or an action this Mac doesn't know, is a bad body.
        let (blank, _) = try await request("POST", "/v1/chats/local_1/manage", token: token, body: ManageChatBody(action: .rename, title: "  "))
        let (unknown, _) = try await request("POST", "/v1/chats/local_1/manage", token: token, body: ["requestId": "x", "action": "pin"])
        XCTAssertEqual([blank, unknown], [400, 400])
    }

    func testBuddyRoute() async throws {
        let token = try await pair()
        let (ok, _) = try await request("POST", "/v1/buddy", token: token, body: SetBuddyBody(style: "pixel"))
        XCTAssertEqual(ok, 202)
        guard case .setBuddy("pixel")? = handler.commands.last else { return XCTFail("not the buddy") }
        let (bad, _) = try await request("POST", "/v1/buddy", token: token, body: SetBuddyBody(style: "dragon"))
        XCTAssertEqual(bad, 400)
    }

    func testModelRoutes() async throws {
        let token = try await pair()
        let (a, _) = try await request("POST", "/v1/chats/local_1/model", token: token, body: SetModelBody(choice: ModelChoice(model: "opus")))
        XCTAssertEqual(a, 202)
        guard case .setModel("local_1", let c)? = handler.commands.last else { return XCTFail("not a model change") }
        XCTAssertEqual(c, ModelChoice(model: "opus"))
        func new(_ m: ModelChoice?) async throws -> Int {
            try await request("POST", "/v1/chats/new", token: token,
                              body: NewChatBody(profileId: "default", cwd: "/tmp", prompt: "hi", target: .terminal, choice: m)).0
        }
        let b = try await new(ModelChoice(model: "sonnet", effort: "low"))
        XCTAssertEqual(b, 202)
        guard case .newChat(_, _, _, _, _, _, _, let m)? = handler.commands.last else { return XCTFail() }
        XCTAssertEqual(m, ModelChoice(model: "sonnet", effort: "low"))
        _ = try await new(nil)
        guard case .newChat(_, _, _, _, _, _, _, nil)? = handler.commands.last else { return XCTFail("older phones send no model") }
        // Nothing that isn't a model or an effort reaches a command line or a terminal.
        let count = handler.commands.count
        let bad = try await new(ModelChoice(model: "--dangerously-skip-permissions"))
        let (line, _) = try await request("POST", "/v1/chats/local_1/model", token: token, body: SetModelBody(choice: ModelChoice(model: "opus\n/exit")))
        let (none, _) = try await request("POST", "/v1/chats/local_1/model", token: token, body: SetModelBody(choice: ModelChoice()))
        XCTAssertEqual([bad, line, none], [400, 400, 400])
        XCTAssertEqual(handler.commands.count, count)
    }

    func testDraftsAreStoredWithoutAJob() async throws {
        let token = try await pair()
        let (s1, _) = try await request("POST", "/v1/chats/local_1/draft", token: token, body: DraftBody(text: "half"))
        XCTAssertEqual(s1, 204)
        XCTAssertEqual(handler.drafts["local_1"], "half")
        XCTAssertTrue(handler.performed.isEmpty)
        let (s2, _) = try await request("POST", "/v1/chats/nope/draft", token: token, body: DraftBody(text: "x"))
        XCTAssertEqual(s2, 404)
        let (s3, _) = try await request("POST", "/v1/chats/local_1/draft", token: token, body: ["nope": 1])
        XCTAssertEqual(s3, 400)
    }

    func testStreamSnapshotSubscriptionJobsAndRevoke() async throws {
        let token = try await pair()
        var r = URLRequest(url: URL(string: "ws://127.0.0.1:\(port)/v1/stream")!)
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let ws = URLSession.shared.webSocketTask(with: r)
        ws.resume()
        func next() async throws -> WSServerMessage {
            let m = try await ws.receive()
            guard case .string(let s) = m else { throw URLError(.badServerResponse) }
            return try WireCoder.decoder.decode(WSServerMessage.self, from: Data(s.utf8))
        }
        guard case .snapshot = try await next() else { return XCTFail("snapshot first") }

        let sub = try WireCoder.encoder.encode(WSClientMessage(type: .subscribe, chatId: "local_1"))
        try await ws.send(.string(String(decoding: sub, as: UTF8.self)))
        guard case .messages(let id, let batch, let reset, let before, nil) = try await next() else { return XCTFail("messages") }
        XCTAssertEqual(id, "local_1"); XCTAssertTrue(reset)
        XCTAssertEqual(batch.count, BridgeServer.initialBatch)
        XCTAssertEqual(before, 50)

        // A phone that pages by cursor gets the newest messages with a cursor instead of an index.
        let subCursor = try WireCoder.encoder.encode(WSClientMessage(type: .subscribe, chatId: "local_1", cursors: true))
        try await ws.send(.string(String(decoding: subCursor, as: UTF8.self)))
        guard case .messages(_, let batch2, true, nil, let cursor) = try await next() else { return XCTFail("cursor messages") }
        XCTAssertEqual(batch2.count, BridgeServer.initialBatch)
        XCTAssertEqual(cursor, "50")

        handler.source.queued = [ChatMessage(id: "new", kind: .assistant, at: Date(), text: "fresh")]
        guard case .messages(_, let more, false, _, _) = try await next() else { return XCTFail("update") }
        XCTAssertEqual(more.map(\.id), ["new"])

        let (_, d) = try await request("POST", "/v1/chats/local_1/stop", token: token, body: PlainCommand())
        let job = try WireCoder.decoder.decode(Accepted.self, from: d).job
        handler.finish?(.done, nil)
        guard case .job(let j) = try await next() else { return XCTFail("job event") }
        XCTAssertEqual(j.id, job.id); XCTAssertEqual(j.status, .done)

        var changed = handler.snap
        changed.engineOwner = false
        server.publish(snapshot: changed)
        guard case .snapshot(let s) = try await next() else { return XCTFail("republished snapshot") }
        XCTAssertFalse(s.engineOwner)

        let device = server.devices.all.first!
        server.revoke(deviceId: device.id)
        do { _ = try await next(); XCTFail("socket should close") } catch {}
        let (after, _) = try await request("GET", "/v1/snapshot", token: token)
        XCTAssertEqual(after, 401)
    }

    func testDevicesRememberTheAppVersionTheySendAndOldOnesKeepWorking() async throws {
        let token = try await pair()
        XCTAssertNil(server.devices.all.first?.client, "a phone that sends no version")
        let (old, _) = try await request("GET", "/v1/snapshot", token: token)
        XCTAssertEqual(old, 200)

        let info = ClientInfo(appVersion: "1.3", build: "202610090100")
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/status")!)
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        for (k, v) in info.headers { r.setValue(v, forHTTPHeaderField: k) }
        let (data, resp) = try await URLSession.shared.data(for: r)
        XCTAssertEqual((resp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(try WireCoder.decoder.decode(BridgeStatus.self, from: data).protocolVersion, WireProtocol.current)
        XCTAssertEqual(server.devices.all.first?.client, info)
        // Kept on disk, and not wiped by a later request without headers (the widget's own fetch).
        _ = try await request("GET", "/v1/snapshot", token: token)
        XCTAssertEqual(DeviceStore(url: devicesURL).all.first?.client, info)
    }

    func testPairingRecordsTheAppVersion() async throws {
        let code = server.pairing.open()
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/pair")!)
        r.httpMethod = "POST"
        r.httpBody = try WireCoder.encoder.encode(PairRequest(code: code, deviceName: "New iPhone"))
        let info = ClientInfo(appVersion: "2.0", build: "1", protocolVersion: 1)
        for (k, v) in info.headers { r.setValue(v, forHTTPHeaderField: k) }
        let (_, resp) = try await URLSession.shared.data(for: r)
        XCTAssertEqual((resp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(server.devices.all.first?.client, info)
        XCTAssertEqual(server.devices.all.first?.client?.hint(), .updatePhone)
    }

    func testDeviceRegistration() async throws {
        let token = try await pair()
        let (s, data) = try await request("POST", "/v1/devices", token: token,
                                           body: DeviceRegistration(apnsToken: "abcd", environment: "sandbox", notify: ["finished": false]))
        XCTAssertEqual(s, 200)
        XCTAssertEqual(try WireCoder.decoder.decode(BridgeStatus.self, from: data).notify["finished"], false)
        let d = server.devices.all.first!
        XCTAssertEqual(d.apnsToken, "abcd")
        XCTAssertFalse(d.wants(.finished))
        XCTAssertTrue(d.wants(.prompt))
    }

    static func health(history: Int = 3) -> SystemHealth {
        SystemHealth(at: Date(timeIntervalSince1970: 1_790_600_000), level: .warn, reasons: ["swap 8.0/10 GB"],
                     pressure: .ok, memTotal: 32 << 30, memUsed: 20 << 30, memCompressed: 3 << 30,
                     swapUsed: 8 << 30, swapTotal: 10 << 30, diskFree: 80 << 30, diskTotal: 994 << 30,
                     load1: 6, load5: 5, cores: 10, thermal: "nominal",
                     apps: [AppUsage(id: "/Applications/Docker.app", name: "Docker", rss: 6 << 30, cpu: 40, processes: 7,
                                     pids: [501, 502], mainPid: 501, canQuit: true, canKill: true)],
                     cleanable: [], history: (0..<history).map {
                         HealthPoint(at: Date(timeIntervalSince1970: Double(1_790_600_000 + $0 * 5)), memUsed: 1, swapUsed: 2, diskFree: 3, load1: 4)
                     },
                     auto: AutoActSummary(enabled: false, afterSeconds: 120, quitApps: [], closeIdleClaude: false, cleanTargets: []))
    }

    func testAccountVisibilityCommand() async throws {
        let token = try await pair()
        let (s1, _) = try await request("POST", "/v1/accounts/visibility", token: token,
                                        body: AccountVisibilityBody(key: "acct/org", hidden: true))
        XCTAssertEqual(s1, 202)
        XCTAssertEqual(handler.performed.last, "hide-account")
        let (s2, _) = try await request("POST", "/v1/accounts/visibility", token: token,
                                        body: AccountVisibilityBody(key: "acct/org", hidden: false))
        XCTAssertEqual(s2, 202)
        XCTAssertEqual(handler.performed.last, "show-account")
        let (s3, _) = try await request("POST", "/v1/accounts/visibility", token: token, body: AccountVisibilityBody(key: "", hidden: true))
        XCTAssertEqual(s3, 400)
        XCTAssertEqual(BridgeCommand.setAccountHidden(key: "acct/org", hidden: true).target, "acct/org")
    }

    func testNewChatWindowAndRunCommandRoutes() async throws {
        let token = try await pair()
        // "Start in Terminal": the window flag only counts for the terminal target; older phones send none.
        let (a, _) = try await request("POST", "/v1/chats/new", token: token,
                                       body: NewChatBody(profileId: "terminal:claude-1", cwd: "/tmp", prompt: "", target: .terminal, openWindow: true))
        let (b, _) = try await request("POST", "/v1/chats/new", token: token,
                                       body: NewChatBody(profileId: "default", cwd: "/tmp", prompt: "hi", target: .desktop, openWindow: true))
        let (c, _) = try await request("POST", "/v1/chats/new", token: token,
                                       body: NewChatBody(profileId: "default", cwd: "/tmp", prompt: "hi", target: .terminal))
        XCTAssertEqual([a, b, c], [202, 202, 202])
        let windows = handler.commands.map { cmd -> Bool? in
            if case .newChat(_, _, _, _, _, let w, _, _) = cmd { return w } else { return nil }
        }
        XCTAssertEqual(windows, [true, false, false])

        let (d, _) = try await request("POST", "/v1/terminal/run", token: token, body: RunCommandBody(cwd: "/tmp", command: " make test "))
        XCTAssertEqual(d, 202)
        XCTAssertEqual(handler.performed.last, "run-command")
        guard case .runCommand(let cwd, let command)? = handler.commands.last else { return XCTFail() }
        XCTAssertEqual([cwd, command], ["/tmp", "make test"])
        XCTAssertEqual(handler.commands.last?.target, "/tmp $ make test", "the audit log keeps what was run")

        // No command: just the shell (a terminal session that stays open).
        let (e, _) = try await request("POST", "/v1/terminal/run", token: token, body: RunCommandBody(cwd: "/tmp", command: "  "))
        XCTAssertEqual(e, 202)
        guard case .runCommand(_, let none)? = handler.commands.last else { return XCTFail() }
        XCTAssertEqual(none, "")
        let (f, _) = try await request("POST", "/v1/terminal/run", token: token, body: RunCommandBody(cwd: "", command: "ls"))
        XCTAssertEqual(f, 400)
        // A line typed into a session is a command too: the audit log keeps it; a chat reply keeps only the chat.
        XCTAssertEqual(BridgeCommand.reply(chatId: "cmd-abc", text: "rm -rf build").target, "cmd-abc $ rm -rf build")
        XCTAssertEqual(BridgeCommand.reply(chatId: "local_1", text: "secret plans").target, "local_1")
    }

    func upload(_ data: Data, name: String?, token: String?) async throws -> (Int, Data) {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/uploads")!)
        r.httpMethod = "POST"
        if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let name {
            r.setValue(name.addingPercentEncoding(withAllowedCharacters: .alphanumerics), forHTTPHeaderField: NewChatAttachments.Header.filename)
        }
        r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let (body, resp) = try await URLSession.shared.upload(for: r, from: data)
        return ((resp as! HTTPURLResponse).statusCode, body)
    }

    func testUploadsTakeFilesPastTheUsualCap() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("uploads-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let token = try await pair()
        // No store: attachments are off.
        let (off, _) = try await upload(Data("x".utf8), name: "a.txt", token: token)
        XCTAssertEqual(off, 404)

        server.uploads = UploadStore(root: root)
        let (anon, _) = try await upload(Data("x".utf8), name: "a.txt", token: nil)
        XCTAssertEqual(anon, 401)
        let (nameless, _) = try await upload(Data("x".utf8), name: nil, token: token)
        XCTAssertEqual(nameless, 400)
        let (empty, _) = try await upload(Data(), name: "a.txt", token: token)
        XCTAssertEqual(empty, 400)

        let photo = Data((0..<(3 << 20)).map { UInt8(truncatingIfNeeded: $0) })   // 3 MB: past the 1 MB of other requests
        let (s, d) = try await upload(photo, name: "../Screen Shot ü.png", token: token)
        XCTAssertEqual(s, 201)
        let r = try WireCoder.decoder.decode(UploadResponse.self, from: d)
        XCTAssertEqual(r.name, "Screen Shot ü.png")
        XCTAssertEqual(r.size, photo.count)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(server.uploads?.file(r.id))), photo)
    }

    func testNewChatListsItsAttachmentsUnderThePrompt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("uploads-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let token = try await pair()
        func start(_ ids: [String]?, prompt: String = "What's in these?") async throws -> (Int, String) {
            let (s, d) = try await request("POST", "/v1/chats/new", token: token,
                                           body: NewChatBody(profileId: "default", cwd: "/tmp", prompt: prompt, target: .terminal, attachments: ids))
            return (s, (try? WireCoder.decoder.decode(WireError.self, from: d))?.error ?? "")
        }
        // A Mac without uploads refuses attachments outright rather than start without them.
        let (off, why) = try await start(["0123456789abcdef01234567"])
        XCTAssertEqual(off, 400)
        XCTAssertTrue(why.contains("can't take attachments"), why)

        let store = UploadStore(root: root)
        server.uploads = store
        let a = try store.save(Data("a".utf8), filename: "shot.jpg"), b = try store.save(Data("b".utf8), filename: "spec.pdf")
        let (ok, _) = try await start([a.id, b.id])
        XCTAssertEqual(ok, 202)
        guard case .newChat(_, _, let prompt, _, _, _, let files, _)? = handler.commands.last else { return XCTFail() }
        XCTAssertEqual(files, [a.url.path, b.url.path])
        XCTAssertEqual(prompt, "What's in these?\n\n\(NewChatAttachments.heading)\n- \(a.url.path)\n- \(b.url.path)")

        // Unknown or expired ids, and too many, are refused with a reason; no job starts.
        let count = handler.commands.count
        let (gone, goneWhy) = try await start([a.id, "0123456789abcdef01234567"])
        XCTAssertEqual(gone, 400)
        XCTAssertTrue(goneWhy.contains("no longer on the Mac"), goneWhy)
        let (many, manyWhy) = try await start(Array(repeating: a.id, count: NewChatAttachments.maxCount + 1))
        XCTAssertEqual(many, 400)
        XCTAssertTrue(manyWhy.contains("up to \(NewChatAttachments.maxCount)"), manyWhy)
        XCTAssertEqual(handler.commands.count, count)

        // No attachments: the prompt as sent, no files (older phones).
        let (plain, _) = try await start(nil, prompt: "hi")
        XCTAssertEqual(plain, 202)
        guard case .newChat(_, _, let p2, _, _, _, let f2, _)? = handler.commands.last else { return XCTFail() }
        XCTAssertEqual(p2, "hi")
        XCTAssertEqual(f2, [])
    }

    func testReplyListsItsAttachmentsUnderTheText() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("uploads-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let token = try await pair()
        func reply(_ text: String, _ ids: [String]?) async throws -> (Int, String) {
            let (s, d) = try await request("POST", "/v1/chats/local_1/reply", token: token, body: ReplyBody(text: text, attachments: ids))
            return (s, (try? WireCoder.decoder.decode(WireError.self, from: d))?.error ?? "")
        }
        func sent() -> String? {
            guard case .reply(let c, let t)? = handler.commands.last, c == "local_1" else { return nil }
            return t
        }
        // A Mac without uploads refuses them rather than send the text alone.
        let (off, why) = try await reply("look", ["0123456789abcdef01234567"])
        XCTAssertEqual(off, 400)
        XCTAssertTrue(why.contains("can't take attachments"), why)

        let store = UploadStore(root: root)
        server.uploads = store
        let a = try store.save(Data("a".utf8), filename: "shot.jpg")
        let (ok, _) = try await reply("What's wrong here?", [a.id])
        XCTAssertEqual(ok, 202)
        XCTAssertEqual(sent(), "What's wrong here?\n\n\(NewChatAttachments.heading)\n- \(a.url.path)")

        // Files alone are a message; nothing at all is not.
        let (only, _) = try await reply("  ", [a.id])
        XCTAssertEqual(only, 202)
        XCTAssertEqual(sent(), "\(NewChatAttachments.heading)\n- \(a.url.path)")
        let count = handler.commands.count
        let (empty, _) = try await reply(" ", [])
        XCTAssertEqual(empty, 400)
        let (gone, goneWhy) = try await reply("hi", ["0123456789abcdef01234567"])
        XCTAssertEqual(gone, 400)
        XCTAssertTrue(goneWhy.contains("no longer on the Mac"), goneWhy)
        XCTAssertEqual(handler.commands.count, count)

        // Older phones: the text as sent.
        let (plain, _) = try await reply("hi", nil)
        XCTAssertEqual(plain, 202)
        XCTAssertEqual(sent(), "hi")
    }

    func testSystemRoutesAndCommands() async throws {
        let token = try await pair()
        let (none, _) = try await request("GET", "/v1/system", token: token)
        XCTAssertEqual(none, 503)
        handler.health = Self.health()
        let (ok, data) = try await request("GET", "/v1/system", token: token)
        XCTAssertEqual(ok, 200)
        XCTAssertEqual(try WireCoder.decoder.decode(SystemHealth.self, from: data).history.count, 3)

        let cases: [(String, Encodable, String)] = [
            ("/v1/system/apps/quit", QuitAppBody(appId: "/Applications/Docker.app"), "quit-app"),
            ("/v1/system/processes/kill", KillBody(pid: 4411), "kill"),
            ("/v1/system/claude/close-idle", PlainCommand(), "close-idle-claude"),
            ("/v1/system/disk/clean", CleanBody(targets: ["npm"]), "clean-disk"),
            ("/v1/system/auto", AutoActBody(enabled: true), "auto-act"),
        ]
        for (path, body, name) in cases {
            let (s, _) = try await request("POST", path, token: token, body: body)
            XCTAssertEqual(s, 202, path)
            XCTAssertEqual(handler.performed.last, name)
        }
        let (empty, _) = try await request("POST", "/v1/system/disk/clean", token: token, body: CleanBody(targets: []))
        XCTAssertEqual(empty, 400)
    }

    func testWatchSystemStreamsReadings() async throws {
        let token = try await pair()
        handler.health = Self.health()
        var r = URLRequest(url: URL(string: "ws://127.0.0.1:\(port)/v1/stream")!)
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let ws = URLSession.shared.webSocketTask(with: r)
        ws.resume()
        func next() async throws -> WSServerMessage {
            guard case .string(let s) = try await ws.receive() else { throw URLError(.badServerResponse) }
            return try WireCoder.decoder.decode(WSServerMessage.self, from: Data(s.utf8))
        }
        func send(_ k: WSClientMessage.Kind) async throws {
            try await ws.send(.string(String(decoding: try WireCoder.encoder.encode(WSClientMessage(type: k)), as: UTF8.self)))
        }
        guard case .snapshot = try await next() else { return XCTFail("snapshot first") }

        server.publish(system: Self.health())          // nobody watching yet: not sent
        try await send(.watchSystem)
        guard case .system(let full) = try await next() else { return XCTFail("full reading on watch") }
        XCTAssertEqual(full.history.count, 3)
        server.publish(system: Self.health(history: 5))
        guard case .system(let one) = try await next() else { return XCTFail("streamed reading") }
        XCTAssertEqual(one.history.count, 1)

        try await send(.unwatchSystem)
        try await send(.ping)   // the pong proves the server handled the unwatch before we publish
        guard case .pong = try await next() else { return XCTFail("pong") }
        server.publish(system: Self.health())
        try await send(.ping)
        guard case .pong = try await next() else { return XCTFail("no reading after unwatch, just the pong") }
        ws.cancel()
    }
}
