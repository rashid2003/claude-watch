import SwiftUI
import UIKit
import WatchProtocol

// Managing a chat from the phone: swipe a row right for open on mac / stop, left for what its agent supports
// (rename, archive, delete; end or remove a terminal session). The same items sit in the row's context menu and in
// the chat's own menu. The Mac says per chat what it supports (`SessionInfo.actions`): an older Mac sends none and
// the phone offers none.

/// A step the user still has to take before the command goes: a name, or a confirm.
struct ChatManageRequest: Identifiable, Equatable {
    let chatId: String
    let title: String
    let action: ChatAction
    let isTerminal: Bool
    let window: String?
    var id: String { chatId + "/" + action.rawValue }
}

/// What the phone may do to one chat, from where it is now.
@MainActor
struct ChatManageItems {
    let session: SessionStatus
    let store: RemoteStore
    /// Opens the rename alert or the confirm dialog.
    let ask: (ChatManageRequest) -> Void

    private var id: String { session.id }
    private var info: SessionInfo { session.info }
    var actions: [ChatAction] { info.chatActions }
    private var busy: Bool { !store.canSend(id) || store.isPending(Keys.manage(id)) }

    var canOpenOnMac: Bool {
        (store.bridgeStatus(for: id)?.protocolVersion ?? WireProtocol.unversioned) >= WireProtocol.limitActions
    }
    /// An open shell takes ^C at any time; a chat working where the Mac can stop it shows stop (as the chat's header).
    var isOpenShell: Bool { info.isShell == true && info.openInTerminal == true }
    var canStop: Bool {
        isOpenShell || (session.isWorking && (info.openInTerminal != true || info.isCommand == true))
    }

    func run(_ action: ChatAction) {
        switch action {
        case .rename, .delete, .end:
            let window = info.isTerminalChat ? nil : store.snapshot?.accountName(forProfile: info.profileId)
            ask(ChatManageRequest(chatId: id, title: info.title, action: action, isTerminal: info.isTerminalChat, window: window))
        default:
            Haptics.send()
            Task { await store.manage(.manageChat(chatId: id, action: action)) }
        }
    }

    func openOnMac() { Task { await store.manage(.openOnMac(chatId: id)) } }

    func stop() {
        Haptics.deny()
        store.stop(chatId: id)
    }

    /// Swipe right: reach the chat on the Mac, or stop it.
    var leading: [SwipeAction] {
        var out: [SwipeAction] = []
        if canOpenOnMac {
            out.append(SwipeAction(id: "open", label: "open on mac", symbol: "macwindow", tint: Theme.clay, disabled: !store.canSend(id)) { openOnMac() })
        }
        if canStop {
            out.append(SwipeAction(id: "stop", label: isOpenShell ? "^c" : "stop", symbol: isOpenShell ? "control" : "stop.fill",
                                   tint: Theme.red, disabled: !store.canSend(id)) { stop() })
        }
        return out
    }

    /// Swipe left: what the chat's agent supports.
    var trailing: [SwipeAction] {
        actions.map { a in
            SwipeAction(id: a.rawValue, label: a.label, symbol: Self.symbol(a), tint: Self.tint(a), disabled: busy) { run(a) }
        }
    }

    static func symbol(_ a: ChatAction) -> String {
        switch a {
        case .rename: "pencil"
        case .archive: "archivebox"
        case .unarchive: "tray.and.arrow.up"
        case .delete: "trash"
        case .end: "xmark.circle"
        case .remove: "minus.circle"
        }
    }

    static func tint(_ a: ChatAction) -> Color {
        switch a {
        case .delete, .end: Theme.red
        case .archive, .unarchive, .remove: Theme.yellow
        case .rename: Color.gray
        }
    }

    /// The same, as menu items (row context menu, the chat's menu).
    @ViewBuilder var menuItems: some View {
        if canOpenOnMac || canStop {
            Section {
                if canOpenOnMac {
                    Button { openOnMac() } label: { Label("open on mac", systemImage: "macwindow") }.disabled(!store.canSend(id))
                }
                if canStop {
                    Button(role: .destructive) { stop() } label: {
                        Label(isOpenShell ? "send ^c" : "stop", systemImage: isOpenShell ? "control" : "stop.fill")
                    }
                    .disabled(!store.canSend(id))
                }
            }
        }
        if !actions.isEmpty {
            Section {
                ForEach(actions, id: \.self) { a in
                    Button(role: a == .delete || a == .end ? .destructive : nil) { run(a) } label: {
                        Label(a == .rename ? "rename…" : a.label, systemImage: Self.symbol(a))
                    }
                    .disabled(busy)
                }
            }
        }
        if let note = info.pendingEdit {
            Section(note.text) {
                Button { Task { await store.manage(.restartEdit(id: note.id, chatId: id)) } } label: {
                    Label("restart the window now", systemImage: "arrow.clockwise")
                }
                .disabled(busy)
                Button(role: .destructive) { Task { await store.manage(.cancelEdit(id: note.id, chatId: id)) } } label: {
                    Label("cancel the change", systemImage: "xmark")
                }
                .disabled(busy)
            }
        }
    }
}

// MARK: Dialogs

/// The rename alert and the delete / end confirm for `request`.
struct ChatManageDialogs: ViewModifier {
    @Environment(RemoteStore.self) private var store
    @Binding var request: ChatManageRequest?
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .alert("rename chat", isPresented: binding(.rename), presenting: request) { r in
                TextField("name", text: $name)
                    .font(Theme.mono)
                    .textInputAutocapitalization(.sentences)
                Button("cancel", role: .cancel) {}
                Button("rename") { send(r, title: name) }
                    .disabled(ChatActions.cleanTitle(name) == nil || ChatActions.cleanTitle(name) == r.title)
            } message: { r in
                Text(r.isTerminal ? "saved in the chat's transcript, as /rename does in the terminal"
                                  : "renamed in \(r.window ?? "its claude window")")
            }
            .confirmationDialog(request.map { "\($0.action.label) “\($0.title)”?" } ?? "", isPresented: binding(.delete, .end),
                                titleVisibility: .visible, presenting: request) { r in
                Button(r.action.label, role: .destructive) { send(r, title: nil) }
                Button("cancel", role: .cancel) {}
            } message: { r in
                Text(r.action == .end && r.isTerminal && !MacScope.raw(r.chatId).hasPrefix("cmd-")
                     ? "claude is ended in its terminal on the mac, with what it's doing. the chat is kept: reply to go on."
                     : r.action == .end
                     ? "the session's shell is closed with what runs in it. its window on the mac stays, showing it ended."
                     : "it leaves \(r.window ?? "claude") on the mac. a copy of its record and transcript is kept on the mac, "
                       + "so it can be put back from there.")
            }
            .onChange(of: request) { _, r in if let r, r.action == .rename { name = r.title } }
    }

    private func binding(_ actions: ChatAction...) -> Binding<Bool> {
        Binding(get: { request.map { actions.contains($0.action) } ?? false },
                set: { if !$0 { request = nil } })
    }

    private func send(_ r: ChatManageRequest, title: String?) {
        request = nil
        Haptics.send()
        Task { await store.manage(.manageChat(chatId: r.chatId, action: r.action, title: title)) }
    }
}

extension View {
    func chatManageDialogs(_ request: Binding<ChatManageRequest?>) -> some View { modifier(ChatManageDialogs(request: request)) }
}

// MARK: Swipe row

struct SwipeAction: Identifiable {
    let id: String
    let label: String
    let symbol: String
    let tint: Color
    var disabled = false
    let run: () -> Void
}

/// A list row that slides to show `leading` actions (swipe right) and `trailing` ones (swipe left), for lists built
/// on a ScrollView, where `.swipeActions` doesn't apply. Only a mostly-horizontal pan starts it, so vertical scrolling
/// is never taken; one row is open at a time (`open`); tapping an open row closes it. VoiceOver gets the actions as
/// custom actions.
struct SwipeRow<Content: View>: View {
    let id: String
    @Binding var open: String?
    var leading: [SwipeAction] = []
    var trailing: [SwipeAction] = []
    @ViewBuilder var content: Content

    @State private var settled: CGFloat = 0
    @State private var drag: CGFloat = 0
    static var buttonWidth: CGFloat { 72 }

    private var leadingWidth: CGFloat { CGFloat(leading.count) * Self.buttonWidth }
    private var trailingWidth: CGFloat { CGFloat(trailing.count) * Self.buttonWidth }

    var body: some View {
        let x = settled + drag
        content
            .overlay {
                if settled != 0 {   // an open row: a tap closes it instead of opening the chat
                    Color.clear.contentShape(Rectangle()).onTapGesture { close() }
                }
            }
            .offset(x: x)   // after the overlay, so that slides along and leaves the buttons free to tap
            .background(alignment: .leading) {
                if x > 0 { buttons(leading).frame(width: max(x, 0), alignment: .leading).clipped() }
            }
            .background(alignment: .trailing) {
                if x < 0 { buttons(trailing).frame(width: max(-x, 0), alignment: .trailing).clipped() }
            }
            .clipped()
            .gesture(HorizontalPan(enabled: !leading.isEmpty || !trailing.isEmpty, onChange: changed, onEnd: ended))
            .onChange(of: open) { _, now in if now != id, settled != 0 { withAnimation(.snappy) { settled = 0 } } }
            .accessibilityActions {
                ForEach(leading + trailing) { a in
                    if !a.disabled { Button(a.label) { a.run() } }
                }
            }
    }

    private func buttons(_ actions: [SwipeAction]) -> some View {
        HStack(spacing: 0) {
            ForEach(actions) { a in
                Button {
                    close()
                    a.run()
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: a.symbol).font(.system(size: 15, weight: .semibold))
                        Text(a.label).font(Theme.monoTiny).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .foregroundStyle(.white)
                    .frame(width: Self.buttonWidth)
                    .frame(maxHeight: .infinity)
                    .background(a.tint.opacity(a.disabled ? 0.4 : 1))
                }
                .buttonStyle(.plain)
                .disabled(a.disabled)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    /// Follows the finger, with resistance past the buttons and none at all toward a side with no actions.
    private func changed(_ t: CGFloat) {
        var x = settled + t
        let maxRight = leadingWidth, maxLeft = trailingWidth
        if x > maxRight { x = maxRight + (x - maxRight) * 0.25 }
        if x < -maxLeft { x = -maxLeft + (x + maxLeft) * 0.25 }
        if leading.isEmpty { x = min(x, 0) }
        if trailing.isEmpty { x = max(x, 0) }
        if open != id, x != 0 { open = id }
        drag = x - settled
    }

    private func ended(_ t: CGFloat, _ velocity: CGFloat) {
        let x = settled + t + velocity * 0.15   // a flick counts
        let target: CGFloat = x > leadingWidth / 2 && !leading.isEmpty ? leadingWidth
            : x < -trailingWidth / 2 && !trailing.isEmpty ? -trailingWidth : 0
        if target != 0, settled == 0 { Haptics.send() }
        withAnimation(.snappy) {
            settled = target
            drag = 0
        }
        if target == 0, open == id { open = nil }
    }

    private func close() {
        withAnimation(.snappy) { settled = 0; drag = 0 }
        if open == id { open = nil }
    }
}

/// A pan that only begins when the finger moves mostly sideways, so the ScrollView keeps every vertical drag.
private struct HorizontalPan: UIGestureRecognizerRepresentable {
    var enabled: Bool
    var onChange: (CGFloat) -> Void
    var onEnd: (CGFloat, CGFloat) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let g = UIPanGestureRecognizer()
        g.delegate = context.coordinator
        g.isEnabled = enabled
        return g
    }

    func updateUIGestureRecognizer(_ g: UIPanGestureRecognizer, context: Context) { g.isEnabled = enabled }

    func handleUIGestureRecognizerAction(_ g: UIPanGestureRecognizer, context: Context) {
        let t = g.translation(in: g.view).x
        switch g.state {
        case .began, .changed: onChange(t)
        case .ended: onEnd(t, g.velocity(in: g.view).x)
        case .cancelled, .failed: onEnd(0, 0)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let p = g as? UIPanGestureRecognizer else { return false }
            let v = p.velocity(in: p.view)
            return abs(v.x) > abs(v.y) * 1.5
        }
        // The edge swipe back (navigation) wins at the screen's left edge.
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
            other is UIScreenEdgePanGestureRecognizer
        }
    }
}
