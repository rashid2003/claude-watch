import Foundation
import Network
import WatchProtocol

/// Lets URLSession reach a Mac through the relay as if it were a plain HTTP server: an in-app
/// listener on 127.0.0.1, where every accepted connection becomes one end-to-end encrypted relay
/// stream to the Mac's bridge. RemoteClient then needs nothing relay-specific beyond the base URL.
///
/// One proxy (and listener) per Mac's relay room, so several paired Macs stream at the same time.
final class RelayProxy: @unchecked Sendable {
    private static let registryLock = NSLock()
    nonisolated(unsafe) private static var rooms: [String: RelayProxy] = [:]

    /// The proxy for this Mac's room (made on first use).
    static func proxy(for info: RelayInfo) -> RelayProxy {
        registryLock.withLock {
            let id = info.url + "|" + info.macId + "|" + info.macKey
            if let p = rooms[id] { return p }
            let p = RelayProxy(info: info)
            rooms[id] = p
            return p
        }
    }

    /// Drops every room's listener and streams (the app went to the background).
    static func resetAll() {
        for p in registryLock.withLock({ Array(rooms.values) }) { p.reset() }
    }

    private let queue = DispatchQueue(label: "relay.proxy")
    private let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg)
    }()
    private let info: RelayInfo
    private var listener: NWListener?
    private var port: UInt16?
    private var pipes: [ObjectIdentifier: RelayPipe] = [:]
    private var _lastError: String?
    private var _lastReason: String?
    private var _lastOffline: RelayOffline?

    private init(info: RelayInfo) { self.info = info }

    /// Why the last stream couldn't reach the Mac ("Your Mac is asleep since 23:13. …"), for error messages.
    var lastError: String? { queue.sync { _lastError } }
    /// The relay's own words for it (close reason or transport error), for the connection log.
    var lastReason: String? { queue.sync { _lastReason } }
    /// Set when the relay said the Mac isn't connected to it: then that is the answer, whatever else fails.
    var lastOffline: RelayOffline? { queue.sync { _lastOffline } }

    /// `http://127.0.0.1:<port>` for this room, starting (or restarting, after iOS suspended it) the listener.
    func baseURL() async throws -> URL {
        let bound: UInt16 = try await withCheckedThrowingContinuation { c in
            queue.async { [self] in
                // A listener iOS tore down while suspended can linger without failing; only reuse a ready one.
                if let port, let l = listener, l.state == .ready { return c.resume(returning: port) }
                stopLocked()
                startLocked(c)
            }
        }
        return URL(string: "http://127.0.0.1:\(bound)")!
    }

    /// Drops the listener and open streams so the next request starts fresh (after a failure or suspension).
    func reset() { queue.async { [self] in stopLocked() } }

    private func stopLocked() {
        listener?.cancel()
        listener = nil
        port = nil
        pipes.values.forEach { $0.close() }
        pipes = [:]
    }

    private func startLocked(_ c: CheckedContinuation<UInt16, Error>) {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        params.acceptLocalOnly = true
        let l: NWListener
        do { l = try NWListener(using: params) } catch { return c.resume(throwing: error) }
        var resumed = false
        l.stateUpdateHandler = { [weak self, weak l] state in
            guard let self, let l else { return }
            switch state {
            case .ready:
                port = l.port?.rawValue
                if !resumed, let port { resumed = true; c.resume(returning: port) }
            case .failed(let e):
                if listener === l { listener = nil; port = nil }
                if !resumed { resumed = true; c.resume(throwing: e) }
            case .cancelled:
                if listener === l { listener = nil; port = nil }
                if !resumed { resumed = true; c.resume(throwing: CancellationError()) }
            default: break
            }
        }
        l.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
        listener = l
        l.start(queue: queue)
    }

    private func accept(_ local: NWConnection) {
        let info = info
        Task { [self] in
            do {
                let (ws, channel) = try await RelayStream.dial(info, session: session)
                let pipe = RelayPipe(socket: ws, local: local, channel: channel)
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
                    _lastError = nil
                    _lastReason = nil
                    _lastOffline = nil
                    pipes[id] = pipe
                    local.start(queue: queue)
                }
            } catch {
                let raw = (error as? RelayPipeError)?.errorDescription ?? error.localizedDescription
                queue.async { [self] in
                    _lastError = Self.describe(error)
                    _lastReason = raw
                    _lastOffline = RelayOffline(reason: raw)
                }
                local.cancel()
            }
        }
    }

    private static func describe(_ error: Error) -> String {
        guard let why = (error as? RelayPipeError)?.errorDescription else { return error.localizedDescription }
        if let off = RelayOffline(reason: why) { return off.message() }
        if why == "mac did not answer" {
            return "Your Mac didn't answer through the relay. It may have just gone to sleep or lost its network."
        }
        return why
    }
}
