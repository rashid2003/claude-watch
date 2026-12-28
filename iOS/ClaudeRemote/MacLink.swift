import Foundation
import Observation
import WatchProtocol

/// One paired Mac: its pairing, its own WebSocket to the bridge and what that stream last said. `RemoteStore` keeps
/// one per Mac, runs them side by side and merges their snapshots; a Mac's own screen reads its link directly.
///
/// A Mac on protocol 5 gets one persistent `/v1/live` socket (design doc section 4): a `hello` that resumes from the
/// saved `epoch` + `seq`, then only deltas, with commands, acks and the open chat's messages on the same socket. The
/// routes are tried in parallel (no status probe first), a heartbeat every 10 s direct / 25 s relay finds a dead socket,
/// and a network change or the app coming to the front reconnects at once. A Mac without `/v1/live` (404, or it says
/// protocol < 5) gets today's `/v1/stream` + REST.
@Observable @MainActor
final class MacLink: Identifiable {
    typealias Connection = RemoteStore.Connection

    /// The pairing's key (`Credentials.key`): the device id this Mac gave the phone.
    let key: String
    nonisolated var id: String { key }
    private(set) var credentials: Credentials
    /// The Mac's last snapshot as it sent it (ids not tagged), accounts in `ProfileOrder`.
    private(set) var snapshot: Snapshot?
    /// When `snapshot` arrived (from the Mac, or from the disk cache).
    private(set) var lastUpdated: Date?
    private(set) var connection: Connection = .offline
    private(set) var bridgeStatus: BridgeStatus?
    private(set) var lastError: String?
    /// Which way the stream reaches the Mac right now.
    private(set) var activePath: RemoteClient.Path?
    /// The relay's word on why the Mac can't be reached (asleep since …, went offline at …), until it answers again.
    private(set) var relayOffline: RelayOffline?
    /// The Mac's resources while its screen watches them, with up to 30 minutes of history.
    private(set) var system: SystemHealth?

    /// How this Mac is spoken to: protocol 5 (`/v1/live`) or the older stream; nil until the first connect.
    enum Mode: Equatable { case live, legacy }
    private(set) var mode: Mode?
    /// The live state (protocol 5): entities, `epoch`, `seq`. Persisted with the snapshot cache.
    @ObservationIgnored private(set) var live = LiveState()

    var name: String { credentials.displayName }

    /// The snapshot arrived or changed.
    @ObservationIgnored var onSnapshot: ((MacLink) -> Void)?
    /// `messages`, `work` and `job` events, for the store to file under the right chat (a live Mac's `msgs` and `work`
    /// frames arrive here in the same form).
    @ObservationIgnored var onEvent: ((MacLink, WSServerMessage) -> Void)?
    /// A live frame changed the state (after `onSnapshot`, in the same main-actor turn): the outbox follows it.
    @ObservationIgnored var onLiveChange: ((MacLink, LiveApplyResult) -> Void)?
    /// A live `ack` for a command.
    @ObservationIgnored var onAck: ((MacLink, LiveAck) -> Void)?
    /// The stream is up: the store sends what waits in the outbox.
    @ObservationIgnored var onConnect: ((MacLink) -> Void)?
    /// The stream went down.
    @ObservationIgnored var onDisconnect: ((MacLink) -> Void)?
    @ObservationIgnored var onConnection: ((MacLink) -> Void)?
    /// The Mac no longer knows this phone.
    @ObservationIgnored var onUnauthorized: ((MacLink) -> Void)?
    /// The pairing changed (relay learned, Mac id learned, route, name): the store saves the list.
    @ObservationIgnored var onCredentials: ((MacLink) -> Void)?

    @ObservationIgnored private(set) var client: RemoteClient?
    @ObservationIgnored private(set) var socket: StreamSocket?
    @ObservationIgnored private var liveSocket: LiveTransport?
    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var retry = ReconnectBackoff(base: 1, cap: 5)   // only while the app is open: a Mac that wakes shows at once
    @ObservationIgnored private var backoff: Task<Void, Never>?
    /// The next reconnect skips the backoff (network change, foreground check).
    @ObservationIgnored private var skipBackoff = false
    @ObservationIgnored private var probe: Task<Void, Never>?
    @ObservationIgnored private var lastMessageAt = Date()
    @ObservationIgnored private var lastCacheWrite = Date.distantPast
    @ObservationIgnored private var lastStatusAt = Date.distantPast
    @ObservationIgnored private var watchingSystem = false
    /// The open chat on this Mac (as the Mac knows it): subscribed on every connect (in `hello` for a live Mac).
    @ObservationIgnored private(set) var subscribedChat: String?
    @ObservationIgnored private var networkToken: UUID?
    @ObservationIgnored let isPreview: Bool

    init(credentials: Credentials, cachedFirst: Bool = false) {
        key = credentials.key
        self.credentials = credentials
        isPreview = false
        client = RemoteClient(credentials: credentials)
        if let cached = SnapshotCache.load(key: credentials.key, legacy: cachedFirst) {
            snapshot = cached.snapshot.ordered()
            lastUpdated = cached.receivedAt
            if let l = cached.live, l.isLoaded { live = l }
        }
    }

    /// For previews and the demo: never touches the network, Keychain or disk.
    init(preview credentials: Credentials, snapshot: Snapshot?, connection: Connection, status: BridgeStatus? = nil) {
        key = credentials.key
        self.credentials = credentials
        self.snapshot = snapshot
        self.lastUpdated = snapshot.map { _ in Date() }
        self.connection = connection
        self.bridgeStatus = status
        isPreview = true
    }

    var canSend: Bool { connection == .connected }
    /// Commands go over the socket (`cmd`), not REST.
    var speaksLive: Bool { mode == .live && liveSocket != nil && connection == .connected }

    /// "Your Mac is asleep since 23:13. Wake it, or …" while the Mac isn't connected and the relay said why; with
    /// `named`, the Mac's name instead of "Your Mac" (several Macs on one screen).
    func offlineNote(now: Date = Date(), named: Bool = false) -> String? {
        guard connection != .connected, let relayOffline else { return nil }
        let m = relayOffline.message(now: now)
        guard named, m.hasPrefix("Your Mac") else { return m }
        return name + m.dropFirst("Your Mac".count)
    }

    /// The route setting as the Mac screen's "connect via" names it, for the connection log. A pairing without a
    /// relay only ever tries its direct hosts, whatever the setting says.
    private var routeLabel: String {
        guard credentials.relay != nil else { return "local only · paired without the relay" }
        switch credentials.via ?? .preferred {
        case .relay: return "relay"
        case .auto: return "auto · relay first, else tailscale / lan"
        case .direct: return "local only · tailscale / lan"
        }
    }

    // MARK: Lifecycle

    func start() {
        guard !isPreview, client != nil, streamTask == nil else { return }
        failures = 0
        if connection != .connected { set(.connecting) }
        if networkToken == nil {
            networkToken = NetworkWatch.shared.observe { [weak self] _ in self?.networkChanged() }
        }
        streamTask = Task { [weak self] in await self?.runStream() }
    }

    func stop() {
        if isPreview { return }
        streamTask?.cancel()
        streamTask = nil
        probe?.cancel()
        socket?.close()
        socket = nil
        liveSocket?.close()
        liveSocket = nil
        saveCache(force: true)
        if let relay = credentials.relay { RelayProxy.proxy(for: relay).reset() }
        if connection == .connected { set(.reconnecting) }
    }

    /// Retry now instead of waiting out the backoff. An attempt already under way is left to finish.
    func reconnect() {
        guard !isPreview, client != nil else { return }
        guard streamTask != nil else { return start() }
        skipBackoff = true
        backoff?.cancel()
    }

    /// The app came to the front: a heartbeat must be answered within 2 s, or the socket is replaced at once (instead
    /// of finding out from a missed heartbeat, up to a minute later). Not connected: retry now.
    func checkAlive() {
        guard !isPreview, client != nil else { return }
        guard streamTask != nil else { return start() }
        guard connection == .connected, socket != nil || liveSocket != nil else { return reconnect() }
        let asked = Date()
        if mode == .live { sendLive(.hb(s: live.seq)) } else { send(WSClientMessage(type: .ping)) }
        probe?.cancel()
        probe = Task { [weak self] in
            try? await Task.sleep(for: .seconds(LiveHeartbeat.probeTimeout))
            guard let self, !Task.isCancelled, lastMessageAt < asked else { return }
            ConnectionLog.shared.add("no answer 2 s after opening, reconnecting", mac: name, kind: .fail)
            dropNow()
        }
    }

    /// Wi-Fi ↔ cellular, VPN up or down: the socket may be dead and the best route changed. Reconnect now.
    private func networkChanged() {
        guard !isPreview, streamTask != nil else { return }
        if connection == .connected { dropNow() } else { reconnect() }
    }

    /// Closes the socket and reconnects without backoff.
    private func dropNow() {
        skipBackoff = true
        retry.reset()
        socket?.close()
        liveSocket?.close()
        backoff?.cancel()
    }

    func restart() {
        stop()
        start()
    }

    /// Stops for good (the Mac was removed).
    func shutdown() {
        stop()
        client = nil
        if let t = networkToken { NetworkWatch.shared.remove(t); networkToken = nil }
        onSnapshot = nil; onEvent = nil; onConnect = nil; onConnection = nil; onUnauthorized = nil; onCredentials = nil
        onLiveChange = nil; onAck = nil; onDisconnect = nil
    }

    /// The pairing changed (route, relay learned, name). A changed way to reach the Mac makes a new client; with
    /// `reconnect` (the user picked a route) the stream moves to it now, otherwise at its next reconnect.
    func update(_ c: Credentials, reconnect: Bool = false) {
        let way = c.baseURLs != credentials.baseURLs || c.token != credentials.token || c.relay != credentials.relay
            || c.via != credentials.via
        credentials = c
        guard !isPreview, way else { return }
        client = RemoteClient(credentials: c)
        guard reconnect else { return }
        activePath = nil
        if streamTask != nil { restart() }
    }

    /// Switches between auto / direct / relay and reconnects that way.
    func setConnectVia(_ via: ConnectVia) async {
        guard let client else { return }
        var c = await client.credentials   // keeps what the client learned (host order)
        c.via = via == .preferred ? nil : via
        c.nickname = credentials.nickname
        c.macId = c.macId ?? credentials.macId
        update(c, reconnect: true)
        onCredentials?(self)
    }

    func rename(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        credentials.nickname = n.isEmpty || n == credentials.macName ? nil : n
        onCredentials?(self)
    }

    private func set(_ c: Connection) {
        guard connection != c else { return }
        connection = c
        onConnection?(self)
    }

    // MARK: Stream

    private func runStream() async {
        let log = ConnectionLog.shared
        log.add("connecting", mac: name, detail: routeLabel)
        while !Task.isCancelled, let client {
            var closed: String?
            let legacy = useLegacy
            do {
                if legacy { try await runLegacy(client) } else { try await runLive(client) }
            } catch RemoteError.unauthorized {
                log.add("the Mac no longer knows this iPhone", mac: name, kind: .fail)
                streamTask = nil
                onUnauthorized?(self)
                return
            } catch LiveError.notSupported {
                // A Mac older than protocol 5: today's stream and REST, remembered for a while.
                log.add("this Mac has no /v1/live yet: using the older stream", mac: name,
                        detail: bridgeStatus?.protocolVersion.map { "protocol \($0)" })
                markLegacy()
                liveSocket = nil
                continue
            } catch {
                lastError = error.localizedDescription
                closed = (liveSocket?.closeInfo ?? socket?.closeInfo)
            }
            relayOffline = await client.lastOffline
            let wasUp = connection == .connected
            socket?.close()
            socket = nil
            liveSocket?.close()
            liveSocket = nil
            probe?.cancel()
            if Task.isCancelled { return }
            failures += 1
            set(failures < 3 ? .reconnecting : .offline)
            onDisconnect?(self)   // the outbox puts unacked commands back
            await client.forgetBase()
            let now = skipBackoff
            skipBackoff = false
            let delay = now ? 0 : retry.next()
            log.add(wasUp ? (legacy ? "stream dropped" : "live: socket closed") : "can't connect", mac: name,
                    detail: [lastError, closed, now ? "retrying now" : "retry in \(Int(delay.rounded())) s"].compactMap { $0 }.joined(separator: " · "),
                    kind: .fail)
            guard delay > 0 else { continue }
            let wait = Task { _ = try? await Task.sleep(for: .seconds(delay)) }
            backoff = wait
            await wait.value
            backoff = nil
        }
    }

    // MARK: Live (protocol 5)

    private static let legacyKey = "live.legacy."

    /// This Mac said (404, or its status) it has no `/v1/live`: use the older stream. Checked again after 6 hours, or
    /// as soon as its status reports a newer protocol than when it said so.
    private var useLegacy: Bool {
        if let p = bridgeStatus?.protocolVersion, p < WireProtocol.live { return true }
        guard let mark = UserDefaults.standard.dictionary(forKey: Self.legacyKey + key),
              let at = mark["at"] as? Double else { return false }
        if Date().timeIntervalSince1970 - at > 6 * 3600 { return false }
        if let then = mark["proto"] as? Int, let now = bridgeStatus?.protocolVersion, now > then { return false }
        return true
    }

    private func markLegacy() {
        // Unknown status: count it as protocol 4, so a status saying 5 later tries the live socket again (once).
        let mark: [String: Any] = ["at": Date().timeIntervalSince1970,
                                   "proto": bridgeStatus?.protocolVersion ?? WireProtocol.live - 1]
        UserDefaults.standard.set(mark, forKey: Self.legacyKey + key)
    }

    private func clearLegacy() { UserDefaults.standard.removeObject(forKey: Self.legacyKey + key) }

    private func runLive(_ client: RemoteClient) async throws {
        let candidates = await client.liveCandidates(network: NetworkWatch.shared.network)
        let state = live, sub = subscribedChat, name = name
        let log = ConnectionLog.shared
        let (route, (sock, first)) = try await Race.first(
            candidates, stagger: LiveRoutes.stagger,
            fatal: { e in (e as? LiveError) == .notSupported || (e as? RemoteError) == .unauthorized },
            discard: { $0.0.close() },
            onFailure: { c, e in
                Task { log.add("\(c.label): no answer", mac: name, detail: await client.describeFailure(c, e), kind: .fail) }
            }
        ) { c -> (LiveSocket, LiveFrame) in
            let s = try await client.liveSocket(c)
            let hb = c.path == .relay ? LiveHeartbeat.relay : .direct
            do {
                let f = try await withTaskCancellationHandler {
                    try await LiveHandshake.run(s, hello: state.hello(caps: LiveCaps.all, sub: sub, hb: hb.seconds),
                                                timeout: c.path == .relay ? .seconds(15) : .seconds(6))
                } onCancel: { s.close() }
                return (s, f)
            } catch {
                s.close()
                throw error
            }
        }
        await client.adopt(route)
        liveSocket = sock
        mode = .live
        clearLegacy()
        activePath = route.path
        lastMessageAt = Date()
        retry.reset()
        let hb = route.path == .relay ? LiveHeartbeat.relay : .direct
        log.add("connected", mac: name,
                detail: "live · \(route.label)" + (state.isLoaded ? " · resuming from seq \(state.seq)" : " · fresh"), kind: .ok)
        didConnect()
        handleLive(first, bytes: sock.lastBytes)
        let pinger = Task { [weak self] in await self?.heartbeat(sock, hb) }
        defer { pinger.cancel() }
        while !Task.isCancelled {
            let f = try await sock.receive()
            lastMessageAt = Date()
            handleLive(f, bytes: sock.lastBytes)
        }
    }

    /// `hb` every period with the last applied seq; two periods without a word from the Mac → reconnect.
    private func heartbeat(_ s: LiveTransport, _ hb: LiveHeartbeat) async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(hb.period))
            if Task.isCancelled { return }
            switch hb.action(now: Date(), lastHeard: lastMessageAt) {
            case .dead:
                ConnectionLog.shared.add("live: no answer for \(2 * hb.seconds) s, reconnecting", mac: name, kind: .fail)
                s.close()
                return
            case .send:
                try? await s.send(.hb(s: live.seq))
            case .wait:
                break
            }
        }
    }

    private func handleLive(_ f: LiveFrame, bytes: Int) {
        switch f {
        case .snap, .resume, .delta, .hb:
            if let line = LiveLogLine.describe(f, bytes: bytes) { ConnectionLog.shared.add(line, mac: name, kind: .ok) }
            let r = live.apply(f)
            switch r {
            case .applied(let c):
                if !c.refs.isEmpty { liveChanged() }
                onLiveChange?(self, r)
            case .reset:
                liveChanged()
                onLiveChange?(self, r)
            case .needsResync(let rs):
                ConnectionLog.shared.add("live: resync", mac: name,
                                         detail: rs.from.map { "missing changes after seq \($0)" } ?? "asking for a full state")
                sendLive(.resync(rs))
            case .duplicate, .awaitingResync, .ignored:
                break
            }
        case .ack(let a):
            onAck?(self, a)
        case .msgs(let m):
            onEvent?(self, .messages(chatId: m.chatId, messages: m.messages, reset: m.reset, before: m.before, cursor: m.cursor))
        case .work(let id, let w):
            onEvent?(self, .work(chatId: id, work: w))
        case .system(let h):
            apply(system: h)
        default:
            break
        }
    }

    /// The live state moved: the derived snapshot follows (screens not moved to entities read it).
    private func liveChanged() {
        snapshot = live.snapshot.ordered()
        lastUpdated = Date()
        saveCache(force: false)
        onSnapshot?(self)
    }

    /// Writes the snapshot (and live state) to disk at most every 5 s, or now with `force`.
    private func saveCache(force: Bool) {
        guard !isPreview, let s = snapshot, force || Date().timeIntervalSince(lastCacheWrite) > 5 else { return }
        lastCacheWrite = Date()
        live.pruneJobs(finishedBefore: Date().addingTimeInterval(-600))
        let at = lastUpdated ?? Date(), key = key, l: LiveState? = mode == .legacy ? nil : (live.isLoaded ? live : nil)
        Task.detached(priority: .utility) { SnapshotCache.save(s, live: l, receivedAt: at, key: key) }
    }

    func sendLive(_ f: LiveFrame) {
        guard let liveSocket else { return }
        Task { try? await liveSocket.send(f) }
    }

    /// Writes a command to the live socket. False when there is no socket or the write failed.
    func send(command c: LiveCommand) async -> Bool {
        guard let liveSocket, mode == .live else { return false }
        do { try await liveSocket.send(.cmd(c)); return true } catch { return false }
    }

    // MARK: Legacy (protocol 4)

    private func runLegacy(_ client: RemoteClient) async throws {
        let s = try await client.openStream()
        socket = s
        lastMessageAt = Date()
        let pinger = Task { [weak self] in await self?.keepAlive(s) }
        defer { pinger.cancel() }
        try await s.send(WSClientMessage(type: .ping))   // a quick pong proves the socket is up
        var first = true
        while !Task.isCancelled {
            let m = try await s.receive()
            lastMessageAt = Date()
            if first {
                first = false
                retry.reset()
                mode = .legacy
                activePath = await client.path
                ConnectionLog.shared.add("connected", mac: name, detail: activePath == .relay ? "via relay" : "direct", kind: .ok)
                if let chat = subscribedChat {
                    try? await s.send(WSClientMessage(type: .subscribe, chatId: chat, cursors: true))
                }
                didConnect()
            }
            handle(m)
        }
    }

    /// Pings every 15 s; a connection silent for 45 s is dropped so the loop reconnects.
    private func keepAlive(_ s: StreamSocket) async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(15))
            if Task.isCancelled { return }
            if Date().timeIntervalSince(lastMessageAt) > 45 {
                ConnectionLog.shared.add("no answer for 45 s, reconnecting", mac: name, kind: .fail)
                s.close()
                return
            }
            try? await s.send(WSClientMessage(type: .ping))
        }
    }

    private func didConnect() {
        failures = 0
        lastError = nil
        relayOffline = nil
        set(.connected)
        if watchingSystem {
            if mode == .live { sendLive(.watchSystem) } else { send(WSClientMessage(type: .watchSystem)) }
        }
        onConnect?(self)
    }

    private func handle(_ m: WSServerMessage) {
        switch m {
        case .snapshot(let snap):
            // Older Macs send accounts in discovery order; every list here uses `ProfileOrder`.
            snapshot = snap.ordered()
            lastUpdated = Date()
            saveCache(force: false)
            onSnapshot?(self)
        case .system(let h):
            apply(system: h)
        case .messages, .work, .job:
            onEvent?(self, m)
        case .pong:
            break
        }
    }

    private func apply(system h: SystemHealth) {
        // The first reading after watching carries the full history; later ones add their newest point.
        if h.history.count > 1 || system == nil {
            system = h
        } else {
            var n = h
            n.history = Array(((system?.history ?? []) + h.history).suffix(360))
            system = n
        }
    }

    func send(_ m: WSClientMessage) {
        guard let socket, connection == .connected else { return }
        Task { try? await socket.send(m) }
    }

    /// Opens (or, with nil, closes) the chat whose transcript streams in; kept across reconnects.
    func subscribe(chat raw: String?) {
        let old = subscribedChat
        subscribedChat = raw
        guard old != raw else { return }
        if mode == .live {
            if let old { sendLive(.unsub(chat: old)) }
            if let raw { sendLive(.sub(chat: raw, cursors: true)) }
        } else {
            if let old { send(WSClientMessage(type: .unsubscribe, chatId: old)) }
            if let raw { send(WSClientMessage(type: .subscribe, chatId: raw, cursors: true)) }
        }
    }

    // MARK: System health

    func watchSystem() {
        watchingSystem = true
        if mode == .live { sendLive(.watchSystem) } else { send(WSClientMessage(type: .watchSystem)) }
    }

    func unwatchSystem() {
        watchingSystem = false
        if mode == .live { sendLive(.unwatchSystem) } else { send(WSClientMessage(type: .unwatchSystem)) }
    }

    // MARK: Status

    /// Reads the Mac's status (after the stream is up, never before it). `ifOlderThan`: skip when it was read more
    /// recently than that.
    func refreshStatus(ifOlderThan age: TimeInterval = 0) async {
        guard !isPreview, Date().timeIntervalSince(lastStatusAt) >= age, let client, let s = try? await client.status() else { return }
        lastStatusAt = Date()
        let wasLegacy = mode == .legacy
        bridgeStatus = s
        // An updated Mac: move to the live socket at the next connect (now, if this one is the older stream).
        if wasLegacy, let p = s.protocolVersion, p >= WireProtocol.live, !useLegacy {
            ConnectionLog.shared.add("the Mac now speaks protocol \(p): switching to the live socket", mac: name)
            dropNow()
        }
        var c = await client.credentials   // with the host order it learned
        c.nickname = credentials.nickname
        c.via = credentials.via
        c.macId = c.macId ?? credentials.macId
        // A phone paired before the relay existed learns its room and key, so it no longer needs Tailscale; one paired
        // before several Macs learns the Mac's id.
        if let r = s.relay, c.relay != r { c.relay = r }
        if let id = s.macId, c.macId != id { c.macId = id }
        if s.macName != c.macName, !s.macName.isEmpty { c.macName = s.macName }
        guard c != credentials else { return }
        update(c)
        onCredentials?(self)
    }

    func register(_ r: DeviceRegistration) async -> BridgeStatus? {
        guard !isPreview, let client, let s = try? await client.register(r) else { return nil }
        bridgeStatus = s
        return s
    }

    func setStatus(_ s: BridgeStatus) { bridgeStatus = s }

    /// Demo and previews: what the Mac would have sent.
    func setPreview(snapshot: Snapshot?) {
        self.snapshot = snapshot
        lastUpdated = Date()
        onSnapshot?(self)
    }

    func setPreview(system: SystemHealth?) { self.system = system }
}
