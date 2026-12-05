import Foundation
import Observation
import WatchProtocol

/// One paired Mac: its pairing, its own WebSocket to the bridge and what that stream last said. `RemoteStore` keeps
/// one per Mac, runs them side by side and merges their snapshots; a Mac's own screen reads its link directly.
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

    var name: String { credentials.displayName }

    /// The snapshot arrived or changed.
    @ObservationIgnored var onSnapshot: ((MacLink) -> Void)?
    /// `messages`, `work` and `job` events, for the store to file under the right chat.
    @ObservationIgnored var onEvent: ((MacLink, WSServerMessage) -> Void)?
    /// The stream is up (the store re-subscribes the open chat).
    @ObservationIgnored var onConnect: ((MacLink, StreamSocket) -> Void)?
    @ObservationIgnored var onConnection: ((MacLink) -> Void)?
    /// The Mac no longer knows this phone.
    @ObservationIgnored var onUnauthorized: ((MacLink) -> Void)?
    /// The pairing changed (relay learned, Mac id learned, route, name): the store saves the list.
    @ObservationIgnored var onCredentials: ((MacLink) -> Void)?

    @ObservationIgnored private(set) var client: RemoteClient?
    @ObservationIgnored private(set) var socket: StreamSocket?
    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var backoff: Task<Void, Never>?
    @ObservationIgnored private var lastMessageAt = Date()
    @ObservationIgnored private var lastCacheWrite = Date.distantPast
    @ObservationIgnored private var watchingSystem = false
    @ObservationIgnored let isPreview: Bool

    init(credentials: Credentials, cachedFirst: Bool = false) {
        key = credentials.key
        self.credentials = credentials
        isPreview = false
        client = RemoteClient(credentials: credentials)
        if let cached = SnapshotCache.load(key: credentials.key, legacy: cachedFirst) {
            snapshot = cached.snapshot.ordered()
            lastUpdated = cached.receivedAt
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
        streamTask = Task { [weak self] in await self?.runStream() }
    }

    func stop() {
        if isPreview { return }
        streamTask?.cancel()
        streamTask = nil
        socket?.close()
        socket = nil
        if let relay = credentials.relay { RelayProxy.proxy(for: relay).reset() }
        if connection == .connected { set(.reconnecting) }
    }

    /// Retry now instead of waiting out the backoff. An attempt already under way is left to finish.
    func reconnect() {
        guard !isPreview, client != nil else { return }
        guard streamTask != nil else { return start() }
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
        onSnapshot = nil; onEvent = nil; onConnect = nil; onConnection = nil; onUnauthorized = nil; onCredentials = nil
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
        // Jittered, so phones dropped together by a relay deploy don't all redial at the same instant.
        var retry = ReconnectBackoff(base: 1, cap: 30)
        let log = ConnectionLog.shared
        log.add("connecting", mac: name, detail: routeLabel)
        while !Task.isCancelled, let client {
            var closed: String?
            do {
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
                        didConnect(s)
                    }
                    handle(m)
                }
            } catch RemoteError.unauthorized {
                log.add("the Mac no longer knows this iPhone", mac: name, kind: .fail)
                streamTask = nil
                onUnauthorized?(self)
                return
            } catch {
                lastError = error.localizedDescription
                closed = socket?.closeInfo
            }
            relayOffline = await client.lastOffline
            let wasUp = connection == .connected
            socket?.close()
            socket = nil
            if Task.isCancelled { return }
            failures += 1
            set(failures < 3 ? .reconnecting : .offline)
            await client.forgetBase()
            let delay = retry.next()
            log.add(wasUp ? "stream dropped" : "can't connect", mac: name,
                    detail: [lastError, closed, "retry in \(Int(delay.rounded())) s"].compactMap { $0 }.joined(separator: " · "),
                    kind: .fail)
            let wait = Task { _ = try? await Task.sleep(for: .seconds(delay)) }
            backoff = wait
            await wait.value
            backoff = nil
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

    private func didConnect(_ s: StreamSocket) {
        failures = 0
        lastError = nil
        relayOffline = nil
        set(.connected)
        if let client {
            Task {
                activePath = await client.path
                ConnectionLog.shared.add("connected", mac: name, detail: activePath == .relay ? "via relay" : "direct", kind: .ok)
            }
        }
        if watchingSystem {
            Task { try? await s.send(WSClientMessage(type: .watchSystem)) }
        }
        onConnect?(self, s)
    }

    private func handle(_ m: WSServerMessage) {
        switch m {
        case .snapshot(let snap):
            // Older Macs send accounts in discovery order; every list here uses `ProfileOrder`.
            let s = snap.ordered()
            snapshot = s
            lastUpdated = Date()
            if Date().timeIntervalSince(lastCacheWrite) > 5 {
                lastCacheWrite = Date()
                let at = lastUpdated ?? Date(), key = key
                Task.detached(priority: .utility) { SnapshotCache.save(s, receivedAt: at, key: key) }
            }
            onSnapshot?(self)
        case .system(let h):
            // The first reading after watching carries the full history; later ones add their newest point.
            if h.history.count > 1 || system == nil {
                system = h
            } else {
                var n = h
                n.history = Array(((system?.history ?? []) + h.history).suffix(360))
                system = n
            }
        case .messages, .work, .job:
            onEvent?(self, m)
        case .pong:
            break
        }
    }

    func send(_ m: WSClientMessage) {
        guard let socket, connection == .connected else { return }
        Task { try? await socket.send(m) }
    }

    // MARK: System health

    func watchSystem() {
        watchingSystem = true
        send(WSClientMessage(type: .watchSystem))
    }

    func unwatchSystem() {
        watchingSystem = false
        send(WSClientMessage(type: .unwatchSystem))
    }

    // MARK: Status

    func refreshStatus() async {
        guard !isPreview, let client, let s = try? await client.status() else { return }
        bridgeStatus = s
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
