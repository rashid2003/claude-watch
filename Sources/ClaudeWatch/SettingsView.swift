import AppKit
import ServiceManagement
import SwiftUI
import WatchCore
import WatchProtocol

/// Edits config.json (through `WatchModel.updateConfig`). Used by the main window's Settings
/// section and the standard Settings scene (⌘,).
struct SettingsView: View {
    @EnvironmentObject var model: WatchModel
    @State private var login = LoginItem()
    @State private var terminalHook = TerminalHookItem()

    var cfg: Config { model.config }

    /// A binding that saves on set.
    func bind<T>(_ key: WritableKeyPath<Config, T>, clamp: ((T) -> T)? = nil) -> Binding<T> {
        Binding(get: { model.config[keyPath: key] },
                set: { v in
                    let v = clamp?(v) ?? v
                    model.updateConfig { $0[keyPath: key] = v }
                })
    }

    var body: some View {
        Form {
            if let e = model.configError {
                Section { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.red) }
            }

            BuddySettingsSection()

            Section {
                Toggle("Show in menu bar", isOn: Binding(get: { cfg.showInMenuBar }, set: { model.setShowInMenuBar($0) }))
                    .disabled(cfg.showInMenuBar && !cfg.showInDock)
                Toggle("Show in Dock", isOn: Binding(get: { cfg.showInDock }, set: { model.setShowInDock($0) }))
                    .disabled(cfg.showInDock && !cfg.showInMenuBar)
                LabeledContent {
                    Toggle("", isOn: Binding(get: { login.enabled }, set: { login.set($0) })).labelsHidden()
                        .disabled(!LoginItem.isAppBundle)
                } label: {
                    Text("Open at login")
                    Text(login.statusText).foregroundStyle(login.needsApproval ? Theme.yellow : .secondary)
                }
                if login.needsApproval {
                    Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                }
                if let e = login.error { Text(e).foregroundStyle(Theme.red).font(Theme.monoSmall) }
            } header: { header("appearance") } footer: {
                note("At least one of the menu bar item and the Dock icon stays on.")
            }

            accountsSection

            liveUsageSection

            Section {
                Picker("Default retry mode", selection: bind(\.defaultRetryMode)) {
                    ForEach(RetryMode.allCases, id: \.self) { Text($0.rawValue.uppercased()).tag($0) }
                }
                .pickerStyle(.segmented)
                CommitTextField(label: "Retry message", value: bind(\.retryMessage))
                number("Retry delay", bind(\.retryDelaySeconds, clamp: { min(3600, max(0, $0)) }), unit: "s")
                number("Max attempts", bind(\.maxAttempts, clamp: { min(20, max(1, $0)) }), unit: "")
                number("Max failure age", bind(\.maxFailureAgeHours, clamp: { min(24 * 14, max(0.5, $0)) }), unit: "h")
                number("Warn before cap", bind(\.warnBeforeCapMinutes, clamp: { min(600, max(0, $0)) }), unit: "min")
                number("Poll every", bind(\.pollSeconds, clamp: { min(600, max(3, $0)) }), unit: "s")
                Toggle("Update as soon as a chat changes", isOn: bind(\.eventDriven))
                    .onChange(of: cfg.eventDriven) { _, on in
                        guard !Paths.isSideBySide else { return }
                        let want = on && cfg.bridgeEnabled
                        DispatchQueue.global(qos: .utility).async { ActivityHookInstaller.sync(on: want, cli: BridgeController.cliPath()) }
                    }
            } header: { header("retries") } footer: {
                note("UI types the message into the Claude window; CLI resumes the chat with the claude CLI. "
                     + "Accounts can override the mode in Overview. Updating as chats change watches their files and "
                     + "adds Claude Code hooks for turn start and end; polling then runs every 30 s at least, as a backstop.")
            }

            Section {
                number("Disk warning below", bind(\.system.diskWarnGB, clamp: { min(2000, max(2, $0)) }), unit: "GB")
                number("Disk critical below", bind(\.system.diskCriticalGB, clamp: { min(cfg.system.diskWarnGB - 1, max(1, $0)) }), unit: "GB")
                Toggle("Act automatically when critical", isOn: bind(\.system.auto.enabled))
                Group {
                    number("After critical for", bind(\.system.auto.afterSeconds, clamp: { min(3600, max(30, $0)) }), unit: "s")
                    Toggle("Close idle Claude windows", isOn: bind(\.system.auto.closeIdleClaude))
                    LabeledContent("Quit these apps") {
                        VStack(alignment: .trailing, spacing: 4) {
                            ForEach(cfg.system.auto.quitApps, id: \.self) { id in
                                HStack(spacing: 6) {
                                    Text(appLabel(id))
                                    Button { model.updateConfig { $0.system.auto.quitApps.removeAll { $0 == id } } } label: {
                                        Image(systemName: "minus.circle")
                                    }
                                    .buttonStyle(.borderless)
                                }
                            }
                            Menu("Add app") {
                                ForEach(addableApps, id: \.self) { id in
                                    Button(appLabel(id)) { model.updateConfig { $0.system.auto.quitApps.append(id) } }
                                }
                            }
                            .fixedSize()
                            .disabled(addableApps.isEmpty)
                        }
                    }
                    Toggle("Force-quit apps still open after 30 s", isOn: bind(\.system.auto.forceIfStuck))
                    LabeledContent("When disk is critical, clean") {
                        VStack(alignment: .trailing, spacing: 2) {
                            ForEach(DiskCleaner.ids.filter { $0 != "trash" }, id: \.self) { id in
                                Toggle(DiskCleaner.labels[id] ?? id, isOn: Binding(
                                    get: { cfg.system.auto.cleanTargets.contains(id) },
                                    set: { on in model.updateConfig { c in
                                        c.system.auto.cleanTargets.removeAll { $0 == id }
                                        if on { c.system.auto.cleanTargets.append(id) }
                                    } }))
                            }
                        }
                    }
                }
                .disabled(!cfg.system.auto.enabled)
            } header: { header("system health") } footer: {
                note("Off by default. Session Watch acts only after the Mac has stayed critical for the delay, once per "
                     + "episode, then tells you (and the iPhone) what it did. Apps are asked to quit like ⌘Q.")
            }

            Section {
                Toggle("Enabled", isOn: bind(\.bridgeEnabled))
                number("Port", bind(\.bridgePort, clamp: { min(65535, max(1024, $0)) }), unit: "", grouping: false)
                Toggle("Require Tailscale owner", isOn: bind(\.requireTailnetOwner))
                Toggle("Connect through relay", isOn: bind(\.relayEnabled))
                if cfg.relayEnabled && cfg.bridgeEnabled {
                    LabeledContent("Relay") { relayStatus }
                }
                Toggle("Keep awake while Claude works", isOn: bind(\.keepAwakeWhileChatsRun))
                Text("While an iPhone is paired and a chat is working or waiting for your answer, the Mac doesn't "
                     + "fall asleep on its own, on battery too, so the iPhone can still reach it. The screen can still "
                     + "turn off; closing the lid still puts the Mac to sleep.")
                    .font(Theme.monoSmall).foregroundStyle(.secondary)
                Toggle("Always keep awake when paired", isOn: bind(\.keepAwakeWhenPaired))
                Toggle("Only on AC power", isOn: bind(\.keepAwakeOnlyOnAC))
                    .disabled(!cfg.keepAwakeWhenPaired)
                Toggle("Answer terminal prompts and questions from iPhone",
                       isOn: Binding(get: { terminalHook.installed }, set: { terminalHook.set($0) }))
                    .disabled(!terminalHook.installed && (TerminalHookItem.cli == nil || !cfg.bridgeEnabled))
                Text("Adds a hook to each ~/.claude*/settings.json. Terminal chats started before it was added still work from the phone: it presses the keys in Terminal, iTerm2 or tmux.")
                    .font(Theme.monoSmall).foregroundStyle(.secondary)
                if !terminalHook.perDir.isEmpty {
                    Text(terminalHook.perDir.joined(separator: " · ")).font(Theme.monoSmall).foregroundStyle(.secondary)
                }
                if let e = terminalHook.error {
                    Text(e).font(Theme.monoSmall).foregroundStyle(Theme.red)
                }
                Picker("New terminals open in", selection: bind(\.terminalApp)) {
                    Text("Auto (iTerm2 if running)").tag(TerminalApp?.none)
                    ForEach(TerminalApp.allCases, id: \.self) { Text($0.label).tag(TerminalApp?.some($0)) }
                }
                Toggle("Run commands from iPhone", isOn: bind(\.remoteRunCommand))
                Text(cfg.remoteRunCommand
                     ? "A paired iPhone can open terminal sessions here and run any command in them. Every command is written to the remote log."
                     : "Off: the iPhone can start claude in a new terminal, but not run other commands.")
                    .font(Theme.monoSmall).foregroundStyle(cfg.remoteRunCommand ? Theme.yellow : .secondary)
                if bridgeNeedsRestart {
                    HStack {
                        Text("Restart Session Watch to apply the bridge change.").foregroundStyle(Theme.yellow)
                        Spacer()
                        Button("Restart now") { model.relaunch() }
                    }
                }
            } header: { header("iphone bridge") } footer: {
                note("Only phones signed into this Mac's Tailscale account can connect when the owner check is on. "
                     + "The relay lets a paired iPhone reach this Mac without Tailscale; everything through it is "
                     + "end-to-end encrypted with a key from the pairing QR. Pair again after turning it on. "
                     + "Answering terminal prompts adds a PermissionRequest hook to ~/.claude/settings.json (backed up "
                     + "first): chats run with `claude` in a terminal then also ask the phone, and the terminal's own "
                     + "prompt keeps working.")
            }

            Section {
                LabeledContent("Accessibility") {
                    HStack {
                        Text(model.trusted ? "✓ granted" : "✗ not granted")
                            .foregroundStyle(model.trusted ? Theme.green : Theme.red)
                        if !model.trusted { Button("Grant") { UIRetry.requestTrust() } }
                    }
                }
                HStack {
                    Button("Open config file") { NSWorkspace.shared.open(Paths.config) }
                    Button("Open logs folder") { NSWorkspace.shared.activateFileViewerSelecting([Paths.logs]) }
                }
            } header: { header("files & access") }
        }
        .formStyle(.grouped)
        .font(Theme.mono)
        .onAppear { login.refresh(); terminalHook.refresh(); model.trusted = UIRetry.isTrusted }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            login.refresh(); terminalHook.refresh(); model.trusted = UIRetry.isTrusted
        }
    }

    @ViewBuilder var relayStatus: some View {
        let _ = model.bridgeTick   // redraw on relay status changes
        switch model.bridge?.relayStatus ?? .off {
        case .connected: Text("● connected").foregroundStyle(Theme.green)
        case .connecting: Text("◐ connecting").foregroundStyle(Theme.yellow)
        case .off: Text("○ off").foregroundStyle(.secondary)
        case .failed(let why): Text("✗ \(why)").foregroundStyle(Theme.red).lineLimit(2)
        }
    }

    var bridgeNeedsRestart: Bool {
        cfg.bridgeEnabled != model.bridgeAtLaunch.enabled
            || (cfg.bridgeEnabled && cfg.bridgePort != model.bridgeAtLaunch.port)
    }

    /// Display name for an auto-quit entry: the running app's name, else the bundle or process name.
    func appLabel(_ id: String) -> String {
        model.health?.apps.first { $0.id == id }?.name ?? SystemStyle.shortName(id)
    }

    /// Current top apps not yet in the auto-quit list. Loose processes are added by name (pids change).
    var addableApps: [String] {
        let have = Set(cfg.system.auto.quitApps)
        return (model.health?.apps ?? []).compactMap { a -> String? in
            if a.id.hasPrefix("claude:") { return nil }
            return a.id.hasPrefix("pid:") ? a.name : a.id
        }.filter { !have.contains($0) }
    }

    /// Every account, in the order the lists use, with a way to hide it; hidden ones below with "Show again".
    /// Per CLI config dir: whether Session Watch may read Claude Code's login for exact usage, and what it uses now.
    @ViewBuilder var liveUsageSection: some View {
        let rows = model.usageLogins()
        Section {
            ForEach(rows, id: \.dir.profileId) { r in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(r.dir.account?.email ?? r.dir.shortName).fontWeight(.semibold)
                        Text(r.dir.shortName).foregroundStyle(.secondary)
                        Spacer()
                        Picker("", selection: Binding(get: { r.access }, set: { model.setUsageAccess($0, for: r.dir.profileId) })) {
                            ForEach(UsageAccess.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
                    Text(r.status.explain(access: r.access))
                        .font(Theme.monoSmall).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if r.access == .onRequest {
                        ReadLoginButton(dirProfileId: r.dir.profileId)
                    }
                }
            }
            if rows.isEmpty { note("No signed-in claude CLI config dirs found.") }
        } header: { header("live usage") } footer: {
            note("Off (the default): Session Watch never touches Claude Code's login, so macOS never asks for your "
                 + "password because of it. Usage then comes from the status line cache (.usage-cache.json, written "
                 + "while claude runs), the desktop app and transcript estimates. On request: each click on Read Claude "
                 + "Code login reads that login from the Keychain once; macOS asks every time, because Claude Code "
                 + "rewrites the item when it renews its login. Nothing is read on a timer.")
        }
    }

    @ViewBuilder var accountsSection: some View {
        let shown = model.snapshot?.accounts ?? []
        let hidden = model.snapshot?.hiddenAccounts ?? []
        // Hidden in config.json but not found on this Mac right now (signed out, profile removed).
        let missing = cfg.hiddenAccounts.filter { k in !hidden.contains { $0.id == k } }
        Section {
            ForEach(shown) { a in
                LabeledContent {
                    Button("Hide") { model.setAccount(a.hideKey, hidden: true) }
                } label: {
                    Text(a.profile.name)
                    Text(Theme.label(a.state)).foregroundStyle(Theme.color(a.state))
                }
            }
            if shown.isEmpty { note("No accounts found yet.") }
        } header: { header("accounts") } footer: {
            note("Running accounts come first, the most recently active on top; accounts idle for 30 days go last. "
                 + "Hiding an account leaves it out of every list, counter, notification and the iPhone. Nothing is deleted.")
        }
        if !hidden.isEmpty || !missing.isEmpty {
            Section {
                ForEach(hidden) { h in
                    LabeledContent {
                        Button("Show again") { model.setAccount(h.id, hidden: false) }
                    } label: {
                        Text(h.name)
                        Text("last active " + Fmt.ago(h.lastActiveAt)).foregroundStyle(.secondary)
                    }
                }
                ForEach(missing, id: \.self) { k in
                    LabeledContent {
                        Button("Show again") { model.setAccount(k, hidden: false) }
                    } label: {
                        Text(k)
                        Text("not found on this Mac right now").foregroundStyle(.secondary)
                    }
                }
            } header: { header("hidden accounts") }
        }
    }

    func header(_ t: String) -> some View { Text(t).font(Theme.mono.weight(.semibold)).foregroundStyle(Theme.clay) }
    func note(_ t: String) -> some View { Text(t).font(Theme.monoSmall).foregroundStyle(.secondary) }

    /// A number field that saves on Return or when it loses focus.
    func number(_ label: String, _ value: Binding<Int>, unit: String, grouping: Bool = true) -> some View {
        LabeledContent(label) {
            HStack(spacing: 4) {
                TextField(label, value: value, format: IntegerFormatStyle<Int>().grouping(grouping ? .automatic : .never))
                    .labelsHidden().multilineTextAlignment(.trailing).frame(width: 90)
                Stepper("", value: value).labelsHidden()
                Text(unit).foregroundStyle(.secondary).frame(width: 30, alignment: .leading)
            }
        }
    }

    func number(_ label: String, _ value: Binding<Double>, unit: String) -> some View {
        LabeledContent(label) {
            HStack(spacing: 4) {
                TextField(label, value: value, format: .number)
                    .labelsHidden().multilineTextAlignment(.trailing).frame(width: 90)
                Stepper("", value: value).labelsHidden()
                Text(unit).foregroundStyle(.secondary).frame(width: 30, alignment: .leading)
            }
        }
    }
}

/// A text field that saves on Return or when it loses focus, never while typing, and never empty
/// (an empty retry message would send nothing).
private struct CommitTextField: View {
    let label: String
    @Binding var value: String
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(label, text: $draft)
            .focused($focused)
            .onSubmit(commit)
            .onChange(of: focused) { _, f in if !f { commit() } }
            .onChange(of: value, initial: true) { _, v in if !focused { draft = v } }
    }

    func commit() {
        let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { draft = value } else if t != value { value = t }
    }
}

/// "Answer terminal prompts from iPhone": our PermissionRequest hook in Claude Code's settings.json,
/// in every CLI config dir's (dirs whose settings.json is a symlink to one file share one entry).
struct TerminalHookItem {
    static var cli: String? { BridgeController.cliPath() }

    private(set) var dirs: [CLIConfigDir] = []
    private(set) var installed = false
    /// Per config dir ("~/.claude-1: off"), only when the dirs don't all share one settings file.
    private(set) var perDir: [String] = []
    private(set) var error: String?

    init() { refresh() }

    mutating func refresh() {
        dirs = CLIConfigDir.discover()
        let files = PromptHookInstaller.files(dirs.map(\.settings))
        installed = !files.isEmpty && files.allSatisfy { PromptHookInstaller.isInstalled(settings: $0) }
        let home = Paths.home.path
        perDir = files.count < 2 ? [] : dirs.map { d in
            let name = d.dir.path.hasPrefix(home) ? "~" + d.dir.path.dropFirst(home.count) : d.dir.path
            return name + ": " + (PromptHookInstaller.isInstalled(settings: d.settings) ? "on" : "off")
        }
    }

    /// The user's own choice ("on" / "off"); unset means never chosen, which counts as on.
    static let choiceKey = "promptHook.choice"

    /// On by default: adds the hook to every CLI config dir that lacks it (new `~/.claude-N` dirs
    /// included) and brings older entries up to date (the longer hold), unless it was turned off in Settings. Runs at
    /// launch, off the main thread.
    static func applyDefault() {
        guard UserDefaults.standard.string(forKey: choiceKey) != "off", let cli = Self.cli else { return }
        UserDefaults.standard.set("on", forKey: choiceKey)   // turned off later in Settings, it stays off
        let command = PromptHookInstaller.command(cli: cli, socket: Paths.bridgeSocket)
        for file in PromptHookInstaller.files(CLIConfigDir.discover().map(\.settings))
        where !PromptHookInstaller.isCurrent(settings: file, command: command) {   // missing, or an older entry
            try? PromptHookInstaller.install(settings: file, command: command)
        }
    }

    mutating func set(_ on: Bool) {
        UserDefaults.standard.set(on ? "on" : "off", forKey: Self.choiceKey)
        do {
            for file in PromptHookInstaller.files(dirs.map(\.settings)) {
                if on {
                    guard let cli = Self.cli else { throw PromptHookInstaller.InstallError.unreadable("claude-watch CLI not found") }
                    try PromptHookInstaller.install(settings: file,
                                                    command: PromptHookInstaller.command(cli: cli, socket: Paths.bridgeSocket))
                } else {
                    try PromptHookInstaller.remove(settings: file)
                }
            }
            error = nil
        } catch {
            self.error = (on ? "Couldn't add the hook: " : "Couldn't remove the hook: ") + error.localizedDescription
        }
        refresh()
    }
}

/// "Open at login" through SMAppService (the app itself as a login item).
struct LoginItem {
    /// True only when running from a real `.app` (not `swift run` or a dev binary).
    static var isAppBundle: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    private static let registeredKey = "openAtLoginDefaultApplied"

    /// First launch of a build with this feature: register once, then never again, so a user who
    /// turned it off stays off.
    static func registerOnFirstLaunch(defaults: UserDefaults = .standard) {
        guard isAppBundle, !Paths.isSideBySide, !defaults.bool(forKey: registeredKey) else { return }
        defaults.set(true, forKey: registeredKey)
        if SMAppService.mainApp.status == .notRegistered { try? SMAppService.mainApp.register() }
    }

    private(set) var status: SMAppService.Status = SMAppService.mainApp.status
    private(set) var error: String?

    var enabled: Bool { status == .enabled || status == .requiresApproval }
    var needsApproval: Bool { status == .requiresApproval }
    var statusText: String {
        switch status {
        case .enabled: "on"
        case .requiresApproval: "needs approval in System Settings › Login Items"
        case .notRegistered: "off"
        case .notFound: Self.isAppBundle ? "unavailable for this copy of the app" : "only works from the installed app"
        @unknown default: "unknown"
        }
    }

    mutating func refresh() { status = SMAppService.mainApp.status }

    mutating func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            error = nil
        } catch {
            self.error = (on ? "Couldn't turn on: " : "Couldn't turn off: ") + error.localizedDescription
        }
        refresh()
    }
}

/// "Read Claude Code login" for one CLI dir: the only way Session Watch reads Claude Code's Keychain item.
struct ReadLoginButton: View {
    let dirProfileId: String
    @EnvironmentObject var model: WatchModel
    var body: some View {
        let busy = model.readingLogin.contains(dirProfileId)
        Button(busy ? "Reading… (answer the macOS prompt)" : "Read Claude Code login") { model.readClaudeLogin(dirProfileId) }
            .disabled(busy)
            .help("Reads this account's Claude Code login from the Keychain once, for exact 5h / 7d usage. "
                  + "macOS asks for your password: Claude Code owns that item.")
    }
}
