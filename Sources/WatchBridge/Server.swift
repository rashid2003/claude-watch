import Foundation
import Network
import WatchProtocol

/// Something the phone asked the Mac to do.
public enum BridgeCommand: Sendable {
    case reply(chatId: String, text: String)
    case cancelReply(id: String)
    case sendNow(id: String)
    case answer(chatId: String, promptId: String, decision: PromptDecision, answers: [String: String]? = nil)
    case stop(chatId: String)
    /// `openWindow` (terminal target): a new terminal window running `claude`, not a background run.
    /// `files`: the attachments' paths (already listed in `prompt`), so terminal runs can be let read their folders.
    case newChat(profileId: String, cwd: String, prompt: String, trust: Bool, target: NewChatTarget, openWindow: Bool = false,
                 files: [String] = [], model: ModelChoice? = nil)
    case retry(itemId: String)
    case cancelRetry(itemId: String)
    case setMode(profileId: String, mode: RetryMode)
    case move(sessionId: String, toLocationId: String)
    case undoMove(id: String)
    case cancelMove(id: String)
    case restartMoves
    case quitApp(appId: String)
    case killProcess(pid: Int32)
    case closeIdleClaude
    case cleanDisk(targets: [String])
    case setAutoAct(enabled: Bool)
    case setAccountHidden(key: String, hidden: Bool)
    /// Copy a limited chat to another account (nil: the Mac picks) and continue it there.
    case continueElsewhere(chatId: String, toProfileId: String?, text: String)
    /// Send "continue" at `at`, or when the chat's limit resets (nil).
    case scheduleContinue(chatId: String, at: Date?)
    case cancelScheduledContinue(chatId: String)
    /// Bring the chat up where it runs on the Mac: its terminal (a new one if none is open) or its Claude window.
    case openOnMac(chatId: String)
    /// End the `claude` in the chat's terminal and continue it as a background run with `text` (nil: only end it).
    /// The fallback when keys can't reach the terminal (locked or sleeping Mac, no Accessibility, closed window).
    case takeOver(chatId: String, text: String?)
    /// Open a new terminal window in `cwd` and type `command` (only when the Mac's Settings allow it).
    case runCommand(cwd: String, command: String)
    /// Rename / archive / unarchive / delete / end / remove a chat, the way its agent supports (`ChatActions`).
    case manageChat(chatId: String, action: ChatAction, title: String?)
    /// The buddy's character, picked on the phone (`BuddyStyle` raw value).
    case setBuddy(style: String)
    /// Run the chat on another model and / or effort from its next message on.
    case setModel(chatId: String, choice: ModelChoice)
    /// Restart the Claude window a waiting chat change (`ChatEdit`) is for, so it runs now.
    case restartEdit(id: String)
    /// Drop a waiting chat change.
    case cancelEdit(id: String)

    public var name: String {
        switch self {
        case .reply: "reply"
        case .cancelReply: "cancel-reply"
        case .sendNow: "send-now"
        case .answer: "prompt"
        case .stop: "stop"
        case .newChat: "new-chat"
        case .retry: "retry"
        case .cancelRetry: "cancel-retry"
        case .setMode: "mode"
        case .move: "move"
        case .undoMove: "undo-move"
        case .cancelMove: "cancel-move"
        case .restartMoves: "restart-windows"
        case .quitApp: "quit-app"
        case .killProcess: "kill"
        case .closeIdleClaude: "close-idle-claude"
        case .cleanDisk: "clean-disk"
        case .setAutoAct: "auto-act"
        case .setAccountHidden(_, let hidden): hidden ? "hide-account" : "show-account"
        case .continueElsewhere: "continue-elsewhere"
        case .scheduleContinue: "schedule-continue"
        case .cancelScheduledContinue: "schedule-cancel"
        case .openOnMac: "open"
        case .takeOver: "take-over"
        case .runCommand: "run-command"
        case .manageChat(_, let action, _): "chat-" + action.rawValue
        case .setModel: "set-model"
        case .setBuddy: "set-buddy"
        case .restartEdit: "restart-edit"
        case .cancelEdit: "cancel-edit"
        }
    }

    public var target: String? {
        switch self {
        // A line typed into a terminal session (`CommandRuns` ids) is a command run on the Mac: kept like `runCommand`.
        case .reply(let c, let text) where c.hasPrefix("cmd-"): c + " $ " + String(text.prefix(500))
        case .reply(let c, _), .answer(let c, _, _, _), .stop(let c): c
        case .continueElsewhere(let c, _, _), .scheduleContinue(let c, _), .cancelScheduledContinue(let c), .openOnMac(let c),
             .takeOver(let c, _): c
        case .newChat(let p, _, _, _, _, _, _, _), .setMode(let p, _): p
        case .retry(let i), .cancelRetry(let i), .cancelReply(let i), .sendNow(let i): i
        case .move(let s, _): s
        case .undoMove(let i), .cancelMove(let i): i
        case .restartMoves, .closeIdleClaude: nil
        case .quitApp(let a): a
        case .killProcess(let pid): "\(pid)"
        case .cleanDisk(let t): t.joined(separator: ",")
        case .setAutoAct(let on): on ? "on" : "off"
        case .setAccountHidden(let key, _): key
        // The audit log keeps what was run, and where.
        case .runCommand(let cwd, let command): cwd + " $ " + String(command.prefix(500))
        case .manageChat(let c, _, let title): title.map { c + " → " + String($0.prefix(200)) } ?? c
        case .setBuddy(let s): s
        case .setModel(let c, let choice): c + " → " + choice.label
        case .restartEdit(let i), .cancelEdit(let i): i
        }
    }
}

/// The header `claude-watch hook-event` puts its token in (WatchCore's `HookForwarder.tokenHeader`).
public enum HookHeader {
    public static let token = "x-claude-watch-hook"
}

/// A live feed of one chat's messages (ChatFeed on the Mac).
public protocol MessageSource: AnyObject {
    func poll() -> [ChatMessage]
    /// What the chat is doing as of the last poll; nil if the source doesn't follow it.
    var liveWork: LiveWork? { get }
}

public extension MessageSource {
    var liveWork: LiveWork? { nil }
}

/// What the bridge needs from the app. Called on the bridge's queue; implementations must be thread-safe
/// and must not block for long except in `perform`, which should hand work off and call `done` later.
public protocol BridgeHandler: AnyObject {
    func snapshot() -> Snapshot?
    func status(for device: Device) -> BridgeStatus
    /// Older phones: `before` is an index into the whole chat.
    func messages(chatId: String, before: Int?, limit: Int) -> MessagesPage?
    /// The page before `cursor` (a `MessagesPage.cursor`; nil = the newest), with its own `cursor`.
    func messages(chatId: String, cursor: String?, limit: Int) -> MessagesPage?
    /// A feed for a chat plus the messages it has so far (older phones, which page by index).
    func subscribe(chatId: String) -> (source: MessageSource, initial: [ChatMessage])?
    /// A feed for a chat plus its newest `limit` messages, paged by cursor.
    func subscribe(chatId: String, limit: Int) -> (source: MessageSource, page: MessagesPage)?
    /// A page of one sub-agent's transcript (read-only). `agent`: the sub-agent's id or the chat's Agent tool_use id.
    func agentMessages(chatId: String, agent: String, cursor: String?, limit: Int) -> Result<MessagesPage, PageRefusal>
    /// A file or folder of the Mac that a chat names (`path` as written there; `base`: the folder of the file it was
    /// tapped in). Called off the bridge's queue: it may read a large file.
    func file(chatId: String, path: String, base: String?) -> Result<ServedFile, PageRefusal>
    func folders(profileId: String) -> [FolderSuggestion]
    /// Whether a folder exists and Claude Code trusts it; nil when the handler can't tell.
    func checkFolder(_ path: String) -> FolderCheck?
    func usage(profileId: String) -> [UsageSample]
    /// The newest resource reading with its full history; nil before the first one.
    func systemHealth() -> SystemHealth?
    /// Refuse a command up front: (HTTP status, message), or nil to accept it.
    func check(_ command: BridgeCommand) -> (Int, String)?
    func perform(_ command: BridgeCommand, device: Device, done: @escaping (JobStatus, String?) -> Void)
    /// The phone's unsent text for a chat (empty clears it). False when the chat is unknown.
    func setDraft(chatId: String, text: String, device: Device) -> Bool
}

/// Why a page can't be read: an HTTP status and a sentence the phone shows (what happened, why, what to do).
public struct PageRefusal: Error, Equatable, Sendable {
    public var status: Int
    public var message: String
    public init(_ status: Int, _ message: String) { self.status = status; self.message = message }
}

/// What `GET /v1/chats/<chat>/file` answers with.
public enum ServedFile: Sendable {
    case file(path: String, data: Data)
    case folder(FolderListing)
}

extension BridgeHandler {
    public func file(chatId: String, path: String, base: String?) -> Result<ServedFile, PageRefusal> {
        .failure(PageRefusal(404, "Not found"))
    }

    public func agentMessages(chatId: String, agent: String, cursor: String?, limit: Int) -> Result<MessagesPage, PageRefusal> {
        .failure(PageRefusal(404, "This Mac can't show sub-agents. Update Session Watch on the Mac."))
    }

    public func setDraft(chatId: String, text: String, device: Device) -> Bool { false }
    public func checkFolder(_ path: String) -> FolderCheck? { nil }

    /// Index paging dressed as cursors, for handlers that only page by index.
    public func messages(chatId: String, cursor: String?, limit: Int) -> MessagesPage? {
        if let cursor, Int(cursor) == nil { return MessagesPage(messages: [], before: nil) }
        return messages(chatId: chatId, before: cursor.flatMap(Int.init), limit: limit)
            .map { MessagesPage(messages: $0.messages, before: nil, cursor: $0.before.map(String.init)) }
    }

    public func subscribe(chatId: String, limit: Int) -> (source: MessageSource, page: MessagesPage)? {
        guard let sub = subscribe(chatId: chatId) else { return nil }
        let start = max(0, sub.initial.count - limit)
        return (sub.source, MessagesPage(messages: Array(sub.initial[start...]), before: nil,
                                         cursor: start > 0 ? String(start) : nil))
    }
}

public final class BridgeServer: @unchecked Sendable {
    public let port: UInt16
    public let devices: DeviceStore
    public let pairing = PairingGate()
    public let jobs = JobBook()
    public let audit: AuditLog
    public let macName: String
    /// This Mac's stable id (`MacIdentity`), told to phones when they pair and in the status.
    public var macId: String?
    public weak var handler: BridgeHandler?
    /// Called when a phone pairs or a device record changes (push token, preferences, removal).
    public var onDevicesChanged: (() -> Void)?
    /// Addresses currently listened on.
    public private(set) var boundHosts: [String] = []
    public private(set) var lastError: String?
    /// Extra check for non-loopback peers (the Tailscale owner check); nil admits every tailnet address.
    public var peerCheck: ((String) -> Bool)?
    /// The secret `claude-watch hook-event` sends (`HookForwarder.tokenHeader`); nil turns `/v1/hook` off.
    public var hookToken: String?
    /// A Claude Code lifecycle hook's JSON, posted to `/v1/hook` from this Mac. Called on the bridge's queue; must
    /// return at once (the hook waits for the answer).
    public var onHook: ((Data) -> Void)?
    /// Where `POST /v1/uploads` keeps files for new chats; nil turns attachments off (the route answers 404).
    public var uploads: UploadStore?

    private let hosts: () -> [String]
    private let queue = DispatchQueue(label: "claude-watch.bridge")
    private var listeners: [String: NWListener] = [:]
    private var conns: [ObjectIdentifier: Conn] = [:]
    private var timers: [DispatchSourceTimer] = []
    /// What the last full snapshot sent to `/v1/stream` phones held (ignoring `at`), and its JSON.
    private var lastSnapshotKey: LiveEntities?
    private var lastSnapshotData: Data?
    static let initialBatch = 200
    /// Wire protocol 5 (`/v1/live`): deltas, resume ring, commands over the socket. Used on `queue` only.
    public let hub = LiveHub()
    /// Set while a socket command is routed: sends its ack before the command runs.
    private var beforeRun: ((Job) -> Void)?

    public init(port: UInt16, devices: DeviceStore, audit: AuditLog, macName: String,
                handler: BridgeHandler?, hosts: @escaping () -> [String]) {
        self.port = port; self.devices = devices; self.audit = audit; self.macName = macName
        self.handler = handler; self.hosts = hosts
        jobs.onChange = { [weak self] job, deviceId in
            self?.queue.async {
                self?.send(.job(job), toDevice: deviceId)
                self?.hub.update(job: job)
            }
        }
        hub.onFrame = { [weak self] f in self?.sendLive(f) }
        hub.schedule = { [weak self] delay in
            guard let self else { return }
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in self?.hub.flush() }
        }
    }

    // MARK: Lifecycle

    public func start() {
        queue.async { [self] in
            rebind()
            let rebindTimer = DispatchSource.makeTimerSource(queue: queue)
            rebindTimer.schedule(deadline: .now() + 60, repeating: 60)
            rebindTimer.setEventHandler { [weak self] in self?.rebind() }
            let feedTimer = DispatchSource.makeTimerSource(queue: queue)
            feedTimer.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(200))
            feedTimer.setEventHandler { [weak self] in self?.pollFeeds() }
            let pingTimer = DispatchSource.makeTimerSource(queue: queue)
            pingTimer.schedule(deadline: .now() + 20, repeating: 20)
            pingTimer.setEventHandler { [weak self] in self?.pingAll() }
            timers = [rebindTimer, feedTimer, pingTimer]
            timers.forEach { $0.resume() }
        }
    }

    public func stop() {
        queue.sync {
            timers.forEach { $0.cancel() }
            timers = []
            listeners.values.forEach { $0.cancel() }
            listeners = [:]
            conns.values.forEach { $0.c.cancel() }
            conns = [:]
            boundHosts = []
        }
    }

    /// Listens on exactly the wanted addresses; called at start and every minute (Tailscale can come and go).
    private func rebind() {
        let want = Set(hosts())
        for (h, l) in listeners where !want.contains(h) { l.cancel(); listeners[h] = nil }
        for h in want where listeners[h] == nil {
            do {
                let params = NWParameters.tcp
                params.allowLocalEndpointReuse = true
                params.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(h), port: NWEndpoint.Port(rawValue: port)!)
                let l = try NWListener(using: params)
                l.newConnectionHandler = { [weak self] c in self?.accept(c) }
                l.stateUpdateHandler = { [weak self] st in
                    if case .failed(let e) = st {
                        self?.queue.async { [weak self] in
                            self?.lastError = "Can't listen on \(h):\(self?.port ?? 0): \(e)"
                            guard let self else { return }
                            self.listeners[h]?.cancel(); self.listeners[h] = nil
                            self.boundHosts = self.listeners.keys.sorted()
                        }
                    }
                }
                l.start(queue: queue)
                listeners[h] = l
            } catch {
                lastError = "Can't listen on \(h):\(port): \(error)"
            }
        }
        boundHosts = listeners.keys.sorted()
    }

    // MARK: Publishing

    /// Sends the snapshot to every connected phone when it changed.
    public func publish(snapshot: Snapshot) {
        queue.async { [self] in
            // Live phones get the delta (or nothing, when only `at` moved); with none connected the hub only keeps the
            // snapshot, and the next hello turns everything since into one frame.
            hub.update(snapshot: snapshot)
            guard conns.values.contains(where: { $0.isSocket && $0.live == nil }) else {
                // No `/v1/stream` phone: skip encoding the whole snapshot (every poll); one that connects gets a fresh one.
                lastSnapshotKey = nil
                lastSnapshotData = nil
                return
            }
            // Older phones: the whole snapshot when anything but `at` changed (compared as entities: no encoding).
            var key = hub.rebuild()
            key.meta.at = .distantPast
            key.jobs = [:]
            guard key != lastSnapshotKey, let data = try? WireCoder.encoder.encode(WSServerMessage.snapshot(snapshot)) else { return }
            lastSnapshotKey = key
            lastSnapshotData = data
            for c in conns.values where c.isSocket && c.live == nil { c.sendText(data) }
        }
    }

    /// The live epoch and seq at which everything published so far is out (pending changes are flushed first, so a
    /// prompt just published is at or before this seq). Calls back on the server's queue.
    public func liveMark(_ done: @escaping @Sendable (_ epoch: String, _ seq: UInt64) -> Void) {
        queue.async { [self] in
            hub.flush()
            done(hub.epoch, hub.head)
        }
    }

    /// Sends the newest resource reading (newest history point only) to phones watching it.
    public func publish(system h: SystemHealth) {
        queue.async { [self] in
            let watching = conns.values.filter { $0.isSocket && $0.watchingSystem }
            guard !watching.isEmpty else { return }
            let latest = h.latestOnly
            if watching.contains(where: { $0.live == nil }), let data = try? WireCoder.encoder.encode(WSServerMessage.system(latest)) {
                for c in watching where c.live == nil { c.sendText(data) }
            }
            if watching.contains(where: { $0.live != nil }), let m = LiveHub.message(.system(latest), compress: false) {
                for c in watching where c.live != nil { c.send(m) }
            }
        }
    }

    /// Some phone has a live connection right now.
    public var hasSocketClients: Bool { queue.sync { conns.values.contains { $0.isSocket } } }

    /// Chats some connected phone is subscribed to right now.
    public var watchedChats: Set<String> {
        queue.sync { Set(conns.values.compactMap { $0.isSocket ? $0.feed?.0 : nil }) }
    }

    /// Forgets a device and drops its connections.
    public func revoke(deviceId: String, by who: String = "mac") {
        let name = devices.all.first { $0.id == deviceId }?.name ?? deviceId
        devices.remove(id: deviceId)
        audit.append(device: name, command: "revoke", target: deviceId, result: "by \(who)")
        queue.async { [self] in
            for c in conns.values where c.device?.id == deviceId { c.close() }
        }
        onDevicesChanged?()
    }

    private func send(_ m: WSServerMessage, toDevice id: String) {
        guard conns.values.contains(where: { $0.isSocket && $0.live == nil && $0.device?.id == id }),
              let data = try? WireCoder.encoder.encode(m) else { return }
        for c in conns.values where c.isSocket && c.live == nil && c.device?.id == id { c.sendText(data) }
    }

    /// A state frame to every live phone past its hello, in the encoding it asked for (made once per variant).
    private func sendLive(_ f: LiveHub.Frame) {
        for c in conns.values {
            guard let l = c.live, l.ready else { continue }
            c.send(f.message(patch: l.patch, compress: l.compress))
        }
    }

    private func sendLive(_ frame: LiveFrame, to c: Conn) {
        guard let m = LiveHub.message(frame, compress: c.live?.compress ?? false) else { return }
        c.send(m)
    }

    /// A transcript changed on disk (file events): read the open chats' feeds now instead of at the next 1 s tick.
    public func pokeFeeds() { queue.async { [weak self] in self?.pollFeeds() } }

    private func pollFeeds() {
        for c in conns.values where c.isSocket {
            guard let (chatId, feed) = c.feed else { continue }
            let new = feed.poll()
            if !new.isEmpty {
                if c.live != nil {
                    sendLive(.msgs(LiveMessages(chatId: chatId, messages: new)), to: c)
                } else if let data = try? WireCoder.encoder.encode(
                    WSServerMessage.messages(chatId: chatId, messages: new, reset: false, before: nil, cursor: nil)) {
                    c.sendText(data)
                }
            }
            sendWork(c, chatId, feed)
        }
    }

    /// The chat's live work, when it changed since the last one sent on this connection.
    private func sendWork(_ c: Conn, _ chatId: String, _ feed: MessageSource) {
        guard let w = feed.liveWork, w != c.sentWork else { return }
        c.sentWork = w
        if c.live != nil { return sendLive(.work(chatId: chatId, work: w), to: c) }
        guard let data = try? WireCoder.encoder.encode(WSServerMessage.work(chatId: chatId, work: w)) else { return }
        c.sendText(data)
    }

    private func pingAll() {
        for c in conns.values where c.isSocket { c.send(WebSocket.encode(.ping, Data())) }
    }

    // MARK: Connections

    /// A `/v1/live` socket's state: what its hello asked for.
    final class LiveSession {
        var hello: LiveHello?
        var patch = true
        var compress = false
        /// Past its hello's snap / resume: state frames go to it as they are made.
        var ready = false
    }

    final class Conn {
        let c: NWConnection
        var buf = Data()
        var isSocket = false
        var device: Device?
        var feed: (String, MessageSource)?
        var sentWork: LiveWork?
        var watchingSystem = false
        /// The peer's address ("127.0.0.1" for loopback and relay streams).
        var peer = ""
        /// Set on a `/v1/live` socket (wire protocol 5).
        var live: LiveSession?
        weak var server: BridgeServer?

        init(_ c: NWConnection) { self.c = c }

        func send(_ d: Data) { c.send(content: d, completion: .contentProcessed { _ in }) }
        func sendText(_ d: Data) { send(WebSocket.encode(.text, d)) }
        func respond(_ r: HTTPResponse) { send(r.serialize()) }
        func close() {
            if isSocket { send(WebSocket.encode(.close, Data([0x03, 0xE8]))) }
            c.send(content: nil, isComplete: true, completion: .contentProcessed { [c] _ in c.cancel() })
        }
    }

    private func accept(_ c: NWConnection) {
        guard case .hostPort(let host, _) = c.endpoint, PeerFilter.allowed("\(host)") else {
            c.cancel()
            return
        }
        let h = "\(host)"
        guard let check = peerCheck, !PeerFilter.isLoopback(h) else { return admit(c) }
        // `tailscale whois` takes a moment; don't hold up the server queue for it.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let ok = check(h)
            self?.queue.async { if ok { self?.admit(c) } else { c.cancel() } }
        }
    }

    private func admit(_ c: NWConnection) {
        let conn = Conn(c)
        conn.server = self
        if case .hostPort(let host, _) = c.endpoint { conn.peer = "\(host)" }
        conns[ObjectIdentifier(conn)] = conn
        c.stateUpdateHandler = { [weak self, weak conn] st in
            switch st {
            case .failed, .cancelled: if let conn { self?.drop(conn) }
            default: break
            }
        }
        c.start(queue: queue)
        receive(conn)
    }

    private func receive(_ conn: Conn) {
        conn.c.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self, weak conn] data, _, done, err in
            guard let self, let conn else { return }
            if let data { conn.buf.append(data) }
            self.drain(conn)
            if done || err != nil { conn.c.cancel(); self.drop(conn); return }
            self.receive(conn)
        }
    }

    private func drop(_ conn: Conn) {
        conns[ObjectIdentifier(conn)] = nil
        hub.active = conns.values.contains { $0.live != nil }
    }

    private func drain(_ conn: Conn) {
        while !conn.buf.isEmpty {
            if conn.isSocket {
                let frame: (op: WebSocket.Opcode, payload: Data, consumed: Int)?
                do { frame = try WebSocket.decode(conn.buf) } catch { conn.close(); return }
                guard let f = frame else { return }
                conn.buf.removeFirst(f.consumed)
                onFrame(conn, f.op, f.payload)
            } else {
                let parsed: (HTTPRequest, consumed: Int)?
                do { parsed = try HTTPParser.parse(conn.buf, bodyLimit: bodyLimit) } catch {
                    conn.respond(.error(413, "Request too large")); conn.close(); return
                }
                guard let (req, n) = parsed else { return }
                conn.buf.removeFirst(n)
                handle(req, on: conn)
            }
        }
    }

    private func onFrame(_ conn: Conn, _ op: WebSocket.Opcode, _ payload: Data) {
        if conn.live != nil { return onLiveFrame(conn, op, payload) }
        switch op {
        case .ping: conn.send(WebSocket.encode(.pong, payload))
        case .close: conn.close()
        case .text:
            guard let m = try? WireCoder.decoder.decode(WSClientMessage.self, from: payload) else { return }
            switch m.type {
            case .ping:
                if let id = conn.device?.id { devices.touch(id) }   // tells the Live Activity driver the app is open
                if let d = try? WireCoder.encoder.encode(WSServerMessage.pong) { conn.sendText(d) }
            case .unsubscribe: conn.feed = nil; conn.sentWork = nil
            case .unwatchSystem: conn.watchingSystem = false
            case .watchSystem:
                conn.watchingSystem = true
                if let h = handler?.systemHealth(), let d = try? WireCoder.encoder.encode(WSServerMessage.system(h)) { conn.sendText(d) }
            case .subscribe:
                guard let id = m.chatId, let first = subscribe(conn, chatId: id, cursors: m.cursors == true) else { return }
                if let d = try? WireCoder.encoder.encode(WSServerMessage.messages(chatId: id, messages: first.messages, reset: true,
                                                                                    before: first.before, cursor: first.cursor)) {
                    conn.sendText(d)
                }
                sendWork(conn, id, conn.feed!.1)
            }
        default: break
        }
    }

    /// Opens a chat's feed on the connection and returns its first page (nil: no such chat, feed closed).
    private func subscribe(_ conn: Conn, chatId id: String, cursors: Bool) -> LiveMessages? {
        conn.sentWork = nil
        let source: MessageSource, page: LiveMessages
        if cursors {
            // Only the end of the transcript is read; older pages come by cursor.
            guard let sub = handler?.subscribe(chatId: id, limit: Self.initialBatch) else { conn.feed = nil; return nil }
            source = sub.source
            page = LiveMessages(chatId: id, messages: sub.page.messages, reset: true, cursor: sub.page.cursor)
        } else {
            guard let sub = handler?.subscribe(chatId: id) else { conn.feed = nil; return nil }
            source = sub.source
            let start = max(0, sub.initial.count - Self.initialBatch)
            page = LiveMessages(chatId: id, messages: Array(sub.initial[start...]), reset: true, before: start > 0 ? start : nil)
        }
        conn.feed = (id, source)
        return page
    }

    // MARK: Live (wire protocol 5)

    private func upgradeLive(_ req: HTTPRequest, _ conn: Conn) {
        guard req.headers["upgrade"]?.lowercased() == "websocket", let key = req.headers["sec-websocket-key"] else {
            return conn.respond(.error(400, "Expected a WebSocket upgrade"))
        }
        conn.respond(HTTPResponse(status: 101, headers: ["Upgrade": "websocket", "Connection": "Upgrade",
                                                         "Sec-WebSocket-Accept": WebSocket.acceptKey(for: key)]))
        conn.isSocket = true
        conn.live = LiveSession()
        hub.active = true
        // Nothing is sent before the phone's hello: it says where to resume from and what encodings it takes.
    }

    private func onLiveFrame(_ conn: Conn, _ op: WebSocket.Opcode, _ payload: Data) {
        let frame: LiveFrame
        switch op {
        case .ping: return conn.send(WebSocket.encode(.pong, payload))
        case .close: return conn.close()
        case .text: guard let f = try? LiveCodec.decode(json: payload) else { return }; frame = f
        case .binary: guard let f = try? LiveCodec.decode(binary: payload) else { return }; frame = f
        default: return
        }
        guard let live = conn.live else { return }
        switch frame {
        case .hello(let h):
            live.hello = h
            live.patch = h.has(LiveCaps.patch)
            live.compress = h.has(LiveCaps.zlib)
            if let id = conn.device?.id { devices.touch(id) }
            answerResume(conn, seq: h.seq, epoch: h.epoch)
            if let chat = h.sub { openFeed(conn, chat, cursors: true) }
        case .resync(let r):
            answerResume(conn, seq: r.from, epoch: r.epoch)
        case .hb:
            if let id = conn.device?.id { devices.touch(id) }   // tells the Live Activity driver the app is open
            sendLive(.hb(s: hub.head), to: conn)
        case .cmd(let c):
            runCommand(conn, c)
        case .sub(let chat, let cursors):
            openFeed(conn, chat, cursors: cursors ?? true)
        case .unsub:
            conn.feed = nil; conn.sentWork = nil
        case .watchSystem:
            conn.watchingSystem = true
            if let h = handler?.systemHealth() { sendLive(.system(h), to: conn) }
        case .unwatchSystem:
            conn.watchingSystem = false
        default:
            break   // Mac → phone frames, or ones this build doesn't know
        }
    }

    private func openFeed(_ conn: Conn, _ chat: String, cursors: Bool) {
        guard let first = subscribe(conn, chatId: chat, cursors: cursors), let feed = conn.feed else { return }
        sendLive(.msgs(first), to: conn)
        sendWork(conn, chat, feed.1)
    }

    /// Rule 4.4.2: the frames the phone misses after a `resume`, when the ring has them; else a `snap` at the head.
    /// Everything changed so far is flushed first, so the phone starts from the newest state.
    private func answerResume(_ conn: Conn, seq: UInt64?, epoch: String?) {
        guard let live = conn.live else { return }
        live.ready = false
        hub.flush()
        if let seq, let frames = hub.frames(after: seq, epoch: epoch) {
            sendLive(.resume(LiveResume(epoch: hub.epoch, from: seq + 1, to: hub.head)), to: conn)
            for f in frames { conn.send(f.message(patch: live.patch, compress: live.compress)) }
        } else {
            conn.send(hub.snapMessage(compress: live.compress))
        }
        live.ready = true
    }

    /// A command over the socket: the same method, path and body as the REST call, through the same routing. The
    /// `cid` becomes the body's `requestId`, so a resend is idempotent (same job). The ack goes out before the
    /// command runs: accepted (or the current status of a repeat), or refused with the reason.
    private func runCommand(_ conn: Conn, _ c: LiveCommand) {
        func ack(_ a: LiveAck) { sendLive(.ack(a), to: conn) }
        guard let device = conn.device else { return ack(LiveAck(cid: c.cid, st: .failed, reason: "Not paired")) }
        // `p` is the percent-encoded path REST uses (a query, if any, read the same way as an HTTP request's).
        var path = c.p, query: [String: String] = [:]
        if let q = path.firstIndex(of: "?") {
            for item in URLComponents(string: "x:/?" + path[path.index(after: q)...])?.queryItems ?? [] { query[item.name] = item.value ?? "" }
            path = String(path[..<q])
        }
        var parts = path.split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }
        if parts.first == "v1" { parts.removeFirst() }
        var body = (try? c.bodyData()) ?? Data("{}".utf8)
        if var obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] {
            obj["requestId"] = c.cid
            if let d = try? JSONSerialization.data(withJSONObject: obj) { body = d }
        }
        let req = HTTPRequest(method: c.m.uppercased(), path: path, query: query,
                              headers: [:], body: body)
        var acked = false
        beforeRun = { job in acked = true; ack(LiveAck(job)) }
        let resp = route(req, parts, device)
        beforeRun = nil
        guard !acked else { return }
        if resp.status == 202, let a = try? WireCoder.decoder.decode(Accepted.self, from: resp.body) {
            ack(LiveAck(a.job))   // a repeat: its job as it stands (done, running, …)
        } else if (200..<300).contains(resp.status) {
            ack(LiveAck(cid: c.cid, st: .done))
        } else {
            let why = (try? WireCoder.decoder.decode(WireError.self, from: resp.body))?.error ?? "Refused (\(resp.status))"
            ack(LiveAck(cid: c.cid, st: .failed, reason: why))
        }
    }

    struct Refusal: Error, Equatable { var status: Int; var message: String }

    /// A new chat's attachment ids as the files' paths, or why they can't be used: this Mac keeps no uploads, too
    /// many, or one is gone (unknown, expired).
    static func attachmentPaths(_ ids: [String], _ uploads: UploadStore?) -> Result<[String], Refusal> {
        guard let uploads else { return .failure(Refusal(status: 400, message: "This Mac can't take attachments. Update Session Watch on the Mac.")) }
        guard ids.count <= NewChatAttachments.maxCount else {
            return .failure(Refusal(status: 400, message: "Attach up to \(NewChatAttachments.maxCount) files"))
        }
        return uploads.files(ids).map { $0.map(\.path) }.mapError { _ in
            Refusal(status: 400, message: "An attached file is no longer on the Mac (they're kept for 7 days). Attach it again.")
        }
    }

    /// The entities a command's effect shows up in (its frame names the command in `c`).
    static func effects(of cmd: BridgeCommand) -> [LiveRef] {
        switch cmd {
        case .answer(_, let promptId, _, _): [LiveRef(.prompt, promptId)]
        case .cancelReply(let id), .sendNow(let id): [LiveRef(.reply, id)]
        default: []
        }
    }

    // MARK: HTTP

    /// Uploads may carry up to the store's cap, once the request shows a paired device's token; the rest stay at 1 MB.
    private func bodyLimit(_ method: String, _ path: String, _ headers: [String: String]) -> Int {
        guard method == "POST", path == "/v1/uploads", let uploads else { return HTTPParser.maxSize }
        guard let a = headers["authorization"], a.lowercased().hasPrefix("bearer "),
              devices.authenticate(String(a.dropFirst(7)).trimmingCharacters(in: .whitespaces)) != nil else { return HTTPParser.maxSize }
        return max(HTTPParser.maxSize, uploads.maxBytes)
    }

    /// `POST /v1/uploads`: the raw bytes of one file, its name in `NewChatAttachments.Header.filename`. 201 with
    /// its id. Not a job: nothing runs until a new chat names the id.
    private func upload(_ req: HTTPRequest, _ device: Device) -> HTTPResponse {
        guard let uploads else { return .error(404, "Not found") }
        guard let raw = req.headers[NewChatAttachments.Header.filename.lowercased()] else {
            return .error(400, "Name the file (\(NewChatAttachments.Header.filename))")
        }
        do {
            let s = try uploads.save(req.body, filename: raw.removingPercentEncoding ?? raw, contentType: req.headers["content-type"])
            audit.append(device: device.name, command: "upload", target: "\(s.name) (\(s.size) bytes)", result: "done")
            return .json(UploadResponse(id: s.id, name: s.name, size: s.size), status: 201)
        } catch UploadStore.UploadError.empty {
            return .error(400, "The file is empty")
        } catch UploadStore.UploadError.tooLarge(let max) {
            return .error(413, "Files can be up to \(max >> 20) MB")
        } catch {
            return .error(500, "Couldn't keep the file on the Mac: \(error)")
        }
    }

    private func handle(_ req: HTTPRequest, on conn: Conn) {
        let p = req.parts
        if req.method == "POST", p == ["pair"] { return conn.respond(pair(req)) }
        if req.method == "POST", p == ["v1", "hook"] { return conn.respond(hook(req, conn)) }
        guard let device = devices.authenticate(req.bearer) else { return conn.respond(.error(401, "Not paired")) }
        devices.touch(device.id)
        if let info = ClientInfo(headers: req.headers), devices.noteClient(device.id, info) { onDevicesChanged?() }
        conn.device = device

        if req.method == "GET", p == ["v1", "stream"] { return upgrade(req, conn) }
        if req.method == "GET", p == ["v1", "live"] { return upgradeLive(req, conn) }
        guard p.first == "v1" else { return conn.respond(.error(404, "Not found")) }
        if req.method == "GET", p.count == 4, p[1] == "chats", p[3] == "file" { return serveFile(req, chatId: p[2], device, conn) }
        conn.respond(route(req, Array(p.dropFirst()), device))
    }

    /// `GET /v1/chats/<chat>/file?path=&base=`: reads on another queue, so a big file or transcript holds nobody up.
    private func serveFile(_ req: HTTPRequest, chatId: String, _ device: Device, _ conn: Conn) {
        guard let handler else { return conn.respond(.error(503, "The Mac app is starting")) }
        guard let path = req.query["path"], !path.isEmpty else { return conn.respond(.error(400, "Name the file (path)")) }
        let base = req.query["base"]
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let resp: HTTPResponse, result: String
            func headers(_ kind: String, _ path: String) -> [String: String] {
                [FileView.Header.kind: kind,
                 FileView.Header.path: path.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""]
            }
            switch handler.file(chatId: chatId, path: path, base: base) {
            case .success(.file(let path, let data)):
                resp = HTTPResponse(status: 200, headers: headers("file", path).merging(["Content-Type": "application/octet-stream"]) { $1 }, body: data)
                result = "done"
            case .success(.folder(let l)):
                var r = HTTPResponse.json(l)
                r.headers.merge(headers("folder", l.path)) { $1 }
                resp = r
                result = "done"
            case .failure(let r):
                resp = .error(r.status, r.message)
                result = "refused (\(r.status))"
            }
            self?.queue.async {
                self?.audit.append(device: device.name, command: "view-file", target: chatId + " " + String(path.prefix(500)), result: result)
                conn.respond(resp)
            }
        }
    }

    private func upgrade(_ req: HTTPRequest, _ conn: Conn) {
        guard req.headers["upgrade"]?.lowercased() == "websocket", let key = req.headers["sec-websocket-key"] else {
            return conn.respond(.error(400, "Expected a WebSocket upgrade"))
        }
        conn.respond(HTTPResponse(status: 101, headers: ["Upgrade": "websocket", "Connection": "Upgrade",
                                                         "Sec-WebSocket-Accept": WebSocket.acceptKey(for: key)]))
        conn.isSocket = true
        if let data = lastSnapshotData {
            conn.sendText(data)
        } else if let s = handler?.snapshot(), let data = try? WireCoder.encoder.encode(WSServerMessage.snapshot(s)) {
            conn.sendText(data)
        }
    }

    /// A Claude Code hook event from this Mac: loopback only and with the per-install token (relay streams arrive on
    /// loopback too, so the address alone proves nothing). Answered at once; the work happens on the Monitor's queue.
    private func hook(_ req: HTTPRequest, _ conn: Conn) -> HTTPResponse {
        guard let token = hookToken, PeerFilter.isLoopback(conn.peer),
              Self.sameSecret(req.headers[HookHeader.token], token) else { return .error(404, "Not found") }
        onHook?(req.body)
        return HTTPResponse(status: 204)
    }

    /// Constant-time string comparison.
    static func sameSecret(_ a: String?, _ b: String) -> Bool {
        guard let a else { return false }
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var d: UInt8 = 0
        for i in x.indices { d |= x[i] ^ y[i] }
        return d == 0
    }

    private func pair(_ req: HTTPRequest) -> HTTPResponse {
        guard let body = req.decode(PairRequest.self) else { return .error(400, "Bad pairing request") }
        guard pairing.redeem(body.code) else { return .error(403, "That code is wrong or expired. Open Pair iPhone… on the Mac again.") }
        let (d, token) = devices.add(name: body.deviceName)
        if let info = ClientInfo(headers: req.headers) { devices.noteClient(d.id, info) }
        audit.append(device: d.name, command: "pair", target: d.id, result: "done")
        onDevicesChanged?()
        return .json(PairResponse(token: token, deviceId: d.id, macName: macName, macId: macId))
    }

    private func route(_ req: HTTPRequest, _ p: [String], _ device: Device) -> HTTPResponse {
        guard let handler else { return .error(503, "The Mac app is starting") }
        switch (req.method, p.count, p.first) {
        case ("GET", 1, "status"):
            return .json(handler.status(for: device))
        case ("GET", 1, "snapshot"):
            return handler.snapshot().map { .json($0) } ?? .error(503, "No data yet")
        case ("GET", 3, "chats") where p[2] == "messages":
            let limit = min(500, req.query["limit"].flatMap(Int.init) ?? 50)
            // `cursor` (empty for the newest page) from phones that page by cursor, `before` from older ones.
            let page = if let c = req.query["cursor"] {
                handler.messages(chatId: p[1], cursor: c.isEmpty ? nil : c, limit: limit)
            } else {
                handler.messages(chatId: p[1], before: req.query["before"].flatMap(Int.init), limit: limit)
            }
            return page.map { .json($0) } ?? .error(404, "No such chat")
        case ("GET", 5, "chats") where p[2] == "agents" && p[4] == "messages":
            // One sub-agent's transcript: /v1/chats/<chat>/agents/<agent id or Agent tool_use id>/messages?cursor=
            let limit = min(500, req.query["limit"].flatMap(Int.init) ?? 50)
            let c = req.query["cursor"] ?? ""
            switch handler.agentMessages(chatId: p[1], agent: p[3], cursor: c.isEmpty ? nil : c, limit: limit) {
            case .success(let page): return .json(page)
            case .failure(let r): return .error(r.status, r.message)
            }
        case ("GET", 1, "folders"):
            return .json(handler.folders(profileId: req.query["profile"] ?? ""))
        case ("GET", 2, "folders") where p[1] == "check":
            return handler.checkFolder(req.query["path"] ?? "").map { .json($0) } ?? .error(404, "Not found")
        case ("GET", 1, "system"):
            return handler.systemHealth().map { .json($0) } ?? .error(503, "No reading yet")
        case ("GET", 3, "accounts") where p[2] == "usage":
            return .json(handler.usage(profileId: p[1]))
        case ("POST", 1, "devices"):
            guard let r = req.decode(DeviceRegistration.self) else { return .error(400, "Bad body") }
            devices.update(device.id) { d in
                if let t = r.apnsToken { d.apnsToken = t; d.apnsEnvironment = r.environment ?? "production" }
                if let k = r.pushKey, PushSeal.isKey(k) { d.pushKey = k }
                if let n = r.notify { d.notify.merge(n) { $1 } }
                if let on = r.liveActivity { d.liveActivity = on }
                if let t = r.activityToken {
                    if t != d.activityToken { d.activityStartedAt = t.isEmpty ? nil : Date() }
                    d.activityToken = t.isEmpty ? nil : t
                    if !t.isEmpty { d.activityStartSentAt = nil }
                }
                if let t = r.activityStartToken { d.activityStartToken = t.isEmpty ? nil : t }
                if r.environment != nil, r.apnsToken == nil { d.apnsEnvironment = r.environment }
            }
            onDevicesChanged?()
            return .json(handler.status(for: devices.all.first { $0.id == device.id } ?? device))
        case ("POST", 3, "chats") where p[2] == "draft":
            // Not a job: drafts arrive often and need no status or audit entry.
            guard let b = req.decode(DraftBody.self) else { return .error(400, "Bad body") }
            return handler.setDraft(chatId: p[1], text: b.text, device: device) ? HTTPResponse(status: 204) : .error(404, "No such chat")
        case ("POST", 1, "uploads"):
            return upload(req, device)
        case ("DELETE", 2, "devices") where p[1] == "self":
            revoke(deviceId: device.id, by: "phone")
            return HTTPResponse(status: 204)
        case ("POST", _, _):
            return command(req, p, device, handler)
        default:
            return .error(404, "Not found")
        }
    }

    private func command(_ req: HTTPRequest, _ p: [String], _ device: Device, _ handler: BridgeHandler) -> HTTPResponse {
        var requestId = req.decode(PlainCommand.self)?.requestId ?? UUID().uuidString
        let cmd: BridgeCommand?
        switch (p.first, p.count, p.last) {
        case ("chats", 2, "new"):
            guard let b = req.decode(NewChatBody.self), let model = ModelChoice(model: b.model, effort: b.effort).checked else { cmd = nil; break }
            var files: [String] = []
            if let ids = b.attachments, !ids.isEmpty {
                switch Self.attachmentPaths(ids, uploads) {
                case .success(let paths): files = paths
                case .failure(let r): return .error(r.status, r.message)
                }
            }
            cmd = .newChat(profileId: b.profileId, cwd: b.cwd, prompt: NewChatAttachments.prompt(b.prompt, files: files),
                           trust: b.trust == true, target: b.target ?? .desktop,
                           openWindow: b.target == .terminal && b.openWindow == true, files: files,
                           model: model.isEmpty ? nil : model)
        case ("terminal", 2, "run"):
            cmd = req.decode(RunCommandBody.self).flatMap { b in
                let c = b.command.trimmingCharacters(in: .whitespacesAndNewlines)
                return b.cwd.isEmpty ? nil : .runCommand(cwd: b.cwd, command: c)   // no command: just the shell
            }
        case ("chats", 3, "reply"):
            guard let b = req.decode(ReplyBody.self) else { cmd = nil; break }
            var files: [String] = []
            if let ids = b.attachments, !ids.isEmpty {
                switch Self.attachmentPaths(ids, uploads) {
                case .success(let paths): files = paths
                case .failure(let r): return .error(r.status, r.message)
                }
            }
            let text = NewChatAttachments.prompt(b.text, files: files)
            cmd = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : .reply(chatId: p[1], text: text)
        case ("chats", 3, "prompt"):
            cmd = req.decode(PromptAnswerBody.self).map { .answer(chatId: p[1], promptId: $0.promptId, decision: $0.decision, answers: $0.answers) }
        case ("chats", 3, "stop"): cmd = .stop(chatId: p[1])
        case ("chats", 3, "continue-elsewhere"):
            let b = req.decode(ContinueElsewhereBody.self)
            cmd = b.map { b in
                let text = b.text?.trimmingCharacters(in: .whitespacesAndNewlines)
                return .continueElsewhere(chatId: p[1], toProfileId: b.toProfileId,
                                          text: text?.isEmpty == false ? text! : LimitPolicy.continueText)
            }
        case ("chats", 3, "schedule-continue"): cmd = req.decode(ScheduleContinueBody.self).map { .scheduleContinue(chatId: p[1], at: $0.at) }
        case ("chats", 3, "schedule-cancel"): cmd = .cancelScheduledContinue(chatId: p[1])
        case ("chats", 3, "open"): cmd = .openOnMac(chatId: p[1])
        case ("chats", 3, "manage"):
            cmd = req.decode(ManageChatBody.self).flatMap { b in
                if b.action == .rename, ChatActions.cleanTitle(b.title) == nil { return nil }   // no name: bad body
                return .manageChat(chatId: p[1], action: b.action, title: b.action == .rename ? ChatActions.cleanTitle(b.title) : nil)
            }
        case ("buddy", 1, _): cmd = req.decode(SetBuddyBody.self).flatMap { BuddyStyle(rawValue: $0.style) }.map { .setBuddy(style: $0.rawValue) }
        case ("chats", 3, "model"):
            cmd = req.decode(SetModelBody.self)?.choice.checked.flatMap { $0.isEmpty ? nil : .setModel(chatId: p[1], choice: $0) }
        case ("edits", 3, "restart"): cmd = .restartEdit(id: p[1])
        case ("edits", 3, "cancel"): cmd = .cancelEdit(id: p[1])
        case ("chats", 3, "take-over"): cmd = req.decode(TakeOverBody.self).map { .takeOver(chatId: p[1], text: $0.text) }
        case ("replies", 3, "cancel"): cmd = .cancelReply(id: p[1])
        case ("replies", 3, "send-now"): cmd = .sendNow(id: p[1])
        case ("queue", 3, "retry"): cmd = .retry(itemId: p[1])
        case ("queue", 3, "cancel"): cmd = .cancelRetry(itemId: p[1])
        case ("accounts", 3, "mode"): cmd = req.decode(ModeBody.self).map { .setMode(profileId: p[1], mode: $0.mode) }
        case ("accounts", 2, "visibility"):
            cmd = req.decode(AccountVisibilityBody.self).flatMap { $0.key.isEmpty ? nil : .setAccountHidden(key: $0.key, hidden: $0.hidden) }
        case ("moves", 1, _): cmd = req.decode(MoveBody.self).map { .move(sessionId: $0.sessionId, toLocationId: $0.toLocationId) }
        case ("moves", 2, "restart"): cmd = .restartMoves
        case ("moves", 3, "undo"): cmd = .undoMove(id: p[1])
        case ("moves", 3, "cancel"): cmd = .cancelMove(id: p[1])
        case ("system", 3, "quit") where p[1] == "apps": cmd = req.decode(QuitAppBody.self).map { .quitApp(appId: $0.appId) }
        case ("system", 3, "kill") where p[1] == "processes": cmd = req.decode(KillBody.self).map { .killProcess(pid: $0.pid) }
        case ("system", 3, "close-idle") where p[1] == "claude": cmd = .closeIdleClaude
        case ("system", 3, "clean") where p[1] == "disk":
            cmd = req.decode(CleanBody.self).flatMap { $0.targets.isEmpty ? nil : .cleanDisk(targets: $0.targets) }
        case ("system", 2, "auto"): cmd = req.decode(AutoActBody.self).map { .setAutoAct(enabled: $0.enabled) }
        default: return .error(404, "Not found")
        }
        guard let cmd else { return .error(400, "Bad body") }
        if requestId.isEmpty { requestId = UUID().uuidString }
        let (job, isNew) = jobs.start(requestId: requestId, command: cmd.name, target: cmd.target, deviceId: device.id)
        guard isNew else { return .json(Accepted(job: job), status: 202) }
        if let (status, message) = handler.check(cmd) {
            jobs.finish(job.id, .failed, reason: message)
            audit.append(device: device.name, command: cmd.name, target: cmd.target, result: "refused", reason: message)
            return .error(status, message)
        }
        audit.append(device: device.name, command: cmd.name, target: cmd.target, result: "accepted")
        // Accepted: the socket's ack goes out before anything runs (1 RTT to "the Mac has it"), the job joins the
        // live state, and the frame that will carry the command's effect is tagged with its id.
        beforeRun?(job)
        hub.update(job: job)
        for ref in Self.effects(of: cmd) { hub.expect(cid: requestId, ref) }
        handler.perform(cmd, device: device) { [weak self] status, reason in
            self?.jobs.finish(job.id, status, reason: reason)
            self?.audit.append(device: device.name, command: cmd.name, target: cmd.target, result: status.rawValue, reason: reason)
        }
        return .json(Accepted(job: job), status: 202)
    }
}
