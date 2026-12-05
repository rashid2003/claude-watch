import SwiftUI
import UIKit
import WatchProtocol

/// Scan the QR code from "Pair iPhone…" on the Mac, or type host, port and code (needed in the Simulator).
/// With `adding`, a sheet from the Mac tab that pairs one more Mac.
struct PairingView: View {
    @Environment(RemoteStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    var adding = false
    /// Never through our relay: pair and connect over Tailscale / the local network only.
    @State private var localOnly = false
    @State private var host = ""
    @State private var port = "7433"
    @State private var code = ""
    @State private var busy = false
    @State private var error: String?
    @State private var scanned: PairingPayload?
    @FocusState private var focus: Field?

    private enum Field { case host, port, code }
    private let hasCamera = QRScanner.isAvailable
    @ScaledMetric(relativeTo: .subheadline) private var labelWidth: CGFloat = 40

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(adding ? "add another mac" : "pair with your mac").font(Theme.monoBold)
                        Text(adding ? "On the other Mac open Session Watch → iPhone and scan its code. Your Macs stay paired; the lists show them all."
                             : "On the Mac open Session Watch → iPhone and scan the code. It connects through the Session Watch relay; Tailscale is optional.")
                            .font(Theme.monoSmall)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 10)

                    Divider()
                    SectionTitle("scan")
                    QRScanner { handleScan($0) }
                        .frame(height: hasCamera ? 260 : 80)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.clay.opacity(0.6)))
                    if let scanned {
                        StatusLine(ok: true, text: "found \(scanned.macName)" + (knows(scanned) ? " · already paired, pairing again replaces it" : ""))
                            .padding(.top, 6)
                    }
                    Toggle(isOn: $localOnly) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("local only")
                            Text("tailscale / local network · never our relay").font(Theme.monoTiny).foregroundStyle(.secondary)
                        }
                    }
                    .font(Theme.monoSmall)
                    .tint(Theme.clay)
                    .padding(.top, 8)

                    Divider().padding(.top, 12)
                    SectionTitle("or enter manually")
                    VStack(alignment: .leading, spacing: 8) {
                        field("host", focus: .host) {
                            TextField("my-mac.tail1234.ts.net, 100.x.y.z", text: $host)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        field("port", focus: .port) {
                            TextField("7433", text: $port).keyboardType(.numberPad)
                        }
                        field("code", focus: .code) {
                            TextField("6 digits", text: $code)
                                .keyboardType(.numberPad)
                                .textContentType(.oneTimeCode)
                                .onChange(of: code) { _, v in code = String(v.filter(\.isNumber).prefix(6)) }
                        }
                        Text("several hosts: separate with commas; the first that answers wins")
                            .font(Theme.monoTiny)
                            .foregroundStyle(.secondary)
                    }

                    HStack {
                        if let error {
                            Text("✗ " + error)
                                .font(Theme.monoSmall)
                                .foregroundStyle(Theme.red)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        if busy {
                            LoadingLine(text: "pairing…").frame(minHeight: 44)
                        } else {
                            Button("↵ pair") {
                                let hosts = host.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                                Task { await pair(hosts: hosts, port: Int(port) ?? 7433, code: code) }
                            }
                            .buttonStyle(.clay)
                            .fixedSize()
                            .disabled(host.trimmingCharacters(in: .whitespaces).isEmpty || code.count != 6 || Int(port) == nil)
                        }
                    }
                    .padding(.top, 14)

                    if !adding {
                    Divider().padding(.top, 18)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("no mac handy?").foregroundStyle(.secondary)
                            Button {
                                focus = nil
                                Haptics.send()
                                withAnimation(.easeInOut(duration: 0.3)) { store.enterDemo() }
                            } label: {
                                Text("› try demo").frame(minHeight: 36)
                            }
                            .buttonStyle(LinkButtonStyle(color: Theme.clay, font: Theme.monoSmall.weight(.semibold)))
                            .disabled(busy)
                            .accessibilityHint("Shows the app with sample accounts and chats")
                        }
                        Text("sample accounts and chats · nothing is sent anywhere · exit from the mac tab")
                            .font(Theme.monoTiny)
                            .foregroundStyle(.secondary)
                    }
                    .font(Theme.monoSmall)
                    .padding(.top, 8)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .screenBackground()
            #if DEBUG
            // Development: pair the Simulator in one go (SIMCTL_CHILD_SW_PAIR='{"v":1,"macName":…}', the QR's JSON).
            .task { if let qr = ProcessInfo.processInfo.environment["SW_PAIR"] { handleScan(qr) } }
            #endif
            .scrollDismissesKeyboard(.interactively)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 6) {
                        Text("✻").foregroundStyle(Theme.clay)
                        Text("session-watch")
                    }
                    .font(Theme.monoTitle)
                }
                if adding {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }.disabled(busy)
                    }
                }
            }
        }
    }

    private func field<F: View>(_ label: String, focus f: Field, @ViewBuilder _ content: () -> F) -> some View {
        HStack(spacing: 8) {
            Text(label).foregroundStyle(.secondary).fixedSize().frame(minWidth: labelWidth, alignment: .leading)
            content().focused($focus, equals: f)
        }
        .fieldBox(focused: focus == f)
    }

    private func handleScan(_ text: String) {
        guard !busy else { return }
        guard let p = try? WireCoder.decoder.decode(PairingPayload.self, from: Data(text.utf8)) else {
            error = "That QR code isn't a ClaudeWatch pairing code."
            return
        }
        scanned = p
        host = p.hosts.joined(separator: ", ")
        port = String(p.port)
        code = p.code
        Task { await pair(hosts: p.hosts, port: p.port, code: p.code, relay: localOnly ? nil : p.relay) }
    }

    /// This phone already has a pairing with the Mac in the code.
    private func knows(_ p: PairingPayload) -> Bool {
        store.macs.contains { m in
            (p.macId != nil && m.credentials.macId == p.macId) || (p.relay != nil && m.credentials.relay?.macId == p.relay?.macId)
        }
    }

    private func pair(hosts: [String], port: Int, code: String, relay: RelayInfo? = nil) async {
        busy = true
        error = nil
        focus = nil
        defer { busy = false }
        do {
            var creds = try await RemoteClient.pair(hosts: hosts, port: port, code: code,
                                                    deviceName: UIDevice.current.name, relay: relay)
            if localOnly { creds.via = .direct }   // learns the relay later, but never uses it
            store.didPair(creds)
            if adding { dismiss() }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

#Preview {
    PairingView()
        .environment(RemoteStore(preview: nil, connection: .offline))
        .tint(Theme.clay)
}
