import SwiftUI
import WatchProtocol

/// Every chat of every account, grouped by what it needs from you.
struct ChatsView: View {
    @Environment(RemoteStore.self) private var store
    @State private var search = ""
    @SceneStorage("chats.account") private var accountFilter: String?   // account id; nil = all
    /// The row slid open (one at a time), and the rename / confirm waiting on the user.
    @State private var openSwipe: String?
    @State private var manageRequest: ChatManageRequest?
    var scrollToTop = 0

    private struct Groups {
        var needsYou: [SessionStatus] = []
        var working: [SessionStatus] = []
        var recent: [SessionStatus] = []
        /// Terminal chats no window on the Mac has open.
        var closed: [SessionStatus] = []
        var isEmpty: Bool { needsYou.isEmpty && working.isEmpty && recent.isEmpty && closed.isEmpty }
    }

    private var groups: Groups {
        guard let snap = store.snapshot else { return Groups() }
        var g = Groups()
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        for s in snap.sessions where !s.info.isArchived {
            if let f = accountFilter, snap.account(for: s)?.id != f, s.info.profileId != f { continue }
            if !q.isEmpty, !s.info.title.lowercased().contains(q), !s.info.cwd.lowercased().contains(q) { continue }
            // An open shell "works" only while it prints: it stays in one place, or its row would jump under the finger.
            let openShell = s.info.isShell == true && s.info.openInTerminal == true
            if snap.needsYou(s) { g.needsYou.append(s) } else if s.isWorking, !openShell { g.working.append(s) }
            else if s.isClosed { g.closed.append(s) } else { g.recent.append(s) }
        }
        return g
    }

    var body: some View {
        let g = groups
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                StatusStrip(section: filterName.map { "chats · \(AccountSwitcher.shortName($0))" } ?? "chats")
                AccountSwitcher(selection: $accountFilter)
                BuddyBanner()
                UpdateNotices()   // update banner + announcement cards (AppUpdates.swift)
                if store.snapshot == nil {
                    Divider()
                    EmptyNote(text: "waiting for your mac…", hint: "chats appear once ClaudeWatch answers", busy: true)
                } else if g.isEmpty {
                    Divider()
                    if !search.isEmpty {
                        EmptyNote(text: "nothing matches “\(search)”", hint: "titles and folders are searched")
                    } else if filterName != nil {
                        EmptyNote(text: "no chats on this account", hint: "tap all to see every account")
                    } else {
                        EmptyNote(text: "no chats yet", hint: "start one with + below")
                    }
                }
                section("needs you", g.needsYou, color: Theme.clay)
                section("working", g.working, color: Theme.yellow)
                section("recent", g.recent, color: .secondary)
                section("not open on your mac", g.closed, color: Color(.tertiaryLabel))
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
            .animation(.snappy, value: g.needsYou.map(\.id))
            .animation(.snappy, value: g.working.map(\.id))
            .animation(.snappy, value: accountFilter)
        }
        .scrollToTop(on: scrollToTop)
        .dockClearance()
        .screenBackground()
        .navigationTitle("chats")
        .remoteHeader()
        .searchable(text: $search, prompt: "search chats")
        .refreshable { store.reconnect() }
        .chatManageDialogs($manageRequest)
        .onChange(of: store.snapshot?.accounts.map(\.id)) { _, ids in
            // The chosen account went away (signed out, merged): fall back to all.
            if let f = accountFilter, let ids, !ids.contains(f) { accountFilter = nil }
        }
    }

    private var filterName: String? {
        accountFilter.flatMap { id in store.snapshot?.accounts.first { $0.id == id }?.profile.name }
    }

    @ViewBuilder
    private func section(_ title: String, _ rows: [SessionStatus], color: Color) -> some View {
        if !rows.isEmpty {
            Divider()
            SectionTitle(title: title, count: rows.count) {
                Circle().fill(color).frame(width: 6, height: 6)
            }
            ForEach(rows) { s in
                let items = ChatManageItems(session: store.session(s.id) ?? s, store: store) { manageRequest = $0 }
                SwipeRow(id: s.id, open: $openSwipe, leading: items.leading, trailing: items.trailing) {
                    NavigationLink(value: ChatRoute(id: s.id)) { SessionRowView(session: s, showAccount: accountFilter == nil) }
                        .buttonStyle(.row)
                        .foregroundStyle(.primary)
                        .background(Theme.background)
                }
                .contextMenu { items.menuItems }
                .transition(.opacity.combined(with: .move(edge: .top)))
                // The lazy stack keys rows by id across sections; a chat moving from working to recent
                // could otherwise keep showing its old row.
                .id("\(title)/\(s.id)")
            }
        }
    }
}

#Preview {
    NavigationStack {
        ChatsView()
            .navigationDestination(for: ChatRoute.self) { ChatView(chatId: $0.id) }
    }
    .environment(RemoteStore(preview: Fixtures.snapshot))
    .environment(AppLock(previewEnabled: false))
    .tint(Theme.clay)
}
