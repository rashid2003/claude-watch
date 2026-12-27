import SwiftUI
import UserNotifications
import WatchProtocol

/// The Mac tab. One Mac: its connection, health, notification preferences and unpairing, as before. Several Macs: a
/// list of them (each opens that Mac's screen). Then "add a mac", the buddy, and the app lock.
struct MacView: View {
    @Environment(RemoteStore.self) private var store
    @Environment(AppLock.self) private var lock
    @State private var adding = false
    var scrollToTop = 0

    var body: some View {
        @Bindable var lock = lock
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                StatusStrip(section: store.hasSeveralMacs ? "macs" : "mac")
                Divider()
                if store.hasSeveralMacs {
                    MacListSection()
                } else if let m = store.macs.first {
                    MacSections(mac: m)
                }

                if !store.isDemo {
                    Divider()
                    Button { adding = true } label: {
                        HStack(spacing: 6) {
                            Text("+").foregroundStyle(Theme.clay)
                            Text("add a mac")
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: 40)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .font(Theme.mono)
                    .accessibilityHint("Pairs this iPhone with another Mac as well")
                    Text("see and answer chats on several macs · each keeps its own accounts")
                        .font(Theme.monoTiny).foregroundStyle(.secondary).padding(.leading, 14).padding(.bottom, 8)

                    Divider()
                    NavigationLink(value: ConnectionLogRoute()) {
                        HStack(spacing: 6) {
                            Text("▸").foregroundStyle(Theme.clay)
                            Text("connection log")
                            Spacer(minLength: 0)
                            Text("›").foregroundStyle(.secondary)
                        }
                        .frame(minHeight: 40)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .font(Theme.mono)
                    .accessibilityHint("How this iPhone tried to reach each Mac, and why it couldn't")
                    Text("how this iphone tried to reach each mac · copy it into a bug report")
                        .font(Theme.monoTiny).foregroundStyle(.secondary).padding(.leading, 14).padding(.bottom, 8)
                }

                Divider()
                BuddySettingsRows()

                Divider()
                SectionTitle("security")
                Toggle(isOn: $lock.enabled) {
                    HStack(spacing: 6) {
                        Text("▸").foregroundStyle(Theme.clay).fixedSize()
                        Text("require face id")
                    }
                }
                .frame(minHeight: 40)
                .font(Theme.monoSmall)
                .tint(Theme.clay)
                Text("asked on open, before allowing a shell command, and before a new chat")
                    .font(Theme.monoTiny)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 14)
                    .padding(.bottom, 10)

                if store.isDemo {
                    Divider()
                    demoRow
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .scrollToTop(on: scrollToTop)
        .dockClearance()
        .screenBackground()
        .navigationTitle("mac")
        .remoteHeader()
        .refreshable { await store.refreshStatus() }
        .navigationDestination(for: MacScreenRoute.self) { r in
            if let m = store.mac(key: r.key) { MacDetailView(mac: m) }
        }
        .navigationDestination(for: ConnectionLogRoute.self) { _ in ConnectionLogView() }
        .sheet(isPresented: $adding) { PairingView(adding: true) }
    }

    /// In the in-app demo: what it is, and the way back to pairing.
    private var demoRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Badge(text: "demo", color: Theme.clay)
                Text("sample data · nothing reaches a mac").font(Theme.monoSmall).foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Button {
                withAnimation(.easeInOut(duration: 0.3)) { store.exitDemo() }
            } label: {
                Text("› exit demo").frame(minHeight: 36)
            }
            .buttonStyle(LinkButtonStyle(color: Theme.clay, font: Theme.mono))
            .accessibilityHint("Goes back to the pairing screen")
        }
        .padding(.vertical, 10)
    }
}

struct MacScreenRoute: Hashable { let key: String }

/// Every paired Mac: name, link, when it was last heard from, and what waits on you there.
private struct MacListSection: View {
    @Environment(RemoteStore.self) private var store

    var body: some View {
        SectionTitle(title: "paired macs", count: store.macs.count) { EmptyView() }
        TimelineView(.periodic(from: .now, by: 15)) { ctx in
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(store.macs.enumerated()), id: \.element.key) { i, m in
                    NavigationLink(value: MacScreenRoute(key: m.key)) { row(m, first: i == 0, now: ctx.date) }
                        .buttonStyle(.row)
                        .foregroundStyle(.primary)
                }
            }
        }
        .padding(.bottom, 6)
    }

    private func row(_ m: MacLink, first: Bool, now: Date) -> some View {
        let snap = m.snapshot
        let asks = snap?.prompts.count ?? 0
        let accounts = snap?.accounts.count ?? 0
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                ConnectionDot(connection: m.connection)
                Text(m.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if asks > 0 { Badge(text: "\(asks) needs you", color: Theme.clay) }
                Text("›").foregroundStyle(.secondary)
            }
            .font(Theme.mono)
            Text([Theme.label(m.connection),
                  m.connection == .connected ? nil : "seen " + Fmt.ago(m.lastUpdated, now: now),
                  "\(accounts) account\(accounts == 1 ? "" : "s")",
                  first ? "lock screen" : nil].compactMap { $0 }.joined(separator: " · "))
                .font(Theme.monoTiny)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.leading, 14)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// One Mac's own screen, from the list of Macs.
struct MacDetailView: View {
    @Environment(RemoteStore.self) private var store
    let mac: MacLink

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                MacSections(mac: mac)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .dockClearance()
        .screenBackground()
        .navigationTitle(mac.name)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await mac.refreshStatus() }
    }
}

/// Everything about one Mac: health, connection, route, status, notifications, run command, name, unpairing.
struct MacSections: View {
    @Environment(RemoteStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let mac: MacLink
    @State private var confirmUnpair = false
    @State private var offerForce = false
    @State private var unpairing = false
    @State private var renaming = false
    @State private var newName = ""
    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined
    @ScaledMetric(relativeTo: .footnote) private var keyWidth: CGFloat = 72

    var body: some View {
        SystemSection(mac: mac)
        Divider()
        TimelineView(.periodic(from: .now, by: 15)) { ctx in
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 0) {
                    key("name")
                    Text(mac.name).lineLimit(1).textSelection(.enabled)
                    Spacer(minLength: 4)
                    if !store.isDemo {
                        Button("rename") { newName = mac.name; renaming = true }.buttonStyle(.clayLink).fixedSize()
                    }
                }
                if mac.credentials.nickname != nil { kv("on mac", mac.bridgeStatus?.macName ?? mac.credentials.macName) }
                HStack(spacing: 0) {
                    key("link")
                    ConnectionDot(connection: mac.connection).padding(.trailing, 6)
                    Text(Theme.label(mac.connection)).foregroundStyle(Theme.color(mac.connection))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if mac.connection != .connected {
                        Button("reconnect") { mac.reconnect() }.buttonStyle(.clayLink).fixedSize()
                    }
                }
                kv("seen", mac.connection == .connected ? "now" : Fmt.ago(mac.lastUpdated, now: ctx.date))
                if mac.activePath == .relay
                    || (mac.activePath == nil && mac.credentials.relay != nil && (mac.credentials.via ?? .preferred) != .direct) {
                    kv("via", "relay · end-to-end encrypted")
                } else if let host = mac.credentials.baseURLs.first {
                    kv("host", "\(host.host() ?? host.absoluteString):\(host.port ?? 7433)")
                }
                if let v = mac.bridgeStatus?.version { kv("version", v) }
                if let s = mac.bridgeStatus {
                    kv("protocol", "mac \(s.protocolVersion ?? WireProtocol.unversioned) · iphone \(WireProtocol.current)")
                }
                kv("iphone", ClientInfo.thisApp.label)
            }
            .font(Theme.monoSmall)
            .padding(.vertical, 10)
        }

        if !store.isDemo {
            Divider()
            SectionTitle("connect via")
            if mac.credentials.relay != nil {
                connectVia
            } else {
                Text("local only · tailscale or the local network, never our relay (this mac had no relay when it was paired)")
                    .font(Theme.monoSmall).foregroundStyle(.secondary).padding(.bottom, 10)
            }
        }

        Divider()
        SectionTitle("status")
        VStack(alignment: .leading, spacing: 5) {
            StatusLine(ok: true, text: "paired as \(mac.credentials.deviceId)")
            StatusLine(ok: mac.connection == .connected, text: mac.connection == .connected
                       ? "bridge answering" : "bridge not answering", warn: mac.connection != .offline)
            if let note = mac.offlineNote() {
                StatusLine(ok: false, text: note, warn: true)
            }
            if let s = mac.bridgeStatus {
                StatusLine(ok: s.pushConfigured, text: s.pushConfigured
                           ? "push configured on the mac" : "push is off · on the mac: session watch › iPhone › set up push",
                           warn: true)
            }
            StatusLine(ok: notificationStatus == .authorized || notificationStatus == .provisional,
                       text: notificationStatus == .denied ? "notifications off in settings"
                           : notificationStatus == .notDetermined ? "notifications not asked yet" : "notifications allowed",
                       warn: notificationStatus != .denied)
            if store.hasSeveralMacs && store.macs.first !== mac {
                StatusLine(ok: true, text: "lock screen limits follow \(store.macs.first?.name ?? "the first mac")", warn: true)
            }
            ForEach(mac.bridgeStatus?.warnings ?? [], id: \.self) { w in
                StatusLine(ok: false, text: w)
            }
        }
        .padding(.bottom, 10)
        .task {
            await mac.refreshStatus()
            notificationStatus = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        }

        Divider()
        SectionTitle("notify")
        VStack(alignment: .leading, spacing: 2) {
            ForEach(NotifyEvent.allCases, id: \.self) { e in
                Toggle(isOn: notifyBinding(e)) {
                    HStack(spacing: 6) {
                        Text("▸").foregroundStyle(Theme.clay).fixedSize()
                        Text(title(e))
                    }
                }
                .frame(minHeight: 40)
                .disabled(!mac.canSend)
            }
        }
        .font(Theme.monoSmall)
        .tint(Theme.clay)
        .padding(.bottom, 10)

        if let support = mac.snapshot?.newChat {
            Divider()
            RunCommandSection(mac: mac, support: support)
        }

        if !store.isDemo {
            Divider()
            HStack(spacing: 10) {
                Button { confirmUnpair = true } label: {
                    Text(store.hasSeveralMacs ? "remove this mac" : "unpair this iphone").frame(minHeight: 36)
                }
                .buttonStyle(LinkButtonStyle(color: Theme.red, font: Theme.mono))
                .disabled(unpairing)
                if unpairing { BusyGlyph(color: Theme.red).font(Theme.mono) }
            }
            .padding(.vertical, 6)
            .confirmationDialog("Unpair from \(mac.name)?", isPresented: $confirmUnpair, titleVisibility: .visible) {
                Button("Unpair", role: .destructive) { unpair(force: false) }
            } message: {
                Text(store.hasSeveralMacs ? "Your other Macs stay paired. You'll need a new pairing code to add this one again."
                     : "You'll need to scan a new pairing code to connect again.")
            }
            .alert("Couldn't reach \(mac.name)", isPresented: $offerForce) {
                Button("Forget anyway", role: .destructive) { unpair(force: true) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Forget the pairing on this iPhone only? Revoke it on the Mac as well from Pair iPhone….")
            }
            .alert("Rename this Mac", isPresented: $renaming) {
                TextField(mac.credentials.macName, text: $newName)
                Button("Save") { store.rename(mac, to: newName) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Only on this iPhone. Leave it empty for the Mac's own name.")
            }
        }
    }

    /// auto / direct / relay, as a radio list.
    private var connectVia: some View {
        let current = mac.credentials.via ?? .preferred
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(ConnectVia.allCases, id: \.self) { v in
                Button {
                    guard v != current else { return }
                    Task { await store.setConnectVia(v, on: mac) }
                } label: {
                    HStack(spacing: 8) {
                        Text(v == current ? "◉" : "○").foregroundStyle(v == current ? Theme.clay : .secondary).fixedSize()
                        Text(Self.viaName(v)).fontWeight(v == current ? .semibold : .regular)
                        Text(Self.viaNote(v)).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(v == current ? .isSelected : [])
            }
        }
        .font(Theme.monoSmall)
        .padding(.bottom, 10)
        .sensoryFeedback(.selection, trigger: current)
    }

    private static func viaName(_ v: ConnectVia) -> String {
        switch v {
        case .relay: "relay"
        case .auto: "auto"
        case .direct: "local only"
        }
    }

    private static func viaNote(_ v: ConnectVia) -> String {
        switch v {
        case .relay: "anywhere, encrypted (default)"
        case .auto: "relay first, else tailscale"
        case .direct: "tailscale / lan, never our relay"
        }
    }

    private func key(_ k: String) -> some View {
        Text(k).foregroundStyle(.secondary).lineLimit(1).fixedSize().frame(minWidth: keyWidth, alignment: .leading)
    }

    private func kv(_ k: String, _ v: String) -> some View {
        HStack(spacing: 0) {
            key(k)
            Text(v).lineLimit(1).textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }

    private func notifyBinding(_ e: NotifyEvent) -> Binding<Bool> {
        Binding(get: { mac.bridgeStatus?.notify[e.rawValue] ?? true },
                set: { on in Task { await store.setNotify(e, on: on, mac: mac) } })
    }

    private func title(_ e: NotifyEvent) -> String {
        switch e {
        case .prompt: "permission prompts"
        case .finished: "chat finished"
        case .failed: "chat failed / hit limit"
        case .account: "limit reset · cap soon"
        case .system: "mac under pressure"
        }
    }

    private func unpair(force: Bool) {
        unpairing = true
        let several = store.hasSeveralMacs
        Task {
            let ok = await store.unpair(mac, force: force)
            unpairing = false
            if !ok { store.toast = nil; offerForce = true } else if several { dismiss() }
        }
    }
}

#Preview {
    NavigationStack { MacView() }
        .environment(RemoteStore(preview: Fixtures.snapshot))
        .environment(AppLock(previewEnabled: true))
        .tint(Theme.clay)
}

/// A terminal session on the Mac: a shell in a new terminal window that stays open (on Macs with `shellSessions`; older
/// ones run the one command and end). It lists in chats, where each reply runs the next command. Only works when the
/// Mac's Settings allow it (off by default: it is arbitrary command execution), asks Face ID first when the app lock is
/// on, and the Mac logs every command.
private struct RunCommandSection: View {
    @Environment(RemoteStore.self) private var store
    @Environment(AppLock.self) private var lock
    let mac: MacLink
    let support: NewChatSupport
    @AppStorage("runCommand.folder") private var cwd = ""
    @State private var command = ""
    @State private var running = false
    @FocusState private var focused: Bool

    private var folder: String { cwd.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var text: String { command.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var sessions: Bool { support.shellSessions == true }

    var body: some View {
        SectionTitle("terminal")
        if support.runCommandAllowed {
            VStack(alignment: .leading, spacing: 6) {
                TextField("folder, e.g. /Users/you/Project", text: $cwd)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    .fieldBox()
                TextField(sessions ? "first command (optional)" : "command", text: $command, axis: .vertical)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .lineLimit(1...6)
                    .focused($focused)
                    .fieldBox(focused: focused)
                HStack {
                    Text(sessions ? "opens a shell in a new \(support.terminalApp.label) window on the mac · it stays open: keep typing commands in its chat"
                                  : "opens a new \(support.terminalApp.label) window on the mac · follow it and answer its questions from chats")
                        .font(Theme.monoTiny).foregroundStyle(.secondary)
                    Spacer()
                    if running {
                        BusyGlyph(color: Theme.clay).font(Theme.mono)
                    } else {
                        Button(sessions ? (text.isEmpty ? "↵ open shell" : "↵ open & run") : "↵ run") { run() }
                            .buttonStyle(.clay)
                            .disabled(!mac.canSend || folder.isEmpty || (text.isEmpty && !sessions))
                    }
                }
            }
            .padding(.bottom, 10)
        } else {
            Text("running commands from the iphone is off · turn on “Run commands from iPhone” in Session Watch settings on the mac")
                .font(Theme.monoSmall).foregroundStyle(.secondary)
                .padding(.bottom, 10)
        }
    }

    private func run() {
        let path = folder, cmd = text
        focused = false
        Task {
            guard await lock.confirm(sessions ? "Open a terminal session on your Mac" : "Run a command on your Mac") else { return }
            running = true
            defer { running = false }
            guard let job = await store.perform(RemoteCommand.runCommand(cwd: path, command: cmd).on(mac.key)),
                  job.status == .done else { return }
            Haptics.send()
            command = ""
            store.toast = Toast(message: job.reason ?? "Opened a terminal", isError: false)
        }
    }
}
