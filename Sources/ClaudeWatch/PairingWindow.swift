import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI
import WatchBridge
import WatchCore

/// "Pair iPhone…": a QR code the Session Watch iPhone app scans, plus the paired devices with Revoke.
/// Shown as the main window's iPhone section (`embedded`).
struct PairingWindow: View {
    var embedded = false
    @EnvironmentObject var model: WatchModel
    @State private var payload: PairingPayload?
    @State private var opened = Date()
    @State private var devices: [Device] = []
    @State private var addingKey = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            VStack(alignment: .leading, spacing: 14) {
                Text("Pair iPhone").font(.title2.bold())
                if let bridge = model.bridge {
                    content(bridge, now: ctx.date)
                } else {
                    Text("The iPhone bridge is off. Turn it on in Settings › iPhone bridge, then restart Session Watch.")
                        .foregroundStyle(.secondary)
                    if embedded { Button("Open Settings") { model.section = .settings } }
                }
            }
            .padding(20)
            .frame(width: embedded ? nil : 460)
            .frame(maxWidth: embedded ? 640 : nil, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { refresh(); newCode() }
        .onDisappear { model.bridge?.server.pairing.close() }
        .onReceive(model.$bridgeTick) { _ in refresh() }
    }

    @ViewBuilder
    func content(_ bridge: BridgeController, now: Date) -> some View {
        let left = max(0, PairingGate.lifetime - now.timeIntervalSince(opened))
        let open = bridge.server.pairing.isOpen && left > 0
        HStack(alignment: .top, spacing: 18) {
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(.white)
                if open, let payload, let img = Self.qr(payload) {
                    Image(nsImage: img).interpolation(.none).resizable().padding(10)
                } else {
                    Button("New code") { newCode() }
                }
            }
            .frame(width: 200, height: 200)
            VStack(alignment: .leading, spacing: 8) {
                Text("In Session Watch on your iPhone, tap Pair and scan this code. Both devices must be on your tailnet.")
                    .fixedSize(horizontal: false, vertical: true)
                if open, let payload {
                    Text(payload.code).font(.system(size: 30, weight: .semibold, design: .monospaced))
                    Text("Code expires in \(Int(left))s").foregroundStyle(.secondary).font(.caption)
                    Text("Manual entry: \(payload.hosts.first ?? "127.0.0.1") · port \(String(payload.port))")
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                } else {
                    Text("The code expired or was used.").foregroundStyle(.secondary)
                }
                Button("New code") { newCode() }
            }
        }
        if bridge.server.boundHosts.allSatisfy({ $0 == "127.0.0.1" }) && bridge.relayStatus != .connected {
            Label("The relay isn't connected and neither is Tailscale, so only the Simulator can pair.", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange).font(.callout)
        }
        Divider()
        Text("Paired devices").font(.headline)
        if devices.isEmpty {
            Text("None yet").foregroundStyle(.secondary)
        }
        if !devices.isEmpty {
            pushStatus(bridge.pusher)
            HStack {
                Button(bridge.pusher.isConfigured ? "Change push key…" : "Set up push…") { addingKey = true }
                if bridge.pusher.isConfigured {
                    Button("Send a test notification") { bridge.sendTestPush() }
                }
            }
            .sheet(isPresented: $addingKey) { PushKeySheet(bridge: bridge) }
        }
        ForEach(devices) { d in
            HStack {
                Image(systemName: "iphone")
                VStack(alignment: .leading) {
                    Text(d.name)
                    Text("Paired \(d.createdAt.formatted(date: .abbreviated, time: .shortened))"
                         + (d.lastSeenAt.map { " · seen \(Fmt.ago($0))" } ?? "")
                         + (d.apnsToken == nil || !bridge.pusher.isConfigured ? " · no push" : " · push on"))
                        .font(.caption).foregroundStyle(.secondary)
                    Text(Self.versionLine(d.client)).font(.caption).foregroundStyle(.secondary)
                    if WireProtocol.hint(phone: d.client?.protocolVersion, mac: WireProtocol.current) == .updatePhone {
                        Label("Update Session Watch on this iPhone", systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.orange)
                            .help("This iPhone's app speaks protocol \(d.client?.protocolVersion ?? WireProtocol.unversioned); "
                                  + "this Mac speaks \(WireProtocol.current). It keeps working, but newer features won't show.")
                    }
                }
                Spacer()
                Button("Revoke", role: .destructive) { bridge.server.revoke(deviceId: d.id); refresh() }
            }
        }
        if let last = bridge.server.audit.last {
            Text("Last remote action: \(last.text), \(Fmt.ago(last.at))").font(.caption).foregroundStyle(.secondary)
        }
    }

    /// Without Apple's push key nothing reaches a locked phone: no alerts, and a Live Activity that stands still.
    @ViewBuilder private func pushStatus(_ pusher: Pusher) -> some View {
        if !pusher.isConfigured {
            Label("Push is off: \(pusher.keyProblem ?? "no push key added"). While the iPhone is locked it gets no notifications "
                  + "and its Live Activity doesn't update.",
                  systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange).font(.callout).fixedSize(horizontal: false, vertical: true)
        } else if let e = pusher.lastError {
            Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout)
        } else if let at = pusher.lastDeliveredAt {
            Text("Last push taken by Apple \(Fmt.ago(at))").font(.caption).foregroundStyle(.secondary)
        }
    }

    func newCode() {
        guard let bridge = model.bridge else { return }
        payload = bridge.openPairing()
        opened = Date()
    }

    func refresh() { devices = model.bridge?.server.devices.all ?? [] }

    /// "App 1.3 (202610080636) · protocol 2", or a note that the app is too old to say.
    static func versionLine(_ c: ClientInfo?) -> String {
        guard let c else { return "App version unknown (an older build, or not seen since this Mac updated)" }
        return "App \(c.label) · protocol \(c.protocolVersion.map(String.init) ?? "?")"
    }

    static func qr(_ payload: PairingPayload) -> NSImage? {
        guard let data = try? WireCoder.encoder.encode(payload) else { return nil }
        let f = CIFilter.qrCodeGenerator()
        f.message = data
        f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        let rep = NSCIImageRep(ciImage: out)
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        return img
    }
}
