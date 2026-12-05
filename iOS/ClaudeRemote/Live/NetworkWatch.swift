import Foundation
import Network
import WatchProtocol

/// Watches the phone's network (`NWPathMonitor`, design doc 4.7): on a real change (Wi-Fi ↔ cellular, VPN or Tailscale
/// up/down, back from no network) every Mac link reconnects at once, without waiting out its backoff or a heartbeat,
/// and orders its routes for the new network.
@MainActor
final class NetworkWatch {
    static let shared = NetworkWatch()

    /// The network now (`.other` until the first reading).
    private(set) var network: LiveRoutes.Network = .other
    private var signature: String?
    private var started = false
    private let monitor = NWPathMonitor()
    private var observers: [UUID: (LiveRoutes.Network) -> Void] = [:]

    func start() {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { [weak self] path in
            let net = Self.network(path)
            let sig = Self.signature(path)
            Task { @MainActor in self?.update(net, sig) }
        }
        monitor.start(queue: DispatchQueue(label: "network-watch", qos: .utility))
    }

    /// Called on every real change while satisfied. Keep the token; `remove` it when done.
    func observe(_ f: @escaping (LiveRoutes.Network) -> Void) -> UUID {
        let id = UUID()
        observers[id] = f
        return id
    }

    func remove(_ id: UUID) { observers[id] = nil }

    private func update(_ net: LiveRoutes.Network, _ sig: String) {
        let old = signature, oldNet = network
        signature = sig
        network = net
        guard let old, old != sig else { return }   // the first reading isn't a change
        ConnectionLog.shared.add("network: \(Self.name(oldNet)) → \(Self.name(net))", detail: sig)
        guard net != .none else { return }
        for f in observers.values { f(net) }
    }

    private nonisolated static func network(_ p: NWPath) -> LiveRoutes.Network {
        guard p.status == .satisfied else { return .none }
        if p.usesInterfaceType(.wifi) { return .wifi }
        if p.usesInterfaceType(.wiredEthernet) { return .wired }
        if p.usesInterfaceType(.cellular) { return .cellular }
        return .other
    }

    /// What counts as a change: reachability and which kinds of interface carry traffic (a VPN shows as `other`).
    private nonisolated static func signature(_ p: NWPath) -> String {
        let kinds: [(NWInterface.InterfaceType, String)] = [(.wifi, "wifi"), (.cellular, "cell"), (.wiredEthernet, "wired"), (.other, "vpn")]
        let used = kinds.filter { p.usesInterfaceType($0.0) }.map(\.1).joined(separator: "+")
        return "\(p.status == .satisfied ? "up" : "down") \(used.isEmpty ? "-" : used)"
    }

    private static func name(_ n: LiveRoutes.Network) -> String {
        switch n {
        case .wifi: "wi-fi"
        case .wired: "wired"
        case .cellular: "cellular"
        case .other: "other"
        case .none: "no network"
        }
    }
}
