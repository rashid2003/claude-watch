import AppKit
import Combine
import SwiftUI
import WatchCore

/// Owns the buddy: follows the app's snapshots, works out the mood, and keeps the three places
/// (screen pet, Dock tile, menu bar item) in step with the settings.
@MainActor
final class BuddyController: ObservableObject {
    static let shared = BuddyController()

    @Published private(set) var state = BuddyState.asleep
    let prefs = BuddyPrefs.shared
    private(set) var model: WatchModel?
    private var tracker = BuddyTracker()
    private var snapshot: Snapshot?
    private var bag = Set<AnyCancellable>()
    private var tick: Timer?
    private lazy var pet = BuddyPet(self)
    private lazy var dock = BuddyDock(self)
    private lazy var menuBar = BuddyMenuBar(self)

    /// What to draw: a previewed mood wins over the real one.
    var mood: BuddyMood {
        if let p = prefs.preview { return p }
        return state.mood == .celebrating && !prefs.celebrates ? .sleeping : state.mood
    }
    /// How lively the busy walk is: more chats working, faster legs.
    var speed: Double { min(1.8, 1 + 0.2 * Double(max(0, state.working.count - 1))) }

    func start(_ model: WatchModel) {
        guard self.model == nil else { return }
        self.model = model
        model.$snapshot.receive(on: DispatchQueue.main).sink { [weak self] s in
            self?.snapshot = s
            self?.refresh()
        }.store(in: &bag)
        prefs.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
            // Settings change after the publisher fires; apply on the next turn.
            DispatchQueue.main.async { self?.apply(); self?.refresh() }
        }.store(in: &bag)
        // Lets the celebration end by itself.
        tick = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        tick?.tolerance = 0.2
        apply()
    }

    private func refresh() {
        let s = tracker.update(snapshot, ignored: prefs.ignored)
        if s != state { state = s }
        pet.update()
        dock.update()
        menuBar.update()
    }

    private func apply() {
        pet.setVisible(prefs.showPet)
        dock.setEnabled(prefs.showDock)
        menuBar.setEnabled(prefs.showMenuBar)
        objectWillChange.send()
    }

    func open(_ chat: BuddyChat) {
        guard let model else { return }
        BuddyOpen.open(chat, model: model)
    }

    /// Click on the buddy: the chat that needs attention, else the one working, else the app.
    func clicked() {
        if let c = state.urgent, state.mood != .sleeping { open(c) } else { model?.showMain(.chats) }
    }

    /// Stops `chats` counting as needing you until something new happens in them.
    func ignore(_ chats: [BuddyChat]) {
        let sessions = snapshot?.accounts.flatMap(\.sessions) ?? []
        prefs.ignore(chats.compactMap { c in sessions.first { $0.id == c.id }.map { (id: $0.id, lastActivityAt: $0.info.lastActivityAt) } })
        refresh()
    }

    /// The other place from the setting: Session Watch if clicks go where the chat runs, and back.
    func openElsewhere(_ chat: BuddyChat) {
        guard let model else { return }
        if prefs.opensIn(terminal: chat.isTerminal) == .sessionWatch { BuddyOpen.openWhereItRuns(chat, model: model) }
        else { model.reveal(chatId: chat.id) }
    }

    func elsewhereTitle(_ chat: BuddyChat) -> String {
        prefs.opensIn(terminal: chat.isTerminal) == .sessionWatch
            ? (chat.isTerminal ? "Open in its terminal" : "Open in the Claude app") : "Show in Session Watch"
    }

    /// Any chat the buddy knows, by id.
    func chat(id: String) -> BuddyChat? {
        (state.needsAction + state.recent + state.working + state.ignored).first { $0.id == id }
    }

    /// Every chat that needs you or broke, in Session Watch.
    func showNeedsAction() { model?.showMain(.chats) }

    func showApp() { model?.showMain() }

    /// Until when a closed celebration bubble stays hidden.
    private var bubbleHiddenUntil = Date.distantPast

    /// The bubble's ×: ignores the chat it's about (until it changes); a celebration just goes away.
    func closeBubble() {
        if let c = state.urgent, state.mood == .needsYou || state.mood == .error { ignore([c]) }
        else { bubbleHiddenUntil = Date().addingTimeInterval(BuddyTracker.celebrationSeconds + 1); objectWillChange.send(); refresh() }
    }

    var bubbleCloseHelp: String {
        state.mood == .needsYou || state.mood == .error ? "Ignore this until the chat changes" : "Close"
    }

    /// The speech bubble text, or nil when the buddy has nothing to say.
    var bubble: (title: String, subtitle: String)? {
        guard prefs.showBubble else { return nil }
        if mood == .celebrating, Date() < bubbleHiddenUntil { return nil }
        let more = state.needsYou.count > 1 ? " (+\(state.needsYou.count - 1) more)" : ""
        switch mood {
        case .needsYou:
            guard let c = state.urgent, state.mood == .needsYou else { return ("Needs you!", "Preview") }
            return (c.title + more, c.reason)
        case .error:
            guard let c = state.urgent, state.mood == .error else { return ("Something broke", "Preview") }
            return (c.title, c.reason)
        case .celebrating:
            guard let c = state.urgent, state.mood == .celebrating else { return ("All done!", "Preview") }
            return (c.title, "Finished")
        default: return nil
        }
    }
}
