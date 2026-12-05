import SwiftUI
import WatchProtocol

/// A chat stopped on a usage limit: why, and the ways out the Mac can run (continue, another account, at reset,
/// retry now, open on the Mac). Only what can work is shown; older Macs get "continue" and "retry now".
struct LimitCard: View {
    @Environment(RemoteStore.self) private var store
    let session: SessionStatus
    /// Sends "continue" through the chat's reply path (keeps the draft handling in one place).
    let onContinue: () -> Void

    private var snap: Snapshot? { store.snapshot }
    private var chatId: String { session.id }
    private var macHasActions: Bool {
        (store.bridgeStatus(for: chatId)?.protocolVersion ?? WireProtocol.unversioned) >= WireProtocol.limitActions
    }

    private var actions: [LimitAction] {
        guard let snap else { return [] }
        let all = LimitPolicy.actions(for: session, in: snap)
        return macHasActions ? all : all.filter { $0 == .continueNow || $0 == .retryNow }
    }

    private var targets: [ContinueTarget] { snap.map { LimitPolicy.continueTargets(for: session, in: $0) } ?? [] }
    private var scheduled: ScheduledContinue? { snap?.scheduled(forChat: chatId) }
    private var busy: Bool { !store.canSend(chatId) || store.isPending(Keys.limit(chatId)) || store.isPending(Keys.reply(chatId)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("✗").foregroundStyle(Theme.red).fixedSize()
                Text(headline).fixedSize(horizontal: false, vertical: true)
            }
            .font(Theme.monoSmall)
            if let c = scheduled { countdown(c) }
            let rest = actions.filter { $0 != .continueNow && !($0 == .waitForReset && scheduled != nil) }
            if actions.contains(.continueNow) {
                Button("⟳ continue", action: onContinue)
                    .buttonStyle(.clay)
                    .disabled(busy)
            }
            if !rest.isEmpty {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(rest, id: \.self) { a in button(a) }
                }
            }
            if store.isPending(Keys.limit(chatId)) {
                HStack(spacing: 6) { BusyGlyph(); Text("asking the Mac…") }
                    .font(Theme.monoTiny).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.background))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.red.opacity(0.6), lineWidth: 1))
        .animation(.snappy, value: actions)
        .animation(.snappy, value: scheduled)
    }

    /// "Usage limit reached · resets 4:50pm"
    private var headline: String {
        let text = session.tail.lastRateLimit?.text ?? "stopped on a usage limit"
        let reset = snap.flatMap { LimitPolicy.resetAt(session, account: $0.account(for: session)) }
        return text + (reset.map { " · resets " + Fmt.time($0) } ?? "")
    }

    private func countdown(_ c: ScheduledContinue) -> some View {
        HStack(spacing: 8) {
            TimelineView(.periodic(from: .now, by: 1)) { t in
                Text("⏲ continues " + (c.fireAt > t.date ? "in " + Fmt.clock(c.fireAt.timeIntervalSince(t.date)) : "now"))
                    .foregroundStyle(Theme.clay)
                    .monospacedDigit()
            }
            if let note = c.note { Text("· " + note).foregroundStyle(.secondary).lineLimit(1) }
            Spacer(minLength: 4)
            Button("cancel") { Task { await store.perform(.cancelScheduledContinue(chatId: chatId)) } }
                .buttonStyle(LinkButtonStyle(color: Theme.red))
                .disabled(busy)
        }
        .font(Theme.monoSmall)
    }

    @ViewBuilder private func button(_ a: LimitAction) -> some View {
        switch a {
        case .continueNow:
            EmptyView()
        case .otherAccount:
            Menu {
                ForEach(targets) { t in
                    Button(t.accountName + (t.fiveHour.map { " · 5h \(Int($0.rounded()))%" } ?? "")) {
                        Haptics.send()
                        Task { await store.perform(.continueElsewhere(chatId: chatId, toProfileId: t.profileId)) }
                    }
                }
            } label: {
                label("⇄ other account")
            }
            .disabled(busy)
            .accessibilityHint("Copies the chat to an account under its limit and continues it there")
        case .waitForReset:
            if scheduled == nil {
                action("⏲ at reset") { .scheduleContinue(chatId: chatId) }
                    .accessibilityHint("Sends continue by itself when the limit resets")
            }
        case .retryNow:
            if let it = snap.flatMap({ LimitPolicy.retryItem(for: session, in: $0) }) {
                Button { Task { await store.perform(.retry(itemId: it.id)) } } label: { label("↻ retry now") }
                    .disabled(busy || store.isPending(Keys.queue(it.id)))
                    .accessibilityHint("Retries from the Mac's queue now, even if the limit hasn't reset")
            }
        case .openOnMac:
            action(session.info.isTerminalChat ? "▸ open in terminal" : "▸ open in Claude") { .openOnMac(chatId: chatId) }
                .accessibilityHint("Brings the chat up on the Mac")
        }
    }

    private func action(_ title: String, _ command: @escaping () -> RemoteCommand) -> some View {
        Button { Task { await store.perform(command()) } } label: { label(title) }
            .disabled(busy)
    }

    private func label(_ title: String) -> some View {
        Text(title)
            .font(Theme.monoSmall)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(busy ? Color.secondary : Color.primary)
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.25)))
            .contentShape(Rectangle())
    }
}
