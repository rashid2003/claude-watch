import SwiftUI
import WatchCore

/// Where clicking a chat (the buddy, its menus, a Mac notification) takes you.
enum OpenTarget: String, CaseIterable, Identifiable {
    case native         // where the chat runs: its terminal tab, or its Claude app window
    case sessionWatch   // the chat in Session Watch's own window
    var id: String { rawValue }
}

/// The buddy's settings. Kept in UserDefaults (not config.json) so they never touch the shared config.
final class BuddyPrefs: ObservableObject {
    static let shared = BuddyPrefs()
    private let d = UserDefaults.standard

    @Published var style: BuddyStyle { didSet { d.set(style.rawValue, forKey: "buddy.style"); shareSync() } }
    @Published var showPet: Bool { didSet { d.set(showPet, forKey: "buddy.pet") } }
    @Published var showDock: Bool { didSet { d.set(showDock, forKey: "buddy.dock") } }
    @Published var showMenuBar: Bool { didSet { d.set(showMenuBar, forKey: "buddy.menubar") } }
    /// Screen pet size: 0.7 (small) to 1.6 (large).
    @Published var scale: Double { didSet { d.set(scale, forKey: "buddy.scale") } }
    @Published var walks: Bool { didSet { d.set(walks, forKey: "buddy.walks") } }
    @Published var showBubble: Bool { didSet { d.set(showBubble, forKey: "buddy.bubble") } }
    @Published var celebrates: Bool { didSet { d.set(celebrates, forKey: "buddy.celebrate") } }
    @Published var terminalOpensIn: OpenTarget { didSet { d.set(terminalOpensIn.rawValue, forKey: "open.terminal") } }
    @Published var desktopOpensIn: OpenTarget { didSet { d.set(desktopOpensIn.rawValue, forKey: "open.desktop") } }
    /// Chats you ignored while they needed you or had broken: id → their last activity then.
    @Published private(set) var ignored: [String: Date] { didSet { d.set(ignored.mapValues(\.timeIntervalSince1970), forKey: "buddy.ignored"); shareSync() } }
    /// Forces a mood so you can see each animation; nil follows the real chats. Not saved.
    @Published var preview: BuddyMood?

    var isAnythingOn: Bool { showPet || showDock || showMenuBar }

    /// What the iPhone's buddy follows. Read from the bridge's queues, so it's kept apart from the published values.
    var sync: BuddySync { syncLock.withLock { shared } }
    var onSync: (() -> Void)?
    private let syncLock = NSLock()
    private var shared = BuddySync(style: BuddyStyle.blobby.rawValue)
    private func shareSync() {
        let now = BuddySync(style: style.rawValue, ignored: ignored)
        guard syncLock.withLock({ () -> Bool in defer { shared = now }; return shared != now }) else { return }
        onSync?()
    }

    private init() {
        style = BuddyStyle(rawValue: d.string(forKey: "buddy.style") ?? "") ?? .blobby
        showPet = d.object(forKey: "buddy.pet") as? Bool ?? true
        showDock = d.object(forKey: "buddy.dock") as? Bool ?? false
        showMenuBar = d.object(forKey: "buddy.menubar") as? Bool ?? false
        scale = d.object(forKey: "buddy.scale") as? Double ?? 1
        walks = d.object(forKey: "buddy.walks") as? Bool ?? true
        showBubble = d.object(forKey: "buddy.bubble") as? Bool ?? true
        celebrates = d.object(forKey: "buddy.celebrate") as? Bool ?? true
        terminalOpensIn = OpenTarget(rawValue: d.string(forKey: "open.terminal") ?? "") ?? .native
        desktopOpensIn = OpenTarget(rawValue: d.string(forKey: "open.desktop") ?? "") ?? .native
        ignored = (d.dictionary(forKey: "buddy.ignored") as? [String: Double] ?? [:]).mapValues { Date(timeIntervalSince1970: $0) }
        shared = BuddySync(style: style.rawValue, ignored: ignored)
        #if DEBUG
        if let m = ProcessInfo.processInfo.environment["SW_BUDDY_MOOD"] { preview = BuddyMood(rawValue: m) }
        if let s = ProcessInfo.processInfo.environment["SW_BUDDY_STYLE"], let st = BuddyStyle(rawValue: s) { style = st }
        #endif
    }

    func opensIn(terminal: Bool) -> OpenTarget { terminal ? terminalOpensIn : desktopOpensIn }

    /// Hides a chat from "needs you" / errors until something new happens in it.
    func ignore(_ chats: [(id: String, lastActivityAt: Date)]) {
        var m = ignored
        for c in chats { m[c.id] = c.lastActivityAt }
        // Forget ignores older than a week: those chats moved on long ago.
        let cutoff = Date().addingTimeInterval(-7 * 86400)
        ignored = m.filter { $0.value > cutoff }
    }

    func unignoreAll() { ignored = [:] }

    /// Where the pet last rested (screen x of its left edge), if the user moved it.
    var petHomeX: CGFloat? {
        get { d.object(forKey: "buddy.homeX") as? CGFloat }
        set { d.set(newValue, forKey: "buddy.homeX") }
    }
}
