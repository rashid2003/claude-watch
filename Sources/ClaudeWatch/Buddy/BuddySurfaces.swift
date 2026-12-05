import AppKit
import SwiftUI
import WatchCore

// MARK: - Dock tile

/// The app's Dock icon, replaced by the live buddy.
@MainActor
final class BuddyDock {
    private unowned let ctl: BuddyController
    private var enabled = false
    private var timer: Timer?
    private var tileView: BuddyFrameView?

    init(_ ctl: BuddyController) { self.ctl = ctl }

    func setEnabled(_ on: Bool) {
        enabled = on
        timer?.invalidate(); timer = nil
        let tile = NSApp.dockTile
        guard on else { tile.contentView = nil; tileView = nil; tile.badgeLabel = nil; tile.display(); return }
        // Core Graphics, not a SwiftUI host: replacing a hosting view's root view every frame ran
        // a whole SwiftUI update per frame.
        let v = BuddyFrameView(frame: CGRect(origin: .zero, size: tile.size))
        v.background = Self.drawBackground
        tile.contentView = v
        tileView = v
        update()
        redraw()
    }

    /// The rounded square in the mood's color behind the buddy, inset like the old SwiftUI tile.
    static func drawBackground(_ c: inout CGBuddyCanvas, _ size: CGSize, _ mood: BuddyMood) {
        let accent = BuddyPalette.accent(mood)
        let r = CGRect(origin: .zero, size: size).insetBy(dx: 8, dy: 8)
        c.paint(Path(roundedRect: r, cornerRadius: min(96, r.width / 2, r.height / 2), style: .continuous),
                with: .gradient([accent.opacity(0.95), accent.opacity(0.55)], start: CGPoint(x: r.midX, y: r.minY),
                                end: CGPoint(x: r.midX, y: r.maxY)))
        c.translateBy(x: 14, y: 14)   // the buddy is drawn in the square minus 14 pt on each side
        c.scaleBy(x: (size.width - 28) / max(1, size.width), y: (size.height - 28) / max(1, size.height))
    }

    /// 12 fps while something happens, 4 fps asleep, none while the displays sleep.
    private func syncTimer() {
        let want = enabled && ScreenState.shared.isAwake ? BuddyPacing.dockFrame(ctl.mood) : nil
        guard want != timer?.timeInterval else { return }
        timer?.invalidate(); timer = nil
        guard let want else { return }
        timer = Timer.scheduledTimer(withTimeInterval: want, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.redraw() }
        }
        timer?.tolerance = want / 5   // lets macOS batch the wake-ups
    }

    private func redraw() {
        guard enabled, let v = tileView else { return }
        v.style = ctl.prefs.style; v.mood = ctl.mood; v.speed = ctl.speed
        v.needsDisplay = true
        NSApp.dockTile.display()
    }

    func update() {
        guard enabled else { return }
        let n = ctl.state.needsYou.count + ctl.state.errors.count
        let badge = n > 0 ? String(n) : nil
        if NSApp.dockTile.badgeLabel != badge { NSApp.dockTile.badgeLabel = badge }
        syncTimer()
    }
}

// MARK: - Menu bar

/// A small animated face in the menu bar; clicking lists every chat by state.
@MainActor
final class BuddyMenuBar: NSObject, NSMenuDelegate {
    private unowned let ctl: BuddyController
    private var item: NSStatusItem?
    private var timer: Timer?
    private var lastKey = ""

    init(_ ctl: BuddyController) { self.ctl = ctl }

    func setEnabled(_ on: Bool) {
        timer?.invalidate(); timer = nil
        guard on else {
            if let item { NSStatusBar.system.removeStatusItem(item) }
            item = nil; return
        }
        if item == nil {
            let i = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            let m = NSMenu(); m.delegate = self
            i.menu = m
            item = i
        }
        update()
    }

    /// 8 fps while something happens; sleeping barely moves, so 4 fps; none while the displays sleep.
    private func syncTimer() {
        let want = item != nil && ScreenState.shared.isAwake ? BuddyPacing.menuBarFrame(ctl.mood) : nil
        guard want != timer?.timeInterval else { return }
        timer?.invalidate(); timer = nil
        guard let want else { return }
        timer = Timer.scheduledTimer(withTimeInterval: want, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.redraw() }
        }
        timer?.tolerance = want / 5   // lets macOS batch the wake-ups
    }

    func update() {
        guard let button = item?.button else { return }
        // Called every second: only touch the button when something on it changed.
        let tip = "Session Watch · \(ctl.mood.title)"
        if button.toolTip != tip { button.toolTip = tip }
        let n = ctl.state.needsYou.count
        let title = n > 0 ? " \(n)" : ""
        if button.title != title { button.title = title }
        let pos: NSControl.ImagePosition = n > 0 ? .imageLeading : .imageOnly
        if button.imagePosition != pos { button.imagePosition = pos }
        syncTimer()
        if button.image == nil { redraw() }
    }

    private func redraw() {
        guard let button = item?.button else { return }
        // Drawn with Core Graphics when AppKit renders the image: an ImageRenderer ran SwiftUI every frame.
        let (style, mood, speed, t) = (ctl.prefs.style, ctl.mood, ctl.speed, Date.timeIntervalSinceReferenceDate)
        let img = NSImage(size: CGSize(width: 22, height: 22), flipped: true) { rect in
            guard let cg = NSGraphicsContext.current?.cgContext else { return false }
            var c = CGBuddyCanvas(cg)
            BuddyArt.render(&c, size: rect.size, style: style, mood: mood, t: t, speed: speed)
            return true
        }
        img.isTemplate = false
        button.image = img
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let head = NSMenuItem(title: ctl.mood.title, action: nil, keyEquivalent: "")
        head.isEnabled = false
        menu.addItem(head)
        let s = ctl.state
        for (title, chats) in [("Needs you", s.needsYou), ("Errors", s.errors)] where !chats.isEmpty {
            menu.addItem(.separator())
            menu.addItem(header(title))
            for c in chats { menu.addItem(actionItem(c)) }
        }
        if !s.needsAction.isEmpty {
            menu.addItem(item(s.needsAction.count == 1 ? "Ignore it" : "Ignore all \(s.needsAction.count)", #selector(ignoreAll)))
        }
        if !s.working.isEmpty {
            menu.addItem(.separator())
            menu.addItem(header("Working"))
            for c in s.working.prefix(8) { menu.addItem(chatItem(c)) }
        }
        let idle = s.recent.filter { $0.kind == .idle }.prefix(5)
        if !idle.isEmpty {
            menu.addItem(.separator())
            menu.addItem(header("Recent"))
            for c in idle { menu.addItem(chatItem(c)) }
        }
        if !s.ignored.isEmpty {
            menu.addItem(.separator())
            menu.addItem(item("Stop ignoring \(s.ignored.count) chat\(s.ignored.count == 1 ? "" : "s")", #selector(unignore)))
        }
        menu.addItem(.separator())
        menu.addItem(item("Open Session Watch", #selector(openApp)))
    }

    private func header(_ title: String) -> NSMenuItem {
        let h = NSMenuItem(title: title, action: nil, keyEquivalent: ""); h.isEnabled = false
        return h
    }

    private func item(_ title: String, _ action: Selector, _ chatId: String? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
        i.target = self
        i.representedObject = chatId
        return i
    }

    private func chatItem(_ c: BuddyChat) -> NSMenuItem {
        let i = item("\(c.title) — \(c.reason)", #selector(openChat(_:)), c.id)
        i.indentationLevel = 1
        return i
    }

    /// A chat that needs you: click opens it; its submenu also opens it elsewhere or ignores it.
    private func actionItem(_ c: BuddyChat) -> NSMenuItem {
        let i = chatItem(c)
        let sub = NSMenu()
        sub.addItem(item("Open", #selector(openChat(_:)), c.id))
        sub.addItem(item(ctl.elsewhereTitle(c), #selector(openElsewhere(_:)), c.id))
        sub.addItem(.separator())
        sub.addItem(item("Ignore until it changes", #selector(ignoreChat(_:)), c.id))
        i.submenu = sub
        return i
    }

    @objc private func openChat(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let c = ctl.chat(id: id) else { return }
        ctl.open(c)
    }

    @objc private func openElsewhere(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let c = ctl.chat(id: id) else { return }
        ctl.openElsewhere(c)
    }

    @objc private func ignoreChat(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let c = ctl.chat(id: id) else { return }
        ctl.ignore([c])
    }

    @objc private func ignoreAll() { ctl.ignore(ctl.state.needsAction) }
    @objc private func unignore() { ctl.prefs.unignoreAll() }

    @objc private func openApp() { ctl.showApp() }
}
