import CryptoKit
import Foundation
import Network
import WatchProtocol

/// This Mac's relay identity, created once and kept in `relay.json` (0600).
public struct RelayIdentity: Codable, Sendable, Equatable {
    public var macId: String       // 26 chars of lowercase base32: the relay room
    public var macSecret: String   // proves to the relay that this is that room's Mac
    public var staticKey: String   // X25519 private key, base64

    public static func loadOrCreate(at url: URL) throws -> RelayIdentity {
        if let data = try? Data(contentsOf: url), let id = try? JSONDecoder().decode(RelayIdentity.self, from: data),
           (try? id.privateKey) != nil {
            return id
        }
        let id = RelayIdentity(macId: base32(random(16)),
                               macSecret: random(32).base64EncodedString().replacingOccurrences(of: "+", with: "-")
                                   .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: ""),
                               staticKey: Curve25519.KeyAgreement.PrivateKey().rawRepresentation.base64EncodedString())
        try JSONEncoder().encode(id).write(to: url, options: .atomic)
        chmod(url.path, 0o600)
        return id
    }

    public var privateKey: Curve25519.KeyAgreement.PrivateKey {
        get throws { try .init(rawRepresentation: Data(base64Encoded: staticKey) ?? Data()) }
    }

    /// What goes in the pairing QR.
    public func info(url: String) -> RelayInfo? {
        guard let key = try? privateKey else { return nil }
        return RelayInfo(url: url, macId: macId, macKey: key.publicKey.rawRepresentation.base64EncodedString())
    }

    private static func random(_ n: Int) -> Data {
        var b = [UInt8](repeating: 0, count: n)
        _ = SecRandomCopyBytes(kSecRandomDefault, n, &b)
        return Data(b)
    }

    static func base32(_ data: Data) -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz234567")
        var out = "", buffer = 0, bits = 0
        for byte in data {
            buffer = (buffer << 8) | Int(byte); bits += 8
            while bits >= 5 { out.append(alphabet[(buffer >> (bits - 5)) & 31]); bits -= 5 }
        }
        if bits > 0 { out.append(alphabet[(buffer << (5 - bits)) & 31]) }
        return out
    }
}

/// Keeps this Mac reachable through the relay: holds the control socket open and, for every phone
/// stream the relay announces, dials a data socket and pipes it to the bridge on 127.0.0.1.
/// The bridge itself is unchanged; through here a phone looks like a loopback client.
public final class RelayConnector: @unchecked Sendable {
    public enum Status: Equatable, Sendable {
        case off, connecting, connected
        case failed(String)
    }

    /// How the control socket is kept honest. The defaults suit the real relay; tests shrink them.
    public struct Timing: Sendable {
        public var pingEvery: TimeInterval = 20
        public var connectTimeout: TimeInterval = 15
        public var silenceTimeout: TimeInterval = 50
        /// How often the watchdog looks at the socket.
        public var tick: TimeInterval = 5
        public var backoffBase: TimeInterval = 1
        public var backoffCap: TimeInterval = 15
        /// The wait after another copy of this Mac's identity took over the room.
        public var replacedDelay: TimeInterval = 60
        public init() {}
    }

    public let identity: RelayIdentity
    public let url: String
    private let localPort: UInt16
    private let key: Curve25519.KeyAgreement.PrivateKey
    private let session: URLSession
    private let timing: Timing
    private let queue = DispatchQueue(label: "relay.connector")
    private var control: URLSessionWebSocketTask?
    private var pipes: [ObjectIdentifier: RelayPipe] = [:]
    private var running = false
    private var backoff: ReconnectBackoff
    private var liveness: RelayLiveness
    /// Bumped for every new control socket (and on stop): callbacks from an older one are ignored.
    private var generation = 0
    /// The Mac's network: back after a sleep, or another Wi-Fi. Dials at once instead of waiting out a backoff.
    private var path: NWPathMonitor?
    private var network: String?
    public private(set) var status: Status = .off { didSet { if status != oldValue { onStatus?(status) } } }
    public var onStatus: ((Status) -> Void)?
    public var maxStreams = 32

    public init(url: String, identity: RelayIdentity, localPort: UInt16, timing: Timing = Timing()) throws {
        self.url = url; self.identity = identity; self.localPort = localPort; self.timing = timing
        key = try identity.privateKey
        backoff = ReconnectBackoff(base: timing.backoffBase, cap: timing.backoffCap)
        liveness = RelayLiveness(pingEvery: timing.pingEvery, connectTimeout: timing.connectTimeout,
                                 silenceTimeout: timing.silenceTimeout)
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        cfg.waitsForConnectivity = true
        session = URLSession(configuration: cfg)
    }

    public var info: RelayInfo? { identity.info(url: url) }
    public var streamCount: Int { queue.sync { pipes.count } }

    public func start() {
        queue.async { [self] in
            guard !running else { return }
            running = true
            backoff.reset()
            connect()
            watchNetwork()
        }
    }

    public func stop() {
        queue.async { [self] in
            running = false
            generation += 1
            control?.cancel(with: .goingAway, reason: nil)
            control = nil
            pipes.values.forEach { $0.close() }
            pipes = [:]
            status = .off
        }
    }

    /// Going to sleep (or otherwise away for a while): tells the relay why on the control socket, so phones that try
    /// meanwhile hear "asleep since …" instead of a bare "offline", then stops like `stop()`. `done` runs once the
    /// frame went out, or failed to (call `start()` to come back). Older relays ignore the frame.
    public func goAway(_ why: String, done: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            let task = control
            let connected = status == .connected
            running = false
            generation += 1
            pipes.values.forEach { $0.close() }
            pipes = [:]
            status = .off
            control = nil
            guard let task, connected,
                  let frame = try? JSONSerialization.data(withJSONObject: ["t": "away", "why": why]) else {
                task?.cancel(with: .goingAway, reason: nil)
                return done()
            }
            task.send(.string(String(decoding: frame, as: UTF8.self))) { _ in
                task.cancel(with: .goingAway, reason: nil)
                done()
            }
        }
    }

    // MARK: Network

    private func watchNetwork() {
        path?.cancel()
        network = nil
        let m = NWPathMonitor()
        path = m
        m.pathUpdateHandler = { [weak self] p in self?.networkIs(Self.describe(p), monitor: m) }
        m.start(queue: queue)
    }

    /// What matters of a path: up or not, and over which real interfaces (VPN tunnels come and go).
    static func describe(_ p: NWPath) -> String? {
        guard p.status == .satisfied else { return nil }
        return p.availableInterfaces.map(\.name).filter { !$0.hasPrefix("utun") }.sorted().joined(separator: ",")
    }

    private func networkIs(_ now: String?, monitor: NWPathMonitor) {
        guard running, monitor === path else { return monitor.cancel() }
        let before = network
        network = now ?? ""   // "" = down; nil = not told yet
        guard let now, let before, before != now else { return }
        redial()
    }

    /// Drops the control socket, which belongs to a network that's gone, and dials again now.
    func redial() {
        control?.cancel(with: .goingAway, reason: nil)
        backoff.reset()
        connect()
    }

    // MARK: Control socket

    private func request(_ url: URL) -> URLRequest {
        var r = URLRequest(url: url)
        r.setValue("Bearer \(identity.macSecret)", forHTTPHeaderField: "Authorization")
        return r
    }

    private func connect() {
        guard running, let url = RelayInfo(url: url, macId: identity.macId, macKey: "").controlURL else {
            status = .failed("Bad relay address."); return
        }
        generation += 1
        let gen = generation
        status = .connecting
        let task = session.webSocketTask(with: request(url))
        control = task
        task.resume()
        liveness.opened(at: Date())
        Task { await listen(task, gen) }
        ping(task, gen)
        watch(gen)
    }

    private func listen(_ task: URLSessionWebSocketTask, _ gen: Int) async {
        do {
            while true {
                let msg = try await task.receive()
                queue.async { [self] in
                    guard gen == generation else { return }
                    liveness.heard(at: Date())   // pongs too: they are what proves the socket alive
                    if status != .connected { status = .connected; backoff.reset() }
                    guard case .string(let text) = msg,
                          let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: String] else { return }
                    if obj["t"] == "open", let sid = obj["sid"] { openStream(sid) }
                }
            }
        } catch {
            queue.async { [self] in
                guard gen == generation, running else { return }
                let why = RelayStream.closeError(task)?.errorDescription ?? error.localizedDescription
                // Another copy of this Mac's identity took over the room: back off instead of fighting it.
                let replaced = task.closeCode.rawValue == 4409 || why.contains("replaced")
                reconnect(why, replaced: replaced)
            }
        }
    }

    /// The watchdog: a socket that never finishes its upgrade, or stops answering pings without
    /// closing (both seen across a relay deploy), would otherwise hold the Mac off the relay for good.
    private func watch(_ gen: Int) {
        queue.asyncAfter(deadline: .now() + timing.tick) { [weak self] in
            guard let self, gen == generation, running, let task = control else { return }
            switch liveness.tick(now: Date()) {
            case .wait: break
            case .ping: ping(task, gen)
            case .reconnect(let why): return reconnect(why, replaced: false)
            }
            watch(gen)
        }
    }

    /// The relay answers `{"t":"ping"}` itself without waking up; the first pong also marks us connected.
    private func ping(_ task: URLSessionWebSocketTask, _ gen: Int) {
        task.send(.string(#"{"t":"ping"}"#)) { [weak self] error in
            guard error != nil, let self else { return }
            // A failed send means the socket is gone; cancelling ends `listen`, which reconnects.
            queue.async { if gen == self.generation { task.cancel(with: .goingAway, reason: nil) } }
        }
    }

    /// Drops the current control socket and dials again after a backoff with jitter.
    private func reconnect(_ why: String, replaced: Bool) {
        generation += 1   // late callbacks from the dropped socket are ignored from here on
        control?.cancel(with: .goingAway, reason: nil)
        control = nil
        status = .failed(why)
        let wait = backoff.next()
        let delay = replaced ? max(timing.replacedDelay, wait) : wait
        let gen = generation
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, gen == generation, running else { return }
            connect()
        }
    }

    // MARK: Streams

    private func openStream(_ sid: String) {
        guard pipes.count < maxStreams, let url = RelayInfo(url: url, macId: identity.macId, macKey: "").dataURL(sid: sid) else { return }
        let task = session.webSocketTask(with: request(url))
        task.maximumMessageSize = 2 << 20
        task.resume()
        Task { [self] in
            do {
                let channel = try await RelayStream.answer(task, staticKey: key)
                let local = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: localPort)!, using: .tcp)
                let pipe = RelayPipe(socket: task, local: local, channel: channel)
                let id = ObjectIdentifier(pipe)
                pipe.onClose = { [weak self] in self?.queue.async { self?.pipes[id] = nil } }
                local.stateUpdateHandler = { state in
                    switch state {
                    case .ready: pipe.run()
                    case .failed, .cancelled: pipe.close()
                    default: break
                    }
                }
                queue.async { [self] in
                    guard running else { return pipe.close() }
                    pipes[id] = pipe
                    local.start(queue: queue)
                }
            } catch {
                task.cancel(with: .normalClosure, reason: nil)
            }
        }
    }
}
