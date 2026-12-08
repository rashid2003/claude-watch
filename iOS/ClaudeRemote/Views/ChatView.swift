import SwiftUI
import UIKit
import WatchProtocol

/// One chat as a terminal transcript: live messages, its task list, any pending prompt, and a composer.
struct ChatView: View {
    @Environment(RemoteStore.self) private var store
    let chatId: String

    @State private var draft = ""
    /// Draft sync: the desktop text filled in (while untouched), when the user last edited, what the Mac last got.
    @State private var prefilled: String?
    @State private var prefilledAt: Date?
    @State private var draftAt: Date?
    @State private var postedDraft = ""
    @State private var programmatic: String?
    @State private var draftSave: Task<Void, Never>?
    /// Photos and files to send with the next reply (only offered when the chat's Mac takes them on replies).
    @State private var attachments: [PickedAttachment] = []
    @State private var uploading = false
    @State private var tasksExpanded = false
    /// Keeps the newest line in view as the chat grows; off once the user scrolls up, on again at the end.
    @State private var following = true
    @State private var bottomInset: CGFloat = 0
    /// Replies that arrived while the chat was open, typed out once; and whether any came while scrolled up.
    @State private var typing = Set<String>()
    @State private var unseen = false
    @State private var scrollRequest = 0
    @State private var moveTarget: ChatLocation?
    @State private var openToolGroups = Set<String>()
    @AppStorage("chat.hideTools") private var hideTools = false
    @FocusState private var composerFocused: Bool

    /// Read through the chat's own model: a change to this chat redraws this screen, other chats' changes don't.
    private var session: SessionStatus? { store.session(chatId) }
    /// The Mac's prompts for this chat as the phone shows them (one being answered stays, collapsed).
    private var prompts: [PendingPrompt] { store.visiblePrompts(forChat: chatId) }
    /// Prompts still waiting for an answer (not the collapsed ones on their way).
    private var openPrompts: [PendingPrompt] {
        prompts.filter { if case .sent = store.card(for: $0) { false } else { true } }
    }
    private var queued: [QueuedReply] { store.snapshot?.replies(forChat: chatId) ?? [] }
    /// This phone's replies the transcript doesn't show yet.
    private var bubbles: [OutboxEntry] { store.replyBubbles(chat: chatId) }
    private var stopping: Bool { store.isStopping(chatId) }

    /// A transcript line: a message, or a run of tool calls folded into one row.
    private enum Line: Identifiable {
        case message(ChatMessage)
        case tools([ChatMessage])
        var id: String {
            switch self {
            case .message(let m): m.id
            case .tools(let ms): "tools:" + ms[0].id
            }
        }
    }

    /// Two or more tool calls in a row become one collapsible group; hidden altogether with `hideTools`.
    private var lines: [Line] {
        var out: [Line] = []
        var run: [ChatMessage] = []
        func flush() {
            if run.count == 1 { out.append(.message(run[0])) } else if run.count > 1 { out.append(.tools(run)) }
            run = []
        }
        for m in store.messages {
            if m.kind == .tool {
                if !hideTools { run.append(m) }
            } else {
                flush()
                out.append(.message(m))
            }
        }
        flush()
        return out
    }

    private func toolGroupBinding(_ id: String) -> Binding<Bool> {
        Binding(get: { openToolGroups.contains(id) },
                set: { if $0 { openToolGroups.insert(id) } else { openToolGroups.remove(id) } })
    }

    var body: some View {
        messageList
            .screenBackground()
            .safeAreaInset(edge: .top, spacing: 0) { topPanel }
            .safeAreaInset(edge: .bottom, spacing: 0) { bottomPanel }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .tabBar)
            .toolbar {
                ToolbarItem(placement: .principal) { titleView }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if isOpenShell || (session?.isWorking == true && (session?.info.openInTerminal != true || isCommand)) { stopButton }
                    menu
                }
            }
            .onAppear { store.open(chat: chatId) }
            .onDisappear { store.close(chat: chatId) }
            .confirmationDialog(moveTarget.map { "Move to \($0.label)?" } ?? "", isPresented: moveBinding,
                                titleVisibility: .visible, presenting: moveTarget) { loc in
                Button("Move") { Task { await store.perform(.move(sessionId: chatId, toLocationId: loc.id)) } }
            } message: { _ in
                Text("The chat is moved when the desktop windows restart. You can undo it from Accounts → moves.")
            }
    }

    // MARK: Header

    private var titleView: some View {
        VStack(spacing: 1) {
            Text(session?.info.title ?? "chat")
                .font(Theme.monoBold)
                .lineLimit(1)
            if let s = session {
                HStack(spacing: 4) {
                    Circle().fill(activityColor(s)).frame(width: 6, height: 6)
                    Text("\(store.snapshot?.accountName(forProfile: s.info.profileId) ?? MacScope.raw(s.info.profileId)) · \(Fmt.folderName(s.info.cwd))"
                         + (store.hasSeveralMacs ? store.mac(for: chatId).map { " · ⌘ " + $0.name } ?? "" : ""))
                    if s.info.isTerminalChat { TerminalTag(command: s.info.isCommand == true) }
                }
                .font(Theme.monoTiny)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func activityColor(_ s: SessionStatus) -> Color {
        if !openPrompts.isEmpty || s.activity == .waiting { return Theme.clay }
        if store.shown(chat: chatId, working: s.isWorking) == .working { return Theme.yellow }
        switch s.activity {
        case .working: return Theme.yellow
        case .failed: return Theme.red
        default: return s.isRateLimited ? Theme.red : .secondary
        }
    }

    private var stopButton: some View {
        Button {
            Haptics.deny()
            store.stop(chatId: chatId)
        } label: {
            Text(isOpenShell ? "^C" : stopping ? "□" : "■").font(Theme.mono).foregroundStyle(stopping ? Color.secondary : Theme.red)
        }
        .disabled(!store.canSend(chatId) || (stopping && !isOpenShell))
        .accessibilityLabel(isOpenShell ? "Send Control-C" : stopping ? "Stopping" : "Stop")
    }

    private var menu: some View {
        Menu {
            if let s = session, let snap = store.snapshot {
                let destinations = snap.moveDestinations(for: s)
                Menu {
                    ForEach(destinations) { loc in
                        Button("\(loc.label) (\(loc.chatCount))") { moveTarget = loc }
                    }
                } label: {
                    Label("Move to account…", systemImage: "arrow.left.arrow.right")
                }
                .disabled(destinations.isEmpty || !store.canSend(chatId) || store.isPending(Keys.moveChat(chatId)))
            }
            Button {
                hideTools.toggle()
            } label: {
                Label(hideTools ? "Show tool calls" : "Hide tool calls",
                      systemImage: hideTools ? "eye" : "eye.slash")
            }
            if !openToolGroups.isEmpty {
                Button {
                    withAnimation(.snappy) { openToolGroups.removeAll() }
                } label: {
                    Label("Collapse tool calls", systemImage: "rectangle.compress.vertical")
                }
            }
            Button {
                UIPasteboard.general.string = MacScope.raw(session?.info.cliSessionId ?? chatId)
            } label: {
                Label("Copy session id", systemImage: "doc.on.doc")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("More")
    }

    private var moveBinding: Binding<Bool> {
        Binding(get: { moveTarget != nil }, set: { if !$0 { moveTarget = nil } })
    }

    @ViewBuilder private var topPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            if store.connection(for: chatId) != .connected {
                ConnectionBanner().padding(.horizontal, 12).padding(.vertical, 6)
            }
            if let tasks = session?.tasks, !tasks.isEmpty {
                taskList(tasks)
                Divider()
            }
            if let w = liveWork {
                LiveWorkPanel(work: w)
                Divider()
            }
        }
        .background(Theme.background)
    }

    /// The open chat's live work from the Mac (the snapshot's brief copy until it arrives), while the chat
    /// works or the snapshot says something still runs. Finished items only show while it's working.
    private var liveWork: LiveWork? {
        let working = session?.isWorking == true
        guard working || session?.work != nil, let w = store.work ?? session?.work else { return nil }
        return w.isActive || (working && !w.isEmpty) ? w : nil
    }

    private func taskList(_ tasks: [TaskItem]) -> some View {
        let done = tasks.filter { $0.status == .completed }.count
        let running = tasks.filter { $0.status == .in_progress }.count
        return VStack(alignment: .leading, spacing: 3) {
            Button {
                withAnimation(.snappy) { tasksExpanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Text("▸").foregroundStyle(Theme.clay).fixedSize()
                        .rotationEffect(.degrees(tasksExpanded ? 90 : 0))
                    Text("tasks").fontWeight(.semibold).fixedSize()
                    Text("☑\(done) ◐\(running) ☐\(tasks.count - done - running)").foregroundStyle(.secondary)
                        .fixedSize()
                        .contentTransition(.numericText())
                    Spacer(minLength: 4)
                    if !tasksExpanded, let cur = session?.currentTask {
                        Text("◐ " + cur).foregroundStyle(.secondary).lineLimit(1)
                            .transition(.opacity)
                    }
                }
                .frame(minHeight: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(tasksExpanded ? "Hides the task list" : "Shows the task list")
            if tasksExpanded {
                ForEach(tasks, id: \.id) { t in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(t.status == .completed ? "☑" : t.status == .in_progress ? "◐" : "☐")
                            .foregroundStyle(t.status == .in_progress ? Theme.yellow : t.status == .completed ? Theme.green : .secondary)
                            .fixedSize()
                        Text(t.status == .in_progress ? (t.activeForm ?? t.subject) : t.subject)
                            .foregroundStyle(t.status == .completed ? .secondary : .primary)
                            .strikethrough(t.status == .completed, color: .secondary)
                    }
                    .padding(.leading, 14)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
        .font(Theme.monoSmall)
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .padding(.bottom, tasksExpanded ? 8 : 0)
        .animation(.snappy, value: session?.tasks.map(\.status))
    }

    // MARK: Messages

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if store.olderCursor != nil {
                        HStack {
                            Spacer()
                            if store.loadingOlder {
                                ProgressView().controlSize(.small)
                            } else {
                                Button("↑ load earlier") { Task { await store.loadOlder() } }
                                    .buttonStyle(.clayLink)
                            }
                            Spacer()
                        }
                        .onAppear { Task { await store.loadOlder() } }
                    }
                    if !store.messagesLoaded {
                        LoadingLine(text: "loading transcript…")
                            .padding(.top, 24)
                            .padding(.horizontal, 8)
                    } else if store.messages.isEmpty {
                        EmptyNote(text: "no messages yet", hint: "the transcript shows up here as the chat runs")
                            .padding(.horizontal, 8)
                    }
                    ForEach(lines) { line in
                        switch line {
                        case .message(let m):
                            MessageRow(message: m, typing: typing.contains(m.id), typed: { typing.remove(m.id) }).id(m.id)
                        case .tools(let ms): ToolGroupRow(tools: ms, expanded: toolGroupBinding(line.id)).id(line.id)
                        }
                    }
                    ForEach(queued) { r in
                        QueuedReplyRow(reply: r, removing: store.isPending(Keys.queued(r.id)),
                                       remove: { Task { await store.perform(.cancelReply(id: r.id)) } },
                                       sendNow: { Task { await store.perform(.sendNow(id: r.id)) } })
                        .transition(.opacity)
                    }
                    // Sent from here: shows the moment it's tapped; the transcript line takes its place.
                    ForEach(bubbles) { e in
                        if case .reply(_, let text) = e.effect {
                            LocalReplyRow(entry: e, text: text,
                                          retry: { store.retry(e.cid) },
                                          edit: { editReply(e.cid) },
                                          remove: { store.dismiss(e.cid) })
                            .id("local:" + e.cid)
                            .transition(.opacity)
                        }
                    }
                    if showsWriting {
                        WritingIndicator(text: writingText).transition(.opacity)
                    }
                    if store.messagesStale && store.connection(for: chatId) == .connected {
                        Text("refreshing…").font(Theme.monoTiny).foregroundStyle(.secondary).padding(.horizontal, 8)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 10)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { bottomInset = $0 }
            .onScrollGeometryChange(for: ScrollSpot.self) { ScrollSpot($0) } action: { old, new in
                let gap = new.endGap(bottomInset: bottomInset)
                let pulledPastEnd = old.endGap(bottomInset: bottomInset) < -1
                if new.offset < old.offset - 1, new.container == old.container, !pulledPastEnd {
                    following = false   // the user scrolled up: programmatic scrolls only go down
                } else if gap <= 80 {
                    following = true
                    unseen = false
                } else if following, !new.sameSize(as: old) {
                    // A reply typing out, a row loading in, the composer or keyboard resizing: stay on the end.
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
            .onChange(of: store.messages.map(\.id)) { old, new in
                markArrivals(old: old, new: new)
                if following { withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
            }
            .onChange(of: queued.map(\.id)) { _, _ in
                if following { withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
            }
            .task {
                // After the first layout: a lazy stack places the end only once its rows are measured.
                try? await Task.sleep(for: .milliseconds(150))
                proxy.scrollTo("bottom", anchor: .bottom)
            }
            .onChange(of: store.messagesLoaded) { _, loaded in
                if loaded { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: scrollRequest) { _, _ in
                following = true
                withAnimation(.snappy) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: bubbles.map(\.cid)) { old, new in
                // Your own message always scrolls into view.
                if new.count > old.count || following { withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
            }
            .overlay(alignment: .bottomTrailing) {
                if !following {
                    jumpToEnd.transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .animation(.snappy, value: following)
        }
    }

    /// "↓" back to the newest line, with a clay dot when something new came in meanwhile.
    private var jumpToEnd: some View {
        Button {
            Haptics.send()
            unseen = false
            scrollRequest += 1
        } label: {
            Image(systemName: "arrow.down")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.clay)
                .frame(width: 40, height: 40)
                .background(Circle().fill(.regularMaterial))
                .overlay(Circle().strokeBorder(Theme.hairline))
                .overlay(alignment: .topTrailing) {
                    if unseen { Circle().fill(Theme.clay).frame(width: 10, height: 10).offset(x: 1, y: -1) }
                }
                .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
        }
        .buttonStyle(.plain)
        .padding(.trailing, 14)
        .padding(.bottom, 12)
        .accessibilityLabel(unseen ? "Scroll to the end, new messages" : "Scroll to the end")
    }

    /// Replies appended after the last line already shown, and written in the last minute, get typed out.
    /// Earlier pages (prepended) and the first load show at once.
    private func markArrivals(old: [String], new: [String]) {
        guard let last = old.last, let at = new.lastIndex(of: last), at + 1 < new.count else { return }
        let added = store.messages[(at + 1)...]
        if !following { unseen = true }
        let recent = Date().addingTimeInterval(-60)
        for m in added where m.kind == .assistant && m.at > recent && !m.text.isEmpty {
            typing.insert(m.id)
        }
    }

    /// Claude is mid-turn and not inside a tool call (a running tool already shows its own spinner).
    private var showsWriting: Bool {
        guard session?.isWorking == true, store.messagesLoaded, prompts.isEmpty else { return false }
        return store.messages.last.map { !($0.kind == .tool && $0.toolOK == nil) } ?? true
    }

    private var writingText: String {
        store.messages.last?.kind == .user ? "thinking" : "writing"
    }

    // MARK: Composer

    @ViewBuilder private var bottomPanel: some View {
        VStack(spacing: 8) {
            ForEach(prompts) { p in
                PromptCard(prompt: p)
                    .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                            removal: .scale(scale: 0.96, anchor: .bottom).combined(with: .opacity)))
            }
            if let s = session, s.canContinue {
                LimitCard(session: s, onContinue: { send(LimitPolicy.continueText) })
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            if session?.isWorking == true || store.shown(chat: chatId, working: false) == .working {
                workingBar.transition(.opacity)
            }
            if let block = composerBlock {
                blockedLine(block).transition(.opacity)
            } else {
                composer
            }
        }
        .animation(.snappy, value: composerBlock)
        .animation(.snappy, value: session?.canContinue)
        .animation(.spring(response: 0.35, dampingFraction: 0.86), value: prompts.map(\.id))
        .animation(.snappy, value: session?.isWorking)
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background(alignment: .top) {
            Theme.background.overlay(alignment: .top) { Divider() }.ignoresSafeArea()
        }
    }

    private var workingBar: some View {
        HStack(spacing: 8) {
            BusyGlyph(color: Theme.yellow)
            Text(stopping ? "stopping…" : session?.currentTask ?? "working…")
                .foregroundStyle(Theme.yellow)
                .lineLimit(1)
                .contentTransition(.opacity)
            Spacer(minLength: 4)
            if session?.info.openInTerminal != true || isCommand, session?.isWorking == true {
                Button(stopping ? "stopping…" : isCommand ? "^C stop" : "■ stop") {
                    Haptics.deny()
                    store.stop(chatId: chatId)
                }
                .buttonStyle(OutlineButtonStyle(color: Theme.red))
                .fixedSize()
                .disabled(!store.canSend(chatId) || stopping)
            }
        }
        .font(Theme.monoSmall)
    }

    /// Why the composer is hidden, or nil while typing can work. Nothing is decided before the first snapshot.
    private var composerBlock: ComposerPolicy.Block? {
        guard store.snapshot != nil else { return nil }
        return ComposerPolicy.block(chat: session, prompts: openPrompts)
    }

    /// One line in place of the composer, with a way to the Mac when the answer is there.
    private func blockedLine(_ block: ComposerPolicy.Block) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("—").foregroundStyle(.secondary).fixedSize()
            Text(block.reason).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if block == .waitingOnMac || block == .unreachable,
               (store.bridgeStatus(for: chatId)?.protocolVersion ?? WireProtocol.unversioned) >= WireProtocol.limitActions {
                Button("open on mac") { Task { await store.perform(.openOnMac(chatId: chatId)) } }
                    .buttonStyle(.clayLink)
                    .fixedSize()
                    .disabled(!store.canSend(chatId) || store.isPending(Keys.limit(chatId)))
            }
        }
        .font(Theme.monoSmall)
        .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// A shell command run from the phone: what's typed goes to it as input, never queued.
    private var isCommand: Bool { session?.info.isCommand == true }
    /// A terminal session that is still open: ^C works at any time, not only while it prints.
    private var isOpenShell: Bool { session?.info.isShell == true && session?.info.openInTerminal == true }

    /// Claude is mid-turn (or waiting on a prompt), so a reply is queued on the Mac.
    private var busy: Bool {
        if isCommand { return false }
        return session?.isWorking == true || session?.activity == .waiting || !prompts.isEmpty || queued.contains { $0.error == nil }
            || store.shown(chat: chatId, working: false) == .working
    }
    /// Paired with the chat's Mac: the composer works even offline (the reply waits and goes when it's back).
    private var canCompose: Bool { store.mac(for: chatId) != nil }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text("> ").foregroundStyle(Theme.clay).fontWeight(.bold)
                    // Return adds a line in a chat (↵ or ⌘-Return sends); in a terminal session it sends the line.
                    ComposerField(text: $draft,
                                  placeholder: store.canSend(chatId) ? (isOpenShell ? "command · return runs it" : isCommand ? "type input · return sends it" : busy ? "queue a message" : "reply")
                                                                     : "reply · sends when the Mac is back",
                                  returnSends: isCommand,
                                  focused: $composerFocused, send: { send(draft) })
                        .disabled(!canCompose)
                }
                .fieldBox(focused: composerFocused)
                Button {
                    send(draft)
                } label: {
                    if uploading { ProgressView().controlSize(.small).frame(width: 18) }
                    else { Text("↵").font(Theme.monoTitle).frame(width: 18) }
                }
                .buttonStyle(.clay)
                .disabled(!canCompose || uploading || (draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty))
                .accessibilityLabel("Send")
            }
            // Files are read by Claude; a running command only takes typed input.
            if !isCommand, let max = store.replyAttachmentLimit(chatId: chatId) {
                AttachmentPicker(items: $attachments, maxBytes: max).disabled(uploading)
            }
            if let p = prefilled, draft == p, let at = prefilledAt {
                Text("from Mac · " + Fmt.relativeAgo(at)).font(Theme.monoTiny).foregroundStyle(.secondary).transition(.opacity)
            }
            if !store.canSend(chatId), !draft.isEmpty {
                Text("offline · sends when the Mac is back").font(Theme.monoTiny).foregroundStyle(.secondary).transition(.opacity)
            } else if busy, !draft.isEmpty {
                Text("sends when Claude finishes this turn").font(Theme.monoTiny).foregroundStyle(.secondary).transition(.opacity)
            }
        }
        .onAppear(perform: restoreDraft)
        .onDisappear { saveDraft(post: true) }
        .onChange(of: draft) { _, new in draftEdited(new) }
        .onChange(of: store.snapshot?.drafts[chatId]) { _, _ in applyRemoteDraft() }
    }

    // MARK: Draft sync

    /// Sets the composer without counting it as the user's edit.
    private func setDraft(_ text: String) {
        guard text != draft else { return }
        programmatic = text
        draft = text
    }

    private func restoreDraft() {
        if let e = LocalDrafts.load(chatId) {
            prefilled = e.prefilled
            prefilledAt = e.prefilledAt
            draftAt = e.at
            setDraft(e.text)
        }
        applyRemoteDraft()
        if !draft.isEmpty, prefilled == nil { saveDraft(post: true) }   // the Mac may not have it yet
    }

    private func draftEdited(_ new: String) {
        if programmatic == new { programmatic = nil; return }
        programmatic = nil
        prefilled = nil
        prefilledAt = nil
        draftAt = Date()
        draftSave?.cancel()
        draftSave = Task {
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { saveDraft(post: true) }
        }
    }

    /// Keeps the draft on this phone and, unless it came from the Mac, sends it there.
    private func saveDraft(post: Bool) {
        draftSave?.cancel()
        draftSave = nil
        LocalDrafts.save(chatId, .init(text: draft, at: draftAt ?? Date(), prefilled: prefilled, prefilledAt: prefilledAt))
        guard post, prefilled == nil, draft != postedDraft else { return }
        let id = chatId, text = draft
        Task { if await store.postDraft(chatId: id, text: text) { postedDraft = text } }
    }

    /// Fills an empty (or untouched) composer with a newer desktop draft; never replaces typed text.
    private func applyRemoteDraft() {
        let remote = store.snapshot?.drafts[chatId]
        guard let next = DraftMerge.composer(local: draft, prefilled: prefilled, localAt: draftAt, remote: remote) else { return }
        prefilled = next.isEmpty ? nil : next
        prefilledAt = next.isEmpty ? nil : remote?.at
        setDraft(next)
        saveDraft(post: false)
    }

    /// The reply shows as a bubble in the same frame (sending → sent → delivered); nothing typed is lost: a reply that
    /// doesn't go through stays as a red bubble with retry and edit, and one typed offline waits for the Mac.
    private func send(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !attachments.isEmpty, !isCommand, text == draft {   // not on "continue" from the limit card
            // Uploads first (the Mac must be online); on failure the toast says why and the composer stays as is.
            let files = attachments
            uploading = true
            Task {
                defer { uploading = false }
                guard await store.reply(chatId: chatId, text: t, attachments: files) else { return }
                Haptics.send()
                scrollRequest += 1
                if draft == text { draft = "" }   // unless it was edited while the files went up
                attachments = []
            }
            return
        }
        guard !t.isEmpty else { return }
        Haptics.send()
        scrollRequest += 1
        if text == draft { draft = "" } else { postedDraft = "" }   // the Mac drops its copy on any reply
        store.reply(chatId: chatId, text: t)   // the bubble shows in this frame
    }

    /// Takes a failed or waiting reply back into the composer (sending it again makes a new command).
    private func editReply(_ cid: String) {
        guard let text = store.edit(cid) else { return }
        draft = text
        composerFocused = true
    }
}

#Preview {
    NavigationStack { ChatView(chatId: "local_a2") }
        .environment(RemoteStore(preview: Fixtures.snapshot, messages: Fixtures.messages))
        .environment(AppLock(previewEnabled: false))
        .tint(Theme.clay)
}

/// The reply box: grows from one line to six, then scrolls. A `TextEditor`, because a vertical `TextField`
/// ends editing on Return instead of starting a new line. `returnSends` (input for a terminal session): Return
/// sends the line instead.
struct ComposerField: View {
    @Binding var text: String
    let placeholder: String
    var returnSends = false
    var focused: FocusState<Bool>.Binding
    let send: () -> Void

    var body: some View {
        // The hidden text sizes the box (one to six lines); the editor fills it.
        Text(text.isEmpty ? " " : text + (text.hasSuffix("\n") ? " " : ""))
            .lineLimit(1...6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .hidden()
            .overlay {
                TextEditor(text: $text)
                    .scrollContentBackground(.hidden)
                    .textEditorStyle(.plain)
                    // UITextView's own insets (8 pt top/bottom, 5 pt line padding), so its text sits on the hidden one.
                    .padding(.horizontal, -5)
                    .padding(.vertical, -8)
                    .focused(focused)
                    .onKeyPress(.return, phases: .down) { press in
                        guard returnSends || press.modifiers.contains(.command) else { return .ignored }
                        send()
                        return .handled
                    }
                    .onChange(of: text) { old, new in
                        // The on-screen keyboard's Return arrives as a typed newline at the end.
                        guard returnSends, new.hasSuffix("\n"), new.count == old.count + 1 else { return }
                        text = String(new.dropLast())
                        send()
                    }
            }
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text(placeholder).foregroundStyle(.tertiary).allowsHitTesting(false).lineLimit(1)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(placeholder)
    }
}

/// Where the transcript is scrolled, and how big it is, to tell the user's scrolling from the content growing.
/// `visibleRect` spans the whole screen, behind the top and bottom panels too, and `contentInsets` stays zero
/// for those panels, so the end is measured against the bottom safe-area inset, read separately.
private struct ScrollSpot: Equatable {
    var offset: CGFloat, height: CGFloat, container: CGFloat, visible: CGFloat

    init(_ g: ScrollGeometry) {
        offset = g.contentOffset.y
        height = g.contentSize.height
        container = g.containerSize.height
        visible = g.visibleRect.height
    }

    /// How far the end of the transcript sits below the bottom panel's top edge (negative: pulled past it).
    func endGap(bottomInset: CGFloat) -> CGFloat { height - (offset + visible - bottomInset) }

    func sameSize(as o: ScrollSpot) -> Bool {
        abs(height - o.height) < 0.5 && abs(container - o.container) < 0.5 && abs(visible - o.visible) < 0.5
    }
}
