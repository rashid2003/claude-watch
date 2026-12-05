import AppKit
import SwiftUI
import WatchCore

/// The character on the screen: a small transparent panel above the Dock. It stays on every Space,
/// can be dragged, and strolls along the bottom while agents work.
@MainActor
final class BuddyPet {
    private unowned let ctl: BuddyController
    private var panel: NSPanel?
    private var timer: Timer?
    private var home = CGPoint.zero
    private var phase = 0.0
    private var offset: CGFloat = 0
    let walk = PetWalk()
    static let size = CGSize(width: 260, height: 320)   // room for the biggest pet and bubble
    /// The panel hugs the pet and bubble so its transparent part doesn't block clicks.
    private var wanted: CGSize {
        CGSize(width: max(210, 112 * ctl.prefs.scale + 50), height: 112 * ctl.prefs.scale + (ctl.bubble != nil ? 66 : 6))
    }

    init(_ ctl: BuddyController) { self.ctl = ctl }

    func setVisible(_ on: Bool) {
        if on { show() } else { hide() }
    }

    private func show() {
        if panel == nil { build() }
        panel?.orderFrontRegardless()
        shown = true
        update()
    }

    private func hide() {
        shown = false
        timer?.invalidate(); timer = nil
        panel?.orderOut(nil)
        syncPaused()
    }

    private var shown = false

    /// Follows the buddy's state (the controller calls it on every refresh, at least once a second):
    /// places the window once, and keeps the 30 fps mover running only while the pet walks or eases
    /// back home. Standing still, nothing ticks.
    func update() {
        guard shown else { return }
        step()
        syncTimer()
        syncPaused()
    }

    private func syncTimer() {
        let moving = shown && ScreenState.shared.isAwake
            && BuddyPacing.petMoves(mood: ctl.mood, walks: ctl.prefs.walks, offset: Double(offset))
        if moving, timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 1 / 30, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.step(); self?.syncTimer() }
            }
        } else if !moving, let t = timer {
            t.invalidate(); timer = nil
        }
    }

    /// The drawing stops while nobody can see the pet (hidden, covered, displays asleep).
    private func syncPaused() {
        let visible = shown && ScreenState.shared.isAwake && (panel?.occlusionState.contains(.visible) ?? false)
        if walk.paused == visible { walk.paused = !visible }
    }

    private func build() {
        let p = NSPanel(contentRect: CGRect(origin: .zero, size: Self.size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.isMovableByWindowBackground = true
        p.hidesOnDeactivate = false
        let host = NSHostingView(rootView: BuddyPetView(ctl: ctl, walk: walk))
        host.frame = CGRect(origin: .zero, size: Self.size)
        // The panel is sized by `step`; without this every animation frame also recomputed the
        // hosting view's constraints and the window's min/max size.
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        p.contentView = host
        panel = p
        let vf = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        let x = ctl.prefs.petHomeX ?? vf.maxX - Self.size.width - 90
        home = CGPoint(x: min(max(x, vf.minX), vf.maxX - Self.size.width), y: vf.minY - 4)
        p.setFrameOrigin(home)
        let nc = NotificationCenter.default
        // Dragged while the mover is off: wherever it lands becomes home (`step` does this while it runs).
        nc.addObserver(forName: NSWindow.didMoveNotification, object: p, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.noteDrag() }
        }
        nc.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: p, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncPaused() }
        }
        ScreenState.shared.observe { [weak self] in self?.update(); self?.syncPaused() }
    }

    private func noteDrag() {
        guard let p = panel, NSEvent.pressedMouseButtons & 1 != 0, p.frame.contains(NSEvent.mouseLocation) else { return }
        home = p.frame.origin; offset = 0
        ctl.prefs.petHomeX = home.x
    }

    private func step() {
        guard let p = panel else { return }
        let vf = (p.screen ?? NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        if NSEvent.pressedMouseButtons & 1 != 0, p.frame.contains(NSEvent.mouseLocation) {
            // The user is dragging: wherever it lands becomes home.
            home = p.frame.origin; offset = 0
            ctl.prefs.petHomeX = home.x
            return
        }
        if ctl.mood == .busy, ctl.prefs.walks {
            phase += (1 / 30) * 0.7 * ctl.speed
            let reach = min(150, max(0, min(home.x - vf.minX, vf.maxX - wanted.width - home.x)) + 40)
            let target = CGFloat(sin(phase)) * reach
            // Only on a turn: every write to a @Published re-evaluates the whole pet view.
            let left = cos(phase) < 0
            if walk.facingLeft != left { walk.facingLeft = left }
            offset += (target - offset) * 0.25
        } else {
            offset *= 0.9
            if abs(offset) < 0.3 { offset = 0 }
        }
        let size = wanted
        let x = min(max(home.x + offset, vf.minX), vf.maxX - size.width)
        let y = max(home.y, vf.minY - 4)
        let f = CGRect(x: x, y: y, width: size.width, height: size.height)
        // Walking only moves the window: `setFrameOrigin` leaves its content alone, where
        // `setFrame(_:display: true)` laid out and redrew the SwiftUI view on every step.
        if p.frame.size != size { p.setFrame(f, display: true) }
        else if abs(p.frame.minX - f.minX) > 0.1 || abs(p.frame.minY - f.minY) > 0.1 { p.setFrameOrigin(f.origin) }
    }
}

final class PetWalk: ObservableObject {
    @Published var facingLeft = false
    /// Nobody can see the pet: its animation stops.
    @Published var paused = false
}

struct BuddyPetView: View {
    @ObservedObject var ctl: BuddyController
    @ObservedObject var walk: PetWalk
    @ObservedObject private var prefs = BuddyPrefs.shared
    @State private var hover = false
    var side: CGFloat { 112 * prefs.scale }

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            if let b = ctl.bubble {
                BubbleView(title: b.title, subtitle: b.subtitle, color: BuddyPalette.accent(ctl.mood),
                           closeHelp: ctl.bubbleCloseHelp, onClose: hover ? { ctl.closeBubble() } : nil)
                    .transition(.scale(scale: 0.6, anchor: .bottom).combined(with: .opacity))
            }
            BuddyFrame(style: prefs.style, mood: ctl.mood, speed: ctl.speed, facingLeft: walk.facingLeft,
                       frameInterval: walk.paused ? nil : BuddyPacing.petFrame(ctl.mood))
                .frame(width: side, height: side)
                .scaleEffect(hover ? 1.08 : 1, anchor: .bottom)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .animation(.spring(response: 0.35, dampingFraction: 0.6), value: ctl.bubble?.title)
        .animation(.easeOut(duration: 0.15), value: hover)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { ctl.clicked() }
        .contextMenu { BuddyMenuContent(ctl: ctl) }
    }
}

struct BubbleView: View {
    var title: String, subtitle: String, color: Color
    var closeHelp = "Close"
    /// Shown as an × on the bubble's corner while the pointer is over the buddy.
    var onClose: (() -> Void)? = nil
    var body: some View {
        bubble.overlay(alignment: .topTrailing) {
            if let onClose {
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.55))
                }
                .buttonStyle(.plain)
                .help(closeHelp)
                .offset(x: 6, y: -6)
                .transition(.opacity)
            }
        }
    }

    private var bubble: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12, weight: .bold, design: .rounded)).lineLimit(1)
                Text(subtitle).font(.system(size: 10, weight: .medium, design: .rounded)).opacity(0.85).lineLimit(1)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 11).padding(.vertical, 6)
            .frame(maxWidth: 190)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(color.gradient))
            .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
            Triangle().fill(color).frame(width: 14, height: 7)
        }
        .padding(.bottom, 2)
    }
}

struct Triangle: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path(); p.move(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.midX, y: r.maxY)); p.closeSubpath(); return p
    }
}

/// The right-click menu: what needs you (each with open / ignore), the other chats, then the
/// buddy's own switches.
struct BuddyMenuContent: View {
    @ObservedObject var ctl: BuddyController
    @ObservedObject private var prefs = BuddyPrefs.shared
    var body: some View {
        let s = ctl.state
        let action = s.needsAction
        if !action.isEmpty {
            Text("Needs action (\(action.count))")
            ForEach(action) { c in
                Menu("\(Self.mark(c.kind))  \(c.title)  ·  \(c.reason)") {
                    Button("Open") { ctl.open(c) }
                    Button(ctl.elsewhereTitle(c)) { ctl.openElsewhere(c) }
                    Divider()
                    Button("Ignore until it changes") { ctl.ignore([c]) }
                }
            }
            Button(action.count == 1 ? "Ignore it" : "Ignore all \(action.count)") { ctl.ignore(action) }
            Button("Show all in Session Watch") { ctl.showNeedsAction() }
            Divider()
        }
        let others = s.recent.filter { $0.kind == .working || $0.kind == .idle }
        if s.recent.isEmpty { Text("No chats yet") }
        ForEach(others.prefix(8)) { c in
            Button("\(Self.mark(c.kind))  \(c.title)  ·  \(c.reason)") { ctl.open(c) }
        }
        if !s.ignored.isEmpty {
            Button("Stop ignoring \(s.ignored.count) chat\(s.ignored.count == 1 ? "" : "s")") { prefs.unignoreAll() }
        }
        Divider()
        Menu("Clicking a chat opens") {
            Picker("Terminal chats", selection: $prefs.terminalOpensIn) {
                Text("Its terminal tab").tag(OpenTarget.native)
                Text("Session Watch").tag(OpenTarget.sessionWatch)
            }
            Picker("Claude app chats", selection: $prefs.desktopOpensIn) {
                Text("Its Claude app window").tag(OpenTarget.native)
                Text("Session Watch").tag(OpenTarget.sessionWatch)
            }
        }
        Picker("Character", selection: $prefs.style) {
            ForEach(BuddyStyle.allCases) { Text($0.title).tag($0) }
        }
        Button("Open Session Watch") { ctl.showApp() }
        Button("Hide buddy") { prefs.showPet = false }
    }
    static func mark(_ k: BuddyChat.Kind) -> String {
        switch k { case .needsYou: "🙋"; case .error: "⚠️"; case .working: "⚙️"; case .idle: "💤" }
    }
}
