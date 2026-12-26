import SwiftUI
import WatchProtocol

/// A sub-agent's Agent / Task call in the chat, as its own block: "◐ agent · Explore · Map the parser  0:42" with its
/// current step and counts under it. Live details come from the Mac's work for this chat (`run`); older calls fall
/// back to the call's own result. Tap to read the sub-agent's transcript.
struct SubagentRow: View {
    let message: ChatMessage
    let run: AgentRun?
    /// The chat is working (a call without a result in an idle chat was stopped).
    let chatWorking: Bool
    let open: () -> Void

    static func isAgent(_ m: ChatMessage) -> Bool { m.kind == .tool && (m.toolName == "Agent" || m.toolName == "Task") }

    private var status: LiveWork.Status {
        if let run { return run.status }
        switch message.toolOK {
        case .some(true): return .done
        case .some(false): return .failed
        case .none: return chatWorking ? .running : .stopped
        }
    }

    private var title: String {
        if let run { return run.title }
        let t = message.text
        return t.hasPrefix("Agent: ") ? String(t.dropFirst(7)) : t
    }

    private var detail: String? {
        var parts: [String] = []
        if let run {
            if run.background { parts.append("background") }
            if run.steps > 0 { parts.append(run.steps == 1 ? "1 tool" : "\(run.steps) tools") }
            if let t = run.tokens, t > 0 { parts.append(Self.tokens(t) + " tokens") }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func tokens(_ n: Int) -> String {
        n >= 1000 ? String(format: n >= 100_000 ? "%.0fk" : "%.1fk", Double(n) / 1000) : String(n)
    }

    var body: some View {
        Button(action: open) {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        glyph.fixedSize().frame(minWidth: 10)
                        Text("agent").fontWeight(.semibold).foregroundStyle(Theme.clay).fixedSize()
                        Text(title)
                            .foregroundStyle(status == .running ? .primary : .secondary)
                            .lineLimit(2)
                            .truncationMode(.tail)
                        Spacer(minLength: 4)
                        if let run {
                            Text(Fmt.clock((run.endedAt ?? ctx.date).timeIntervalSince(run.startedAt)))
                                .foregroundStyle(.secondary).monospacedDigit().fixedSize()
                        }
                        Text("›").foregroundStyle(.tertiary).fixedSize()
                    }
                    if let step = run?.step, status == .running {
                        Text("└ " + step)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .padding(.leading, 16)
                    }
                    if let detail {
                        Text(detail).font(Theme.monoTiny).foregroundStyle(.secondary).padding(.leading, 16)
                    }
                }
            }
            .font(Theme.monoSmall)
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            .background(RoundedRectangle(cornerRadius: 4).stroke(Theme.hairline))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Sub-agent \(title), \(status.rawValue)\(run?.step.map { ", " + $0 } ?? "")")
        .accessibilityHint("Opens the sub-agent's transcript")
    }

    @ViewBuilder private var glyph: some View {
        switch status {
        case .running: BusyGlyph(color: Theme.yellow)
        case .done: Text("✓").foregroundStyle(Theme.green)
        case .failed: Text("✗").foregroundStyle(Theme.red)
        case .stopped: Text("■").foregroundStyle(.secondary)
        }
    }
}

/// Which sub-agent's transcript to show.
struct SubagentRoute: Identifiable, Hashable {
    let chatId: String
    /// The chat's Agent tool_use id (the Mac finds the sub-agent from it).
    let agent: String
    let title: String
    var id: String { chatId + "/" + agent }
}

/// One sub-agent's transcript, read-only: its prompt, its text and its tool calls. Refreshes while it runs.
struct SubagentTranscriptView: View {
    let route: SubagentRoute
    @Environment(RemoteStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var messages: [ChatMessage] = []
    @State private var older: String?
    @State private var loaded = false
    @State private var loadingOlder = false
    @State private var failure: String?
    @State private var openFile: FileRoute?

    /// Still running, by the Mac's live work for the chat (nil: not known).
    private var run: AgentRun? {
        (store.work?.agents ?? []).first { $0.id == route.agent || $0.agentId == route.agent }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if let failure {
                        VStack(alignment: .leading, spacing: 8) {
                            StatusLine(ok: false, text: failure)
                            Button("↻ try again") { Task { await load() } }.buttonStyle(.clayLink)
                        }
                        .padding(.vertical, 8)
                    }
                    if older != nil {
                        Button(loadingOlder ? "loading…" : "↑ load earlier") { Task { await loadEarlier() } }
                            .buttonStyle(.clayLink)
                            .disabled(loadingOlder)
                    }
                    if !loaded && failure == nil {
                        LoadingLine(text: "loading the sub-agent's transcript…").padding(.top, 24)
                    } else if loaded && messages.isEmpty {
                        EmptyNote(text: "nothing yet", hint: "the sub-agent's steps show up here as it works")
                    }
                    ForEach(messages) { MessageRow(message: $0) }
                    if run?.status == .running {
                        HStack(spacing: 8) {
                            BusyGlyph(color: Theme.yellow)
                            Text(run?.step ?? "working…").foregroundStyle(Theme.yellow).lineLimit(1)
                        }
                        .font(Theme.monoSmall)
                        .padding(.horizontal, 8)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .defaultScrollAnchor(.bottom)
            .screenBackground()
            .navigationTitle(route.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button { Task { await load() } } label: { Image(systemName: "arrow.clockwise") }
                        .accessibilityLabel("Refresh")
                }
            }
            .refreshable { await load() }
            .opensFiles(chatId: route.chatId, $openFile)
            .task {
                await load()
                // Follow it while it runs (the open chat's live work says when it ends).
                while !Task.isCancelled, run?.status == .running {
                    try? await Task.sleep(for: .seconds(4))
                    if !Task.isCancelled { await load(quiet: true) }
                }
            }
        }
    }

    /// The newest page, merged into what's shown (older pages already loaded stay).
    private func load(quiet: Bool = false) async {
        do {
            let page = try await store.agentMessages(chatId: route.chatId, agent: route.agent, cursor: nil)
            if messages.isEmpty || !loaded {
                messages = page.messages
                older = page.cursor
            } else {
                var byId = Dictionary(messages.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { _, b in b })
                for m in page.messages {
                    if let i = byId[m.id] { messages[i] = m } else { byId[m.id] = messages.count; messages.append(m) }
                }
            }
            loaded = true
            failure = nil
        } catch {
            if !quiet || messages.isEmpty { failure = Self.explain(error) }
            loaded = true
        }
    }

    private func loadEarlier() async {
        guard let cursor = older, !loadingOlder else { return }
        loadingOlder = true
        defer { loadingOlder = false }
        do {
            let page = try await store.agentMessages(chatId: route.chatId, agent: route.agent, cursor: cursor)
            let have = Set(messages.map(\.id))
            messages.insert(contentsOf: page.messages.filter { !have.contains($0.id) }, at: 0)
            older = page.cursor
        } catch {
            failure = Self.explain(error)
        }
    }

    /// What happened, why, and what to do.
    static func explain(_ error: Error) -> String {
        if case RemoteError.server(404, let message) = error, message == "Not found" {
            return "The Mac's Session Watch is too old to show sub-agents. Update it on the Mac. The sub-agent's result still shows in the chat when it ends."
        }
        if case RemoteError.unreachable = error {
            return (error.localizedDescription) + " Check the Mac is awake and online, then try again."
        }
        return error.localizedDescription
    }
}

extension RemoteStore {
    /// A page of one sub-agent's transcript from the chat's Mac (sample messages in the demo).
    func agentMessages(chatId: String, agent: String, cursor: String?) async throws -> MessagesPage {
        if isDemo { return MessagesPage(messages: cursor == nil ? Fixtures.subagentMessages : [], before: nil) }
        guard let client = mac(for: chatId)?.client else {
            throw RemoteError.unreachable("This chat's Mac isn't connected.")
        }
        return try await client.agentMessages(chatId: MacScope.raw(chatId), agent: agent, cursor: cursor)
    }
}

extension Fixtures {
    /// A sub-agent's transcript as the phone shows it.
    static let subagentMessages: [ChatMessage] = [
        ChatMessage(id: "s1", kind: .user, at: now.addingTimeInterval(-185), text: "Survey how the transcript parser handles sidechains."),
        ChatMessage(id: "s2", kind: .assistant, at: now.addingTimeInterval(-180), text: "Looking at `ChatParser` first."),
        ChatMessage(id: "s3", kind: .tool, at: now.addingTimeInterval(-178), text: "Searched “isSidechain”", toolName: "Grep", toolOK: true),
        ChatMessage(id: "s4", kind: .tool, at: now.addingTimeInterval(-170), text: "Read ChatFeed.swift", toolName: "Read", toolOK: true),
        ChatMessage(id: "s5", kind: .tool, at: now.addingTimeInterval(-20), text: "Ran swift test --filter ChatFeed", toolName: "Bash", toolOK: nil),
    ]
}

#Preview("sub-agent rows") {
    VStack(alignment: .leading, spacing: 8) {
        ForEach(Fixtures.work.agents) { a in
            SubagentRow(message: ChatMessage(id: a.id, kind: .tool, at: a.startedAt, text: "Agent: " + a.description,
                                             toolName: "Agent", toolUseId: a.id),
                        run: a, chatWorking: true, open: {})
        }
        SubagentRow(message: ChatMessage(id: "old", kind: .tool, at: .now, text: "Agent: Map the parser", toolName: "Agent",
                                         toolOK: true, toolUseId: "old"),
                    run: nil, chatWorking: false, open: {})
    }
    .padding()
    .screenBackground()
}
