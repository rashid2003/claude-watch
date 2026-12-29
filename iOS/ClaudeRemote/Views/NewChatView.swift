import SwiftUI
import WatchProtocol

/// Starts a chat on the Mac: in an account's Claude app window, as a background terminal run, or in a new terminal
/// window. Mode first, then one account of that mode, folder and prompt. The pre-flight check (shared with the Mac)
/// says inline what stops a start. The choices are kept as a draft until the chat starts, so closing loses nothing.
struct NewChatView: View {
    @Environment(RemoteStore.self) private var store
    @Environment(AppLock.self) private var lock
    @Environment(\.dismiss) private var dismiss

    /// The last account per mode stays the default.
    @AppStorage("newChat.profile") private var desktopProfileId = ""
    @AppStorage("newChat.profile.terminal") private var terminalProfileId = ""
    /// The last choice stays the default: "desktop" or "terminal".
    @AppStorage("newChat.target") private var targetRaw = NewChatTarget.desktop.rawValue
    /// Terminal mode: open a terminal window on the Mac instead of a background run.
    @AppStorage("newChat.window") private var openWindow = false
    @AppStorage("newChat.folder") private var cwd = ""
    /// Terminal mode: the model and effort to start with; empty for the account's default. The last pick stays.
    @AppStorage("newChat.model") private var model = ""
    @AppStorage("newChat.effort") private var effort = ""
    @AppStorage("newChat.prompt") private var prompt = ""
    @State private var folders: [FolderSuggestion] = []
    @State private var loadingFolders = false
    @State private var checked: (path: String, result: FolderCheck?)?
    @State private var starting = false
    /// Photos and files to upload with the prompt (only offered when the account's Mac takes them).
    @State private var attachments: [PickedAttachment] = []
    @FocusState private var focus: Field?
    /// The prompt field's height, so the page can follow it as it grows under the keyboard.
    @State private var promptHeight: CGFloat = 0

    private enum Field { case folder, prompt }
    /// Below the prompt: scrolling here keeps the field's last line and the start button above the keyboard.
    private static let promptEnd = "promptEnd"

    /// What the Mac says about the folder in the field.
    enum FolderState: Equatable { case empty, checking, missing, untrusted, trusted, unknown }

    static let promptLimit = NewChatPreflight.promptLimit

    private var target: NewChatTarget { NewChatTarget(rawValue: targetRaw) ?? .desktop }
    private var support: NewChatSupport? { store.snapshot?.newChat }
    /// Opening a window needs a Mac that knows how (it lists `newChat`).
    private var inWindow: Bool { target == .terminal && openWindow && support != nil }
    private var profileId: String {
        get { target == .terminal ? terminalProfileId : desktopProfileId }
        nonmutating set { if target == .terminal { terminalProfileId = newValue } else { desktopProfileId = newValue } }
    }
    /// Only the accounts of the chosen mode, in the shared account order.
    private var choices: [NewChatChoice] { NewChatChoice.list(target, snapshot: store.snapshot) }
    private var choice: NewChatChoice? { choices.first { $0.id == profileId } }
    private var folder: String { cwd.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var promptText: String { prompt.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var folderState: FolderState {
        guard !folder.isEmpty else { return .empty }
        if let f = folders.first(where: { $0.cwd == folder }), let t = f.trusted { return t ? .trusted : .untrusted }
        guard let checked, checked.path == folder else { return .checking }
        guard let r = checked.result else { return .unknown }
        return !r.exists ? .missing : r.trusted ? .trusted : .untrusted
    }

    private var preflight: NewChatPreflight.Result {
        let f: NewChatPreflight.Folder = switch folderState {
        case .missing: .missing
        case .untrusted: .untrusted
        case .trusted: .trusted
        case .empty, .checking, .unknown: .unknown
        }
        return NewChatPreflight.check(.init(target: target, openWindow: inWindow, connected: choice.map { store.canSend($0.id) } ?? store.canSend, choice: choice,
                                            support: support, folder: folder, folderStatus: f, prompt: prompt))
    }

    private var canStart: Bool { !starting && folderState != .checking && preflight.canStart }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ConnectionBanner().padding(.top, 8)
                        modeSection
                        Divider().padding(.top, 10)
                        accountSection
                        Divider().padding(.top, 10)
                        folderSection
                        Divider().padding(.top, 10)
                        modelSection
                        promptSection
                        checkSection.padding(.top, 10)
                        startRow.padding(.top, 10).id(Self.promptEnd)
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 24)
                    .disabled(starting)
                }
                .scrollDismissesKeyboard(.immediately)
                .scrollBounceBehavior(.basedOnSize)
                // A growing field doesn't move the page by itself: once the text passes the keyboard, follow it down.
                .onChange(of: promptHeight) { old, new in
                    guard focus == .prompt, new > old else { return }
                    withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(Self.promptEnd, anchor: .bottom) }
                }
            }
            .screenBackground()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 6) {
                        Text("✻").foregroundStyle(Theme.clay)
                        Text("new chat")
                    }
                    .font(Theme.monoTitle)
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Close")
                        .disabled(starting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if starting {
                        ProgressView().controlSize(.small)
                    } else {
                        Button { start() } label: { Image(systemName: "arrow.up") }
                            .accessibilityLabel(startTitle)
                            .disabled(!canStart)
                    }
                }
            }
            .task(id: choice?.account?.id ?? profileId) { await loadFolders() }
            .onChange(of: targetRaw) { pickAccount() }
            .task(id: folder) { await checkFolder() }
            .onAppear(perform: pickAccount)
            .onChange(of: choices.map(\.id)) { pickAccount() }
        }
        .tint(Theme.clay)
        .toast()
        .interactiveDismissDisabled(starting)
    }

    // MARK: Mode

    @ViewBuilder private var modeSection: some View {
        Picker("Start in", selection: $targetRaw) {
            Text("Terminal").tag(NewChatTarget.terminal.rawValue)
            Text("Claude app").tag(NewChatTarget.desktop.rawValue)
        }
        .pickerStyle(.segmented)
        .padding(.top, 10)
        if target == .terminal && support != nil {
            Picker("Run", selection: $openWindow) {
                Text("in the background").tag(false)
                Text("in \((support?.terminalApp ?? .terminal).label)").tag(true)
            }
            .pickerStyle(.segmented)
            .padding(.top, 6)
        }
        Text(modeNote)
            .font(Theme.monoSmall).foregroundStyle(.secondary).padding(.top, 6)
    }

    private var modeNote: String {
        switch (target, inWindow) {
        case (.desktop, _): "opens a chat in the account's Claude app window on your mac"
        case (.terminal, true): "opens a new \((support?.terminalApp ?? .terminal).label) window on your mac and starts claude in it"
        case (.terminal, false): "runs claude in the background on your mac, no window opens"
        }
    }

    // MARK: Account

    @ViewBuilder private var accountSection: some View {
        SectionTitle("account", count: choices.isEmpty ? nil : choices.count)
        if choices.isEmpty {
            if store.snapshot == nil {
                LoadingLine(text: "waiting for your mac…").frame(minHeight: 44)
            } else {
                Text(target == .terminal ? "no claude CLI logins on your mac" : "no Claude app accounts on your mac")
                    .font(Theme.monoSmall).foregroundStyle(.secondary).frame(minHeight: 44)
            }
        } else {
            Menu {
                Picker("Account", selection: Binding(get: { profileId }, set: { profileId = $0 })) {
                    ForEach(choices) { c in
                        Text(menuTitle(c)).tag(c.id)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                accountLabel(choice)
            }
            .accessibilityLabel("Account, \(choice?.name ?? "none")")
        }
    }

    private func menuTitle(_ c: NewChatChoice) -> String {
        var parts = [c.name]
        if let mac = store.macLabel(for: c.id) { parts.append(mac) }
        if let d = c.cliDir, !d.signedIn { parts.append("signed out") }
        else if let a = c.account {
            if target == .terminal, !a.profile.isTerminal, a.profile.name != c.name { parts.append(a.profile.name) }
            parts.append(a.state == .limited ? "limited" : "5h " + Fmt.percent(a.fiveHour.percent))
        }
        return parts.joined(separator: " · ")
    }

    private func accountLabel(_ c: NewChatChoice?) -> some View {
        HStack(spacing: 8) {
            if let a = c?.account {
                Circle().fill(Theme.color(a.state)).frame(width: 7, height: 7)
            } else {
                Circle().fill(Color.secondary).frame(width: 7, height: 7)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(c?.name ?? "pick an account").fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                if let sub = c.map(accountDetail), !sub.isEmpty {
                    Text(sub).font(Theme.monoSmall).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if let a = c?.account { Badge(text: Theme.label(a.state), color: Theme.color(a.state)) }
            Image(systemName: "chevron.up.chevron.down").font(.footnote).foregroundStyle(.secondary)
        }
        .font(Theme.mono)
        .foregroundStyle(.primary)
        .fieldBox()
        .contentShape(Rectangle())
    }

    private func accountDetail(_ c: NewChatChoice) -> String {
        var parts: [String] = []
        if let mac = store.macLabel(for: c.id) { parts.append("⌘ " + mac) }
        if let d = c.cliDir { parts.append(d.signedIn ? (d.email ?? "signed in") : "signed out") }
        if let a = c.account {
            if target == .terminal, !a.profile.isTerminal, a.profile.name != c.name { parts.append(a.profile.name) }
            parts.append("5h " + Fmt.percent(a.fiveHour.percent) + " · wk " + Fmt.percent(a.weekly.percent))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Folder

    @ViewBuilder private var folderSection: some View {
        SectionTitle("folder") {
            if loadingFolders { ProgressView().controlSize(.mini) }
        }
        HStack(spacing: 6) {
            TextField("/Users/you/Project", text: $cwd)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .submitLabel(.next)
                .onSubmit { focus = .prompt }
                .focused($focus, equals: .folder)
            if !cwd.isEmpty && focus == .folder {
                Button { cwd = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear folder")
            }
            if !folders.isEmpty {
                Menu {
                    Picker("Recent folders", selection: Binding(get: { folder }, set: { pickFolder($0) })) {
                        ForEach(folders) { f in
                            Text(Fmt.folderName(f.cwd) + (f.trusted == false ? " · untrusted" : "")
                                 + " · " + Fmt.relativeAgo(f.lastUsedAt)).tag(f.cwd)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Image(systemName: "clock.arrow.circlepath").foregroundStyle(Theme.clay).frame(minWidth: 32, minHeight: 32)
                }
                .accessibilityLabel("Recent folders")
            }
        }
        .fieldBox(focused: focus == .folder)
        folderStatus
            .padding(.top, 6)
            .animation(.snappy, value: folderState)
        // Typing narrows the recent folders down to the matches.
        ForEach(matches) { f in folderRow(f) }
        if folders.isEmpty && !loadingFolders {
            Text("no recent folders for this account")
                .font(Theme.monoSmall).foregroundStyle(.tertiary).padding(.top, 6)
        }
    }

    @ViewBuilder private var folderStatus: some View {
        switch folderState {
        case .empty, .unknown, .missing, .untrusted: EmptyView()   // the last two show in the check below
        case .checking: LoadingLine(text: "checking the folder…")
        case .trusted: StatusLine(ok: true, text: "trusted on the mac")
        }
    }

    private var matches: [FolderSuggestion] {
        guard !folder.isEmpty, focus == .folder, !folders.contains(where: { $0.cwd == folder }) else { return [] }
        return Array(folders.filter { $0.cwd.localizedCaseInsensitiveContains(folder) }.prefix(5))
    }

    private func folderRow(_ f: FolderSuggestion) -> some View {
        Button { pickFolder(f.cwd) } label: {
            HStack(spacing: 6) {
                Text("▸").foregroundStyle(Theme.clay).fixedSize()
                Text(Fmt.folderName(f.cwd)).lineLimit(1).layoutPriority(1)
                Text("·").foregroundStyle(.tertiary)
                Text(f.cwd).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                Spacer(minLength: 4)
                Text(Fmt.relativeAgo(f.lastUsedAt)).foregroundStyle(.secondary).fixedSize()
            }
            .font(Theme.monoSmall)
            .padding(.vertical, 6)
            .padding(.horizontal, 4)
            .frame(minHeight: 40)
        }
        .buttonStyle(.row)
        .foregroundStyle(.primary)
        .accessibilityLabel("\(Fmt.folderName(f.cwd)), \(f.cwd)")
    }

    private func pickFolder(_ path: String) {
        cwd = path
        focus = promptText.isEmpty ? .prompt : nil
    }

    // MARK: Model

    /// The Mac of the picked account starts terminal chats on a model it's told (older Macs would ignore it).
    private var modelSupport: NewChatSupport? {
        let s = store.newChatSupport(profileId: choice?.id)
        return target == .terminal && s?.models?.isEmpty == false ? s : nil
    }

    private var modelChoice: ModelChoice? {
        guard let s = modelSupport else { return nil }
        let c = ModelChoice(model: s.models?.contains { $0.id == model } == true ? model : nil,
                            effort: s.efforts?.contains(effort) == true ? effort : nil)
        return c.isEmpty ? nil : c
    }

    @ViewBuilder private var modelSection: some View {
        if let s = modelSupport {
            SectionTitle("model")
            HStack(spacing: 8) {
                modelMenu("Model", selection: $model, shown: modelChoice?.model.map(ModelCatalog.name)?.lowercased() ?? "default model",
                          options: (s.models ?? []).map { ($0.id, $0.name) })
                modelMenu("Effort", selection: $effort, shown: modelChoice?.effort.map { $0 + " effort" } ?? "default effort",
                          options: (s.efforts ?? []).map { ($0, $0) })
            }
            Divider().padding(.top, 10)
        }
    }

    private func modelMenu(_ title: String, selection: Binding<String>, shown: String, options: [(id: String, name: String)]) -> some View {
        Menu {
            Picker(title, selection: selection) {
                Text("Default").tag("")
                ForEach(options, id: \.id) { Text($0.name).tag($0.id) }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 6) {
                Text(shown).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down").font(.footnote).foregroundStyle(.secondary)
            }
            .font(Theme.mono)
            .foregroundStyle(.primary)
            .fieldBox()
            .contentShape(Rectangle())
        }
        .accessibilityLabel("\(title), \(shown)")
    }

    // MARK: Prompt

    @ViewBuilder private var promptSection: some View {
        SectionTitle(inWindow ? "prompt · optional" : "prompt") {
            if promptText.count > Self.promptLimit - 2_000 {
                Text("\(promptText.count) / \(Self.promptLimit)")
                    .font(Theme.monoSmall)
                    .foregroundStyle(promptText.count > Self.promptLimit ? Theme.red : .secondary)
            }
        }
        // A growing field, not a TextEditor: an editor scrolls on its own inside the page's ScrollView, so a
        // finger on it fights the page for the drag and the sheet feels loose.
        TextField(inWindow ? "leave empty to just open claude" : "what should claude do?", text: $prompt, axis: .vertical)
            .font(Theme.mono)
            .lineLimit(5...24)
            .focused($focus, equals: .prompt)
            .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 6).fill(Theme.code))
            .overlay(RoundedRectangle(cornerRadius: 6)
                .strokeBorder(focus == .prompt ? Theme.clay : Theme.hairline))
            .contentShape(Rectangle())
            .onTapGesture { focus = .prompt }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { promptHeight = $0 }
        if let max = store.attachmentLimit(profileId: choice?.id) {
            AttachmentPicker(items: $attachments, maxBytes: max).padding(.top, 8)
        }
    }

    // MARK: Pre-flight

    /// Why it can't start (red), and what to know before it does (yellow). Nothing that is only missing input
    /// (no prompt, no folder yet) is shown: the disabled button says that.
    @ViewBuilder private var checkSection: some View {
        let r = preflight
        let shown = r.blocking.filter { ![.noPrompt, .noFolder, .offline].contains($0.code) }
        if !shown.isEmpty || !r.warnings.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(shown, id: \.self) { StatusLine(ok: false, text: $0.message.lowercased()) }
                ForEach(r.warnings, id: \.self) { StatusLine(ok: false, text: $0.message.lowercased(), warn: true) }
            }
            .animation(.snappy, value: r)
        }
    }

    private var startTitle: String {
        inWindow ? "Open terminal" : folderState == .untrusted ? "Trust and start" : "Start"
    }

    private var startRow: some View {
        HStack {
            if !prompt.isEmpty && !starting {
                Button("clear draft") { prompt = "" }
                    .buttonStyle(LinkButtonStyle(color: .secondary, font: Theme.monoSmall))
            }
            Spacer()
            if starting {
                LoadingLine(text: "starting on your mac…").frame(minHeight: 44)
            } else {
                Button("↵ " + startTitle.lowercased().replacingOccurrences(of: " and ", with: " & ")) { start() }
                    .buttonStyle(.clay)
                    .disabled(!canStart)
            }
        }
    }

    // MARK: Actions

    private func pickAccount() {
        guard !choices.contains(where: { $0.id == profileId }) else { return }
        let usable = choices.filter { c in c.cliDir?.signedIn != false && c.account?.state != .limited }
        profileId = (usable.first { $0.account?.state == .free } ?? usable.first ?? choices.first)?.id ?? ""
    }

    private func loadFolders() async {
        guard let c = choice else { return }
        loadingFolders = true
        // A CLI dir's recent folders are its account's.
        let list = await store.folders(profileId: c.account?.id ?? c.id)
        loadingFolders = false
        withAnimation(.snappy) { folders = list }
        if folder.isEmpty, let first = list.first { cwd = first.cwd }
    }

    /// Asks the Mac about a typed folder once typing pauses.
    private func checkFolder() async {
        let path = folder
        guard !path.isEmpty, !folders.contains(where: { $0.cwd == path && $0.trusted != nil }) else { return }
        try? await Task.sleep(for: .milliseconds(450))
        guard !Task.isCancelled else { return }
        let r = await store.checkFolder(path, profileId: choice?.id)
        guard !Task.isCancelled, path == folder else { return }
        checked = (path, r)
    }

    private func start() {
        guard canStart, let c = choice else { return }
        let text = promptText, path = folder, window = inWindow
        let trust = !window && folderState == .untrusted
        let profiles = Set((c.account.map { $0.memberProfileIds + [$0.id] } ?? []) + [c.id])
        let before = Set(store.snapshot?.sessions.map(\.id) ?? [])
        focus = nil
        Task {
            let reason = window ? "Open a terminal on your Mac"
                : trust ? "Trust \(Fmt.folderName(path)) and start a chat on your Mac" : "Start a new chat on your Mac"
            guard await lock.confirm(reason) else { return }
            starting = true
            defer { starting = false }
            guard let ids = await store.upload(attachments, profileId: c.id) else { return }   // failures show as a toast
            guard let job = await store.perform(.newChat(profileId: c.id, cwd: path, prompt: text, trust: trust, target: target,
                                                         openWindow: window, attachments: ids, model: modelChoice)) else { return }
            guard job.status == .done else {
                // Failures show as a toast on this sheet. One the Claude window caused can still start without it.
                if target == .desktop, !text.isEmpty {
                    let why = job.reason ?? "The Claude window couldn't start it."
                    let advice = DeliveryIssue(reason: why).map { " " + $0.advice } ?? " Start it in background instead: no window needed."
                    store.toast = Toast(message: why + advice, isError: true,
                                        offer: FallbackOffer(chatId: c.id, fallbacks: [.startInBackground], text: nil, cid: nil,
                                                             newChat: .init(profileId: c.id, cwd: path, prompt: text, attachments: ids)))
                }
                return
            }
            Haptics.send()
            prompt = ""
            attachments = []
            let id = window && text.isEmpty ? nil : await newChat(after: before, in: profiles, folder: path)
            dismiss()
            store.toast = Toast(message: job.reason ?? "Started", isError: false)
            if let id { store.deepLink = .chat(id) }
        }
    }

    /// The chat that just appeared for this account, preferring one in the chosen folder.
    private func newChat(after before: Set<String>, in profiles: Set<String>, folder: String) async -> String? {
        for _ in 0..<12 {
            let fresh = (store.snapshot?.sessions ?? []).filter { !before.contains($0.id) && profiles.contains($0.info.profileId) }
            if let s = fresh.first(where: { $0.info.cwd == folder }) ?? fresh.first { return s.id }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return nil
    }
}

#Preview {
    NewChatView()
        .environment(RemoteStore(preview: Fixtures.snapshot))
        .environment(AppLock(previewEnabled: false))
}
