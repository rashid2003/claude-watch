import Foundation
import Observation
import UIKit
import WatchProtocol

struct Toast: Identifiable, Equatable {
    let id = UUID()
    var message: String
    var isError: Bool
    /// Other ways to get it done, offered as buttons (a failure the Mac explained: `DeliveryIssue`).
    var offer: FallbackOffer? = nil
}

/// The fallbacks a failure leaves, for one chat. `text`: what a take-over sends as the background run's message.
struct FallbackOffer: Equatable {
    var chatId: String
    var fallbacks: [DeliveryFallback]
    var text: String?
    /// The failed command, for `retry`.
    var cid: String?
    /// A new chat the Claude window couldn't start, for `startInBackground`.
    var newChat: NewChatAgain? = nil

    struct NewChatAgain: Equatable {
        var profileId: String, cwd: String, prompt: String, attachments: [String]
    }
}

enum DeepLink: Equatable {
    case chat(String)
    case account(String)

    /// `sessionwatch://chat/<id>` (from the Live Activity).
    init?(url: URL) {
        guard let id = AppLink.chatId(url) else { return nil }
        self = .chat(id)
    }
}

/// One chat, observed on its own: a row or the chat screen reads its chat here, so a change to one chat (its tail,
/// work, tasks, tokens: the fields that move while Claude works) redraws only that chat's views, not every list.
@Observable @MainActor
final class ChatModel {
    let id: String
    fileprivate(set) var status: SessionStatus?
    init(id: String, status: SessionStatus?) { self.id = id; self.status = status }
}

/// Everything the screens show, fed by one WebSocket per paired Mac (`MacLink`) plus a few REST calls. The Macs'
/// snapshots are merged into one (`Snapshot.merged`, ids of every Mac but the first tagged with it, `MacScope`), so the
/// lists show every Mac at once or the one picked in `macFilter`. Commands go through here so their pending state and
/// failures surface in one place, and each goes to the Mac that owns its chat or account.
@Observable @MainActor
final class RemoteStore {
    enum Connection: Equatable {
        case connecting, connected, reconnecting, offline
    }

    /// Every paired Mac, in order. The first one's ids aren't tagged; it drives the Live Activity and the widgets.
    private(set) var macs: [MacLink] = []
    /// The Mac the lists show; nil = every Mac. Only offered with more than one Mac.
    var macFilter: String? {
        didSet {
            guard macFilter != oldValue else { return }
            UserDefaults.standard.set(macFilter, forKey: Self.macFilterKey)
            rebuild()
        }
    }
    /// The Macs' snapshots merged (only `macFilter`'s when one is picked). Reading it observes the lists' view of it:
    /// a change only to a chat's fast fields (tail, work, tasks, tokens, last activity) doesn't redraw its readers;
    /// those fields are read through `chat(_:)`.
    var snapshot: Snapshot? {
        _ = snapshotVersion
        return _snapshot
    }
    @ObservationIgnored private var _snapshot: Snapshot?
    @ObservationIgnored private var _shape: Shape?
    private var snapshotVersion = 0
    @ObservationIgnored private var chatModels: [String: ChatModel] = [:]
    /// When the newest snapshot on screen arrived (from a Mac, or from the disk cache).
    var lastUpdated: Date? { shown.compactMap(\.lastUpdated).max() }
    /// The best link among the Macs on screen: connected while any of them is.
    var connection: Connection { Self.best(shown.map(\.connection)) }
    private(set) var lastError: String?
    /// While no Mac on screen is connected: why, when the relay said ("Your Mac is asleep since 23:13. …"; with
    /// several Macs, the first such Mac by name). nil when it didn't say, or something is connected.
    func offlineNote(now: Date = Date()) -> String? {
        guard connection != .connected else { return nil }
        let named = hasSeveralMacs
        return shown.lazy.compactMap { $0.offlineNote(now: now, named: named) }.first
    }
    /// The phone and a Mac speak different protocol versions: which one should be updated. Both keep working.
    var versionHint: WireProtocol.Hint? {
        guard !isDemo else { return nil }
        for m in macs {
            if let s = m.bridgeStatus, let h = s.hint(), h != dismissedHint { return h }
        }
        return nil
    }
    /// The hint the user closed; it stays hidden until the next launch or a different hint.
    var dismissedHint: WireProtocol.Hint?

    /// The first Mac's (a single Mac's) status and pairing.
    var bridgeStatus: BridgeStatus? { macs.first?.bridgeStatus }
    var credentials: Credentials? { macs.first?.credentials }

    // The chat on screen.
    private(set) var openChatId: String?
    private(set) var messages: [ChatMessage] = [] { didSet { messagesRevision &+= 1 } }
    /// Goes up on every change to `messages`: the chat screen rebuilds its rows only when this moves.
    private(set) var messagesRevision = 0
    /// Where the page before `messages` starts; nil at the start of the chat.
    private(set) var olderCursor: OlderCursor?
    private(set) var loadingOlder = false
    private(set) var messagesLoaded = false
    /// The transcript on screen came from the disk cache and the Mac's copy hasn't arrived yet.
    private(set) var messagesStale = false
    /// What the open chat is doing (running tools, subagents, background tasks), from the Mac's `.work`.
    private(set) var work: LiveWork?
    @ObservationIgnored private var cacheSave: Task<Void, Never>?
    @ObservationIgnored private var prefetching: Set<String> = []

    @ObservationIgnored private(set) var jobs: [String: Job] = [:]
    private var pending: [String: RemoteCommand] = [:]    // by requestId; commands without a drawn effect

    /// The phone's own actions on their way (design doc section 5), drawn over the Macs' state: collapsed prompt cards,
    /// reply bubbles, "stopping…". Effects carry ids as their Mac knows them; `mac` is the pairing key.
    private(set) var outbox = Outbox()
    /// Answered prompts kept hidden a while after their outbox entry is done, per pairing key.
    private(set) var tombstones: [String: [PromptTombstone]] = [:]
    /// Prompts the phone learned from a push before its Mac's state had them (tapping the notification opens the chat
    /// already showing it), with the Mac's `seq` that will carry them.
    private var pushed: [PushedPrompt] = []
    @ObservationIgnored private var answered: [String: PendingPrompt] = [:]   // cid → the prompt, as tapped
    @ObservationIgnored private var waiters: [String: [CheckedContinuation<Job?, Never>]] = [:]
    @ObservationIgnored private var inFlight: Set<String> = []
    @ObservationIgnored private var toasted: Set<String> = []
    @ObservationIgnored private var lastReread: [String: Date] = [:]
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var outboxSave: Task<Void, Never>?
    @ObservationIgnored private var grace: Task<Void, Never>?
    @ObservationIgnored private var graceTask = UIBackgroundTaskIdentifier.invalid

    struct PushedPrompt: Equatable {
        var prompt: PendingPrompt   // ids as the lists know them
        var mac: String
        var epoch: String?
        var seq: UInt64?
        var at: Date
    }
    var toast: Toast?
    var deepLink: DeepLink? {
        didSet {
            // Opening something on a Mac the lists don't show right now shows every Mac.
            guard let f = macFilter, let link = deepLink else { return }
            let id: String = switch link { case .chat(let i), .account(let i): i }
            if mac(for: id)?.key != f { macFilter = nil }
        }
    }

    /// The Lock Screen Live Activity and the widgets (the first Mac's).
    let live = LiveActivities()

    @ObservationIgnored private var messageIndex: [String: Int] = [:]
    @ObservationIgnored var isPreview = false
    @ObservationIgnored private var running = false

    private static let macFilterKey = "macFilter"

    init() {
        Keychain.migrate()
        let list = Keychain.loadAll()
        macFilter = UserDefaults.standard.string(forKey: Self.macFilterKey)
        for (i, c) in list.enumerated() { attach(MacLink(credentials: c, cachedFirst: i == 0)) }
        if let f = macFilter, !macs.contains(where: { $0.key == f }) { macFilter = nil }
        if let saved = OutboxStore.load() {
            outbox = saved.outbox
            tombstones = saved.tombstones
            for e in outbox.entries where !macs.contains(where: { $0.key == e.mac }) { outbox.dismiss(e.cid) }
            // Written by the last run but never acked: resent at the next connect (same cid), replies wait offline.
            for m in macs { outbox.disconnected(mac: m.key) }
        }
        NetworkWatch.shared.start()
        rebuild()
        // "try demo" was chosen last time and nothing has been paired since.
        if list.isEmpty, UserDefaults.standard.bool(forKey: Self.demoModeKey) { enterDemo() }
        live.register = { [weak self] r in await self?.registerFirst(r) ?? false }
        if let first = macs.first { live.paired(first.credentials) }
        live.start()
    }

    /// For previews: a store that never touches the network, Keychain or disk.
    init(preview snapshot: Snapshot?, connection: Connection = .connected, messages: [ChatMessage] = [],
         paired: Bool = false, work: LiveWork? = nil) {
        self.work = work
        self.messages = messages
        self.messagesLoaded = true
        self.isPreview = true
        if snapshot != nil || paired {
            let c = Credentials(baseURLs: [URL(string: "http://127.0.0.1:7433")!], token: "preview",
                                deviceId: "dev-preview", macName: "Rashid's MacBook Pro")
            let status = BridgeStatus(macName: "Rashid's MacBook Pro", version: "1.4.0",
                                      warnings: ["Accessibility permission missing — prompts can't be answered"],
                                      pushConfigured: true, deviceId: "dev-preview",
                                      notify: ["prompt": true, "finished": true, "failed": true, "account": false,
                                               "mineOnly": false, "awayOnly": true, "sound": true])
            attach(MacLink(preview: c, snapshot: snapshot, connection: connection, status: status))
        }
        rebuild()
    }

    /// Previews and the demo: another Mac with this sample data (`-demoMacs 2`), to see the multi-Mac screens.
    func addPreviewMac(name: String, snapshot: Snapshot?, connection: Connection = .connected) {
        guard isPreview else { return }
        let c = Credentials(baseURLs: [URL(string: "http://127.0.0.1:7433")!], token: "preview",
                            deviceId: "dev-preview-\(macs.count + 1)", macName: name)
        let status = BridgeStatus(macName: name, version: "1.4.0", warnings: [], pushConfigured: true,
                                  deviceId: c.deviceId, notify: [:])
        attach(MacLink(preview: c, snapshot: snapshot, connection: connection, status: status))
        rebuild()
    }

    // MARK: Macs

    private var keys: [String] { macs.map(\.key) }

    /// The Macs the lists show: the picked one, or all.
    private var shown: [MacLink] {
        guard let f = macFilter, let m = macs.first(where: { $0.key == f }) else { return macs }
        return [m]
    }

    /// Several Macs are paired: lists show which Mac things are on, and offer the Mac picker.
    var hasSeveralMacs: Bool { macs.count > 1 }

    /// The Mac that owns a chat, prompt, account or other id from the lists.
    func mac(for id: String) -> MacLink? {
        guard let k = MacRoute.key(for: id, keys: keys) else { return nil }
        return macs.first { $0.key == k }
    }

    /// The Mac with this pairing key; nil = the first Mac.
    func mac(key: String?) -> MacLink? {
        guard let key else { return macs.first }
        return macs.first { $0.key == key }
    }

    /// The tag ids from this Mac carry in the lists (nil for the first Mac).
    func tag(_ m: MacLink) -> String? { MacRoute.tag(for: m.key, keys: keys) }

    /// The Mac's name next to an item, when several Macs show at once; nil otherwise.
    func macLabel(for id: String) -> String? {
        guard hasSeveralMacs, macFilter == nil else { return nil }
        return mac(for: id)?.name
    }

    /// A raw id from a push (with the device id that Mac gave this phone), as the lists know it.
    func scoped(_ raw: String, device: String?) -> String { MacRoute.scope(raw, device: device, keys: keys) }

    func connection(for id: String) -> Connection { mac(for: id)?.connection ?? .offline }
    func canSend(_ id: String) -> Bool { mac(for: id)?.canSend ?? false }
    func bridgeStatus(for id: String) -> BridgeStatus? { mac(for: id)?.bridgeStatus }

    private func attach(_ m: MacLink) {
        m.onSnapshot = { [weak self] m in self?.didUpdate(m) }
        m.onEvent = { [weak self] m, e in self?.handle(e, from: m) }
        m.onConnect = { [weak self] m in self?.didConnect(m) }
        m.onDisconnect = { [weak self] m in self?.didDisconnect(m) }
        m.onLiveChange = { [weak self] m, r in self?.didChange(m, r) }
        m.onAck = { [weak self] m, a in self?.didAck(m, a) }
        m.onConnection = { [weak self] m in
            guard let self, m === macs.first else { return }
            live.reachable(m.connection == .connected)   // the Live Activity shows when the Mac is lost
        }
        m.onUnauthorized = { [weak self] m in self?.lostPairing(m) }
        m.onCredentials = { [weak self] _ in self?.saveList() }
        macs.append(m)
    }

    private func didUpdate(_ m: MacLink) {
        rebuild()
        settle(m)
        if m === macs.first, let s = m.snapshot, !isPreview {
            live.update(s, macName: m.name)
        }
    }

    /// Re-merges the snapshots on screen.
    private func rebuild() {
        let ks = keys
        let parts = shown.compactMap { m in m.snapshot?.scoped(MacRoute.tag(for: m.key, keys: ks)) }
        setSnapshot(Snapshot.merged(parts))
    }

    private func setSnapshot(_ new: Snapshot?) {
        let shape = new.map(Shape.init)
        let quiet = shape == _shape && (new == nil) == (_snapshot == nil)
        _shape = shape
        _snapshot = new
        updateChatModels()
        if !quiet { snapshotVersion &+= 1 }
    }

    /// The chat with this id (as the lists know it), observed on its own.
    func chat(_ id: String) -> ChatModel {
        if let m = chatModels[id] { return m }
        let m = ChatModel(id: id, status: _snapshot?.session(id))
        chatModels[id] = m
        return m
    }

    /// The chat's latest state; reading it observes only this chat.
    func session(_ id: String) -> SessionStatus? { chat(id).status }

    private func updateChatModels() {
        guard !chatModels.isEmpty else { return }
        var byId: [String: SessionStatus] = [:]
        for a in _snapshot?.accounts ?? [] { for s in a.sessions where byId[s.id] == nil { byId[s.id] = s } }
        for (id, m) in chatModels where m.status != byId[id] { m.status = byId[id] }
    }

    /// The snapshot as the lists see it: equal but for chats' fast fields (tail beyond "hit a limit", work, tasks,
    /// tokens, last activity) and `at`. A new snapshot with the same shape doesn't redraw `snapshot`'s readers.
    private struct Shape: Equatable {
        var accounts: [AccountStatus]
        var meta: LiveMeta
        var prompts: [PendingPrompt]
        var replies: [QueuedReply]
        var drafts: [String: ChatDraft]

        init(_ s: Snapshot) {
            accounts = s.accounts.map { a in
                var a = a
                a.sessions = a.sessions.map { c in
                    var q = c
                    q.tasks = []; q.tokens5h = 0; q.tokens7d = 0; q.work = nil
                    q.info.lastActivityAt = .distantPast
                    q.tail = TranscriptTail(last: c.tail.last == .rateLimited ? .rateLimited : .none,
                                            lastRateLimit: c.tail.lastRateLimit)
                    return q
                }
                return a
            }
            meta = LiveMeta(queue: s.queue, engineOwner: s.engineOwner, scanning: s.scanning, moves: s.moves,
                            locations: s.locations, profiles: s.profiles, systemLevel: s.systemLevel,
                            hiddenAccounts: s.hiddenAccounts, scheduled: s.scheduled, newChat: s.newChat, buddy: s.buddy)
            prompts = s.prompts; replies = s.replies; drafts = s.drafts
        }
    }

    private func saveList() {
        guard !isPreview else { return }
        Keychain.saveAll(macs.map(\.credentials))
    }

    static func best(_ all: [Connection]) -> Connection {
        for c in [Connection.connected, .connecting, .reconnecting] where all.contains(c) { return c }
        return .offline
    }

    // MARK: Demo

    static let demoModeKey = "demoMode"

    /// The in-app demo ("try demo" on the pairing screen, for App Review and the curious): the sample data
    /// from `-demo`, commands simulated, nothing sent anywhere. Kept across launches until a real pairing.
    private(set) var isDemo = false

    func enterDemo() {
        stop()
        for m in macs { m.shutdown() }
        macs = []
        isPreview = true
        isDemo = true
        messages = Fixtures.messages
        messagesLoaded = true
        work = Fixtures.work
        olderCursor = nil
        pending = [:]
        jobs = [:]
        outbox = Outbox()
        tombstones = [:]
        var snap = Fixtures.snapshot
        snap.systemLevel = Fixtures.system.level
        let c = Credentials(baseURLs: [URL(string: "http://demo-mac.local:7433")!], token: "demo",
                            deviceId: "demo-iphone", macName: "Demo MacBook Pro")
        let status = BridgeStatus(macName: "Demo MacBook Pro", version: "demo", warnings: [],
                                  pushConfigured: true, deviceId: "demo-iphone",
                                  notify: ["prompt": true, "finished": true, "failed": true, "account": false,
                                               "mineOnly": false, "awayOnly": true, "sound": true])
        let m = MacLink(preview: c, snapshot: snap, connection: .connected, status: status)
        m.setPreview(system: Fixtures.system)
        attach(m)
        rebuild()
        UserDefaults.standard.set(true, forKey: Self.demoModeKey)
    }

    /// Back to the pairing screen.
    func exitDemo() {
        UserDefaults.standard.removeObject(forKey: Self.demoModeKey)
        isDemo = false
        isPreview = false
        for m in macs { m.shutdown() }
        macs = []
        setSnapshot(nil)
        messages = []
        openChatId = nil
        pending = [:]
        jobs = [:]
        outbox = Outbox()
        tombstones = [:]
        toast = nil
        macFilter = nil
    }

    var isPaired: Bool { !macs.isEmpty }
    var canSend: Bool { connection == .connected }
    /// Every prompt the lists show: the Macs' minus the ones this phone answered.
    var prompts: [PendingPrompt] {
        let all = snapshot?.prompts ?? []
        guard !outbox.entries.isEmpty || !tombstones.isEmpty else { return all }
        let chats = Set(all.map(\.chatId))
        return all.filter { p in chats.contains(p.chatId) && visiblePrompts(forChat: p.chatId).contains { $0.id == p.id } }
    }

    func isPending(_ key: String) -> Bool { pending.values.contains { $0.key == key } }
    func isPending(prefix: String) -> Bool { pending.values.contains { $0.key.hasPrefix(prefix) } }

    // MARK: Lifecycle

    func start() {
        running = true
        endGrace()
        for m in macs { m.start() }
    }

    func stop() {
        running = false
        endGrace()
        if isPreview { return }
        for m in macs { m.stop() }
        RelayProxy.resetAll()
        saveOutbox(now: true)
    }

    /// The app went to the background: keep the sockets for `graceSeconds` (a quick app switch then resumes nothing at
    /// all), inside a background task, then stop them.
    static let graceSeconds: TimeInterval = 25

    func enterBackground() {
        guard running, !isPreview else { return stop() }
        saveOutbox(now: true)
        endGrace()
        graceTask = UIApplication.shared.beginBackgroundTask(withName: "Keep the Mac connection") { [weak self] in
            MainActor.assumeIsolated { self?.stop() }
        }
        grace = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.graceSeconds))
            guard !Task.isCancelled, let self else { return }
            ConnectionLog.shared.add("still in the background after \(Int(Self.graceSeconds)) s, streams closed")
            stop()
        }
    }

    /// Back in front: within the grace the sockets are still up; check each answers within 2 s.
    func enterForeground() {
        let kept = grace != nil
        endGrace()
        running = true
        for m in macs {
            if kept { m.checkAlive() } else { m.start() }
        }
    }

    private func endGrace() {
        grace?.cancel()
        grace = nil
        if graceTask != .invalid {
            UIApplication.shared.endBackgroundTask(graceTask)
            graceTask = .invalid
        }
    }

    /// Retry now instead of waiting out the backoff (pull to refresh, the retry buttons). An attempt
    /// already under way is left to finish, so pulling or scrolling repeatedly doesn't restart it.
    func reconnect() {
        for m in shown { m.checkAlive() }   // connected: a 2 s liveness check; otherwise retry now
    }

    /// Which way the first Mac's stream reaches it right now.
    var activePath: RemoteClient.Path? { macs.first?.activePath }

    /// Switches between auto / direct / relay for one Mac and reconnects that way.
    func setConnectVia(_ via: ConnectVia, on m: MacLink) async {
        await m.setConnectVia(via)
    }

    func rename(_ m: MacLink, to name: String) {
        m.rename(name)
        rebuild()
    }

    /// A new pairing. The same Mac paired again replaces its old pairing (same place in the list); another Mac is added
    /// at the end.
    func didPair(_ c: Credentials) {
        // A real pairing ends any demo for good.
        if isDemo || isPreview {
            UserDefaults.standard.removeObject(forKey: Self.demoModeKey)
            for m in macs { m.shutdown() }
            macs = []
            isDemo = false
            isPreview = false
            messages = []
            openChatId = nil
            pending = [:]
            jobs = [:]
            outbox = Outbox()
            tombstones = [:]
        }
        let oldFirst = macs.first?.key
        if let i = MacRoute.replaced(by: c.identity, in: macs.map(\.credentials.identity)) {
            var c2 = c
            c2.nickname = c2.nickname ?? macs[i].credentials.nickname
            c2.via = c2.via ?? macs[i].credentials.via
            let old = macs[i]
            old.shutdown()
            SnapshotCache.clear(key: old.key)
            macs.remove(at: i)
            let fresh = MacLink(credentials: c2)
            attach(fresh)
            macs.insert(macs.removeLast(), at: i)
            if openChatId.map({ mac(for: $0) == nil }) ?? false { openChatId = nil }
        } else {
            attach(MacLink(credentials: c))
        }
        saveList()
        macFilter = nil
        rebuild()
        if running || macs.count == 1 { start() }
        if oldFirst != macs.first?.key { firstMacChanged() }
        Task { await registerPushIfNeeded() }
    }

    /// Unpairs one Mac on the Mac, then forgets it here. With `force`, forgets even if the Mac can't be reached.
    func unpair(_ m: MacLink, force: Bool = false) async -> Bool {
        if let client = m.client {
            do { try await client.unpair() } catch RemoteError.unauthorized {
                // Already gone on the Mac.
            } catch {
                if !force { toast = Toast(message: error.localizedDescription, isError: true); return false }
            }
        }
        remove(m)
        return true
    }

    /// The first (or only) Mac: what the single-Mac screens used.
    func unpair(force: Bool = false) async -> Bool {
        guard let m = macs.first else { return true }
        return await unpair(m, force: force)
    }

    private func remove(_ m: MacLink) {
        guard let i = macs.firstIndex(where: { $0 === m }) else { return }
        let wasFirst = i == 0
        if let id = openChatId, mac(for: id) === m || wasFirst { closeOpenChat() }
        m.shutdown()
        macs.remove(at: i)
        SnapshotCache.clear(key: m.key)
        UserDefaults.standard.removeObject(forKey: Self.registeredTokenKey + "." + m.key)
        mutateOutbox { box in for e in box.entries where e.mac == m.key { box.dismiss(e.cid) } }
        tombstones[m.key] = nil
        if macFilter == m.key || macs.count < 2 { macFilter = nil }
        jobs = [:]
        if macs.isEmpty {
            Keychain.delete()
            SnapshotCache.clearAll()
            MessageCache.clear()
            LocalDrafts.clear()
            UserDefaults.standard.removeObject(forKey: Self.registeredTokenKey)
            live.paired(nil)
            pending = [:]
            setSnapshot(nil)
            OutboxStore.clear()
            return
        }
        saveList()
        rebuild()
        if wasFirst { firstMacChanged() }
    }

    /// Another Mac became the first one: its ids lose their tag (so a chat open by tag is closed), and the Live Activity
    /// and widgets follow it.
    private func firstMacChanged() {
        live.paired(nil)
        if let first = macs.first {
            live.paired(first.credentials)
            if let s = first.snapshot { live.update(s, macName: first.name) }
        }
    }

    private func closeOpenChat() {
        openChatId = nil
        messages = []
        olderCursor = nil
        work = nil
    }

    private func lostPairing(_ m: MacLink) {
        let name = m.name
        remove(m)
        toast = Toast(message: hasSeveralMacs || !macs.isEmpty
                      ? "\(name) no longer recognises this iPhone. Pair it again."
                      : "Your Mac no longer recognises this iPhone. Pair again.", isError: true)
    }

    // MARK: Stream events

    private func didConnect(_ m: MacLink) {
        lastError = nil
        flush(m)
        Task {
            await m.refreshStatus(ifOlderThan: 300)
            await registerPush(m)
            await prefetchRecent(m)
        }
    }

    /// The socket went down: commands written without an ack go back to be resent (same cid), replies wait offline.
    private func didDisconnect(_ m: MacLink) {
        mutateOutbox { $0.disconnected(mac: m.key) }
    }

    /// A live frame changed a Mac's state (its snapshot is already rebuilt): the outbox follows in the same turn, so an
    /// overlay goes in the very frame that brings the real state.
    private func didChange(_ m: MacLink, _ r: LiveApplyResult) {
        let tag = self.tag(m)
        if case .applied(let c) = r { for j in c.jobs { record(j.scoped(tag)) } }
        if case .reset(let c) = r { for j in c.jobs { record(j.scoped(tag)) } }
        mutateOutbox { $0.apply(r) }
        if case .reset = r { flush(m) }
    }

    private func didAck(_ m: MacLink, _ a: LiveAck) {
        mutateOutbox { $0.apply(ack: a) }
    }

    private func handle(_ e: WSServerMessage, from m: MacLink) {
        let tag = self.tag(m)
        switch e {
        case .messages(let raw, let msgs, let reset, let before, let cursor):
            guard MacScope.scope(raw, tag) == openChatId else { return }
            if reset {
                messages = msgs
                olderCursor = OlderCursor(cursor: cursor, before: before)   // older Macs send only `before`
                rebuildIndex()
                messagesStale = false
            } else {
                upsert(msgs)
            }
            messagesLoaded = true
            saveOpenChat(after: reset ? 0 : 2)
            settle(m)
            outboxChanged()   // a reply's transcript line replaces its bubble
        case .work(let raw, let w):
            guard MacScope.scope(raw, tag) == openChatId else { return }
            work = w
        case .job(let j):
            record(j.scoped(tag))
            mutateOutbox { $0.apply(job: j) }
        case .snapshot, .system, .pong:
            break
        }
    }

    // MARK: System health

    /// The Mac's resources on its screen (the first Mac when none is named).
    var system: SystemHealth? { macs.first?.system }

    func watchSystem(_ m: MacLink? = nil) {
        if isPreview { return }
        (m ?? macs.first)?.watchSystem()
    }

    func unwatchSystem(_ m: MacLink? = nil) {
        if isPreview { return }
        (m ?? macs.first)?.unwatchSystem()
    }

    // MARK: Open chat

    func open(chat id: String) {
        if !isPreview { Notifications.clear(chat: id) }
        guard openChatId != id else { return }
        openChatId = id
        if isPreview { return }
        work = nil
        cacheSave?.cancel()
        if let cached = MessageCache.load(id) {
            messages = cached.messages
            olderCursor = cached.older
            messagesLoaded = true
            messagesStale = true
        } else {
            messages = []
            olderCursor = nil
            messagesLoaded = false
            messagesStale = false
        }
        rebuildIndex()
        for m in macs where m !== mac(for: id) { m.subscribe(chat: nil) }
        mac(for: id)?.subscribe(chat: MacScope.raw(id))
    }

    /// The app is open and past its lock: clears what the user can now see for themselves.
    @ObservationIgnored var isVisible = false {
        didSet {
            guard isVisible, !oldValue, !isPreview else { return }
            Notifications.clearPlain()
            if let openChatId { Notifications.clear(chat: openChatId) }
        }
    }

    /// Whether a notification is about the chat on screen.
    func isShowing(_ info: [AnyHashable: Any]) -> Bool {
        guard isVisible, let openChatId else { return false }
        return MacRoute.notification(info, isAbout: openChatId, keys: macs.map(\.key))
    }

    func close(chat id: String) {
        guard openChatId == id else { return }
        if !isPreview, !isDemo, !messagesStale { saveOpenChat(after: 0) }
        openChatId = nil
        mac(for: id)?.subscribe(chat: nil)
    }

    /// Pages "load earlier" put in front of the transcript, newest first-loaded last: each with the cursor that fetched
    /// it, so the oldest can be let go again (`trimLoadedPages`) and fetched once more if scrolled back to.
    @ObservationIgnored private var olderPages: [(firstId: String, count: Int, cursor: OlderCursor)] = []

    /// Loads the page before the first message; returns how many messages it added in front.
    @discardableResult
    func loadOlder() async -> Int {
        if isPreview { return await loadOlderPreview() }
        guard let id = openChatId, let cursor = olderCursor, !loadingOlder, let client = mac(for: id)?.client else { return 0 }
        loadingOlder = true
        defer { loadingOlder = false }
        do {
            let page = try await client.messages(chatId: MacScope.raw(id), older: cursor, limit: 50)
            guard id == openChatId else { return 0 }
            let fresh = page.messages.filter { messageIndex[$0.id] == nil }
            if let first = fresh.first { olderPages.append((first.id, fresh.count, cursor)) }
            messages.insert(contentsOf: fresh, at: 0)
            olderCursor = page.older
            rebuildIndex()
            return fresh.count
        } catch {
            show(error)
            return 0
        }
    }

    /// Lets go of pages loaded by "load earlier" while more than `count` messages would stay (back at the end of a long
    /// chat): the transcript in memory, on disk and on screen stays about one page long. They load again on scroll up.
    func trimLoadedPages(keeping count: Int) {
        var drop = 0
        var cursor: OlderCursor?
        while let p = olderPages.last, messages.count - drop - p.count >= count {
            guard drop < messages.count, messages[drop].id == p.firstId else { olderPages = []; break }   // replaced since
            drop += p.count
            cursor = p.cursor
            olderPages.removeLast()
        }
        guard drop > 0, let cursor else { return }
        if isPreview { previewOlder += messages.prefix(drop) }
        messages.removeFirst(drop)
        olderCursor = cursor
        rebuildIndex()
        saveOpenChat(after: 2)
    }

    /// Writes the open chat's transcript to the disk cache, `after` seconds from now (coalesced).
    private func saveOpenChat(after seconds: Double) {
        guard let id = openChatId, !isPreview, !isDemo else { return }
        let msgs = messages, cursor = olderCursor
        cacheSave?.cancel()
        cacheSave = Task.detached(priority: .utility) {
            if seconds > 0 { try? await Task.sleep(for: .seconds(seconds)) }
            guard !Task.isCancelled else { return }
            MessageCache.save(id, messages: msgs, older: cursor)
        }
    }

    /// Fetches the latest messages of one Mac's chats most likely to be opened next, so they open from cache.
    private func prefetchRecent(_ m: MacLink) async {
        guard !prefetching.contains(m.key), !isPreview, !isDemo, let snap = m.snapshot else { return }
        prefetching.insert(m.key)
        defer { prefetching.remove(m.key) }
        let tag = self.tag(m)
        let recent = snap.sessions.sorted { $0.info.lastActivityAt > $1.info.lastActivityAt }.prefix(6)
        for s in recent {
            let id = MacScope.scope(s.id, tag)
            guard id != openChatId else { continue }
            guard let client = m.client, m.canSend else { return }
            let cachedAt = await Task.detached(priority: .utility) { MessageCache.load(id)?.savedAt }.value
            if let cachedAt, cachedAt >= s.info.lastActivityAt { continue }
            guard let page = try? await client.messages(chatId: s.id, older: nil, limit: 200) else { continue }
            await Task.detached(priority: .utility) { MessageCache.save(id, messages: page.messages, older: page.older) }.value
        }
    }

    private func upsert(_ msgs: [ChatMessage]) {
        for m in msgs {
            if let i = messageIndex[m.id], i < messages.count, messages[i].id == m.id {
                messages[i] = m
            } else {
                messageIndex[m.id] = messages.count
                messages.append(m)
            }
        }
    }

    /// Demo only (`-demoReply <seconds>`, `-demoStream`): a reply arriving, or growing, while the chat is open.
    func demoAppend(_ m: ChatMessage) {
        guard isPreview else { return }
        upsert([m])
    }

    /// Demo only (`-demoLong <n>`): a long transcript, its latest page shown and the rest loaded by "load earlier".
    @ObservationIgnored private var previewOlder: [ChatMessage] = []

    func demoLoad(_ all: [ChatMessage], page: Int = 200) {
        guard isPreview else { return }
        messages = Array(all.suffix(page))
        previewOlder = Array(all.dropLast(page))
        olderCursor = previewOlder.isEmpty ? nil : .index(previewOlder.count)
        rebuildIndex()
    }

    private func loadOlderPreview() async -> Int {
        guard !previewOlder.isEmpty, !loadingOlder, let cursor = olderCursor else { return 0 }
        loadingOlder = true
        defer { loadingOlder = false }
        try? await Task.sleep(for: .milliseconds(400))
        let page = previewOlder.suffix(50)
        previewOlder.removeLast(page.count)
        if let first = page.first { olderPages.append((first.id, page.count, cursor)) }
        messages.insert(contentsOf: page, at: 0)
        olderCursor = previewOlder.isEmpty ? nil : .index(previewOlder.count)
        rebuildIndex()
        return page.count
    }

    private func rebuildIndex() {
        messageIndex = Dictionary(messages.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { _, b in b })
    }

    // MARK: Drafts

    /// Tells the Mac what's in a chat's composer, so it shows there. Best effort: false when it didn't arrive.
    func postDraft(chatId: String, text: String) async -> Bool {
        guard !isPreview, !isDemo, let m = mac(for: chatId), let client = m.client, m.canSend else { return false }
        return (try? await client.setDraft(chatId: MacScope.raw(chatId), text: text)) != nil
    }

    // MARK: Commands

    /// Sends a command to its Mac (`RemoteCommand.mac`) and returns its final job. It shows at once: an answered prompt
    /// collapses, a reply appears as a bubble, a stop shows "stopping…" (`Overlay`), drawn over the Mac's state until
    /// the Mac's own state shows the same. Over the live socket on a protocol-5 Mac, else REST. Offline, replies wait
    /// and go when the Mac is back; other commands are refused as before. `prompt`: the prompt an answer is for.
    @discardableResult
    func perform(_ c: RemoteCommand, prompt: PendingPrompt? = nil) async -> Job? {
        if c.effect == .other { pending[c.requestId] = c }
        defer { pending[c.requestId] = nil }
        guard let cid = submit(c, prompt: prompt) else { return nil }
        if isPreview { return await simulate(c, prompt: prompt) }
        return await finalJob(cid)
    }

    /// Records a command and starts sending it, synchronously, so what it does is drawn in this very frame (call it
    /// straight from the button's action). Returns its cid, or nil when it was refused (offline, unpaired: a toast
    /// says so). `perform` is the same plus waiting for the result.
    @discardableResult
    func submit(_ c: RemoteCommand, prompt: PendingPrompt? = nil) -> String? {
        if isPreview {
            simulateStart(c, prompt: prompt)
            return c.requestId
        }
        guard let m = mac(key: c.mac) else {
            toast = Toast(message: "That Mac isn't paired with this iPhone any more.", isError: true)
            return nil
        }
        guard m.client != nil, m.canSend || c.effect.waitsOffline else {
            toast = Toast(message: (hasSeveralMacs ? m.name : "Your Mac") + " is offline — nothing was sent.", isError: true)
            return nil
        }
        let cmd = c.liveCommand
        if let prompt { answered[cmd.cid] = prompt }
        if case .answer(_, let pid, _) = c.effect { Task { await Notifications.clear(promptIds: [pid]) } }
        mutateOutbox { $0.add(cmd, effect: c.effect, mac: m.key, online: m.canSend) }
        flush(m)
        return cmd.cid
    }

    /// Answers a prompt: the card collapses in the same frame.
    func answer(_ p: PendingPrompt, decision: PromptDecision, answers: [String: String]? = nil) {
        // A failed earlier answer to it is replaced by this one.
        if case .failed(_, let old) = card(for: p) { dismiss(old) }
        let c = RemoteCommand.answer(chatId: p.chatId, promptId: p.id, decision: decision, answers: answers)
        guard submit(c, prompt: p) != nil else { return }
        guard isPreview else {
            let id = MacScope.raw(p.id)   // the Mac also says so with a silent push, which iOS may hold back
            Task { await Notifications.clear(promptIds: [id]) }
            return
        }
        Task { await simulate(c, prompt: p) }
    }

    /// Sends a reply: its bubble shows in the same frame. Offline it waits and goes when the Mac is back.
    func reply(chatId: String, text: String) {
        let c = RemoteCommand.reply(chatId: chatId, text: text)
        guard submit(c) != nil, isPreview else { return }
        Task { await simulate(c) }
    }

    /// A reply with photos or files: they upload to the chat's Mac first (it must be online), then the message goes
    /// like any reply. False when an upload failed (a toast says why): nothing was sent, keep the composer as is.
    func reply(chatId: String, text: String, attachments: [PickedAttachment]) async -> Bool {
        guard !attachments.isEmpty else { reply(chatId: chatId, text: text); return true }
        guard let ids = await upload(attachments, profileId: chatId) else { return false }
        let names = "📎 " + attachments.map(\.name).joined(separator: ", ")
        let c = RemoteCommand.reply(chatId: chatId, text: text, attachments: ids, shown: text.isEmpty ? names : text + "\n" + names)
        guard submit(c) != nil else { return false }
        if isPreview { Task { await simulate(c) } }
        return true
    }

    /// Stops a chat: "stopping…" shows in the same frame.
    func stop(chatId: String) {
        let c = RemoteCommand.stop(chatId: chatId)
        guard submit(c) != nil, isPreview else { return }
        Task { await simulate(c) }
    }

    /// Renames / archives / deletes / ends a chat (`ChatAction`), or restarts / cancels its waiting change, and says
    /// what the Mac did: done, or queued until its window closes (and why). Failures toast on their own.
    func manage(_ c: RemoteCommand) async {
        guard let j = await perform(c), j.status == .done else { return }
        toast = Toast(message: j.reason ?? c.label, isError: false)
    }

    /// Writes what waits in the outbox for this Mac: over the socket (live), or as REST posts (older Macs).
    private func flush(_ m: MacLink) {
        guard m.canSend, let client = m.client else { return }
        for e in outbox.toSend(mac: m.key) where !inFlight.contains(e.cid) {
            inFlight.insert(e.cid)
            if m.speaksLive {
                Task {
                    let ok = await m.send(command: e.command)
                    inFlight.remove(e.cid)
                    if ok { mutateOutbox { $0.markSent(e.cid) } }
                }
            } else {
                mutateOutbox { $0.markSent(e.cid) }
                Task {
                    defer { inFlight.remove(e.cid) }
                    await post(e, client: client, on: m)
                }
            }
        }
    }

    /// One outbox entry over REST (a Mac without `/v1/live`): 202 → accepted; the job event or a re-read finishes it.
    private func post(_ e: OutboxEntry, client: RemoteClient, on m: MacLink) async {
        do {
            let job = try await client.perform(path: e.command.path, body: e.command.bodyData())
            record(job.scoped(tag(m)))
            mutateOutbox { $0.apply(job: job) }
        } catch RemoteError.unauthorized {
            lostPairing(m)
        } catch RemoteError.server(_, let message) {
            mutateOutbox { $0.apply(ack: LiveAck(cid: e.cid, st: .failed, reason: message)) }
        } catch {
            // Transport: it stays sent; a dropped stream puts it back, or it times out as unconfirmed.
        }
    }

    /// Waits for the command's entry to finish (done or failed); nil when it was dismissed first.
    private func finalJob(_ cid: String) async -> Job? {
        if let j = finished(cid) { return j }
        guard outbox[cid] != nil else { return nil }
        return await withCheckedContinuation { c in waiters[cid, default: []].append(c) }
    }

    private func finished(_ cid: String) -> Job? {
        guard let e = outbox[cid], e.state == .done || e.state == .failed else { return nil }
        if let id = e.job, let j = jobs.values.first(where: { $0.requestId == cid }) ?? jobs[id] { return j }
        return Job(id: e.job ?? cid, requestId: cid, command: e.command.path, target: nil,
                   status: e.state == .done ? .done : .failed, reason: e.reason, at: e.stateAt)
    }

    /// Changes the outbox, and only then (an unchanged outbox doesn't redraw anything) follows up.
    private func mutateOutbox(_ f: (inout Outbox) -> Void) {
        var box = outbox
        f(&box)
        guard box != outbox else { return }
        outbox = box
        outboxChanged()
    }

    /// After any change: wake waiters, toast failed plain commands, clear finished overlays, save, keep ticking.
    private func outboxChanged(now: Date = Date()) {
        for (cid, list) in waiters {
            if let j = finished(cid) {
                waiters[cid] = nil
                list.forEach { $0.resume(returning: j) }
            } else if outbox[cid] == nil {
                waiters[cid] = nil
                list.forEach { $0.resume(returning: nil) }
            }
        }
        var box = outbox
        for e in box.entries where e.state == .failed && Self.toastsFailure(e.effect) {
            if toasted.insert(e.cid).inserted { toast = failureToast(e) }
            box.dismiss(e.cid)
        }
        // A reply a terminal couldn't take keeps its red bubble; the toast offers to send it another way.
        for e in box.entries where e.state == .failed {
            guard case .reply(let chat, let text) = e.effect, let m = mac(key: e.mac),
                  m.snapshot?.sessions.first(where: { $0.id == chat })?.info.isTerminalChat == true,
                  toasted.insert(e.cid).inserted else { continue }
            toast = Toast(message: (e.reason ?? "That message didn't go through.") + " It can go as a background run instead.",
                          isError: true,
                          offer: FallbackOffer(chatId: MacScope.scope(chat, tag(m)), fallbacks: [.takeOver], text: text, cid: nil))
        }
        var tombs = tombstones
        for m in macs {
            let entries = box.entries.filter { $0.mac == m.key }
            guard entries.contains(where: { $0.state == .done }) else { continue }
            let open = openChatId.flatMap { mac(for: $0) === m ? MacScope.raw($0) : nil }
            let sweep = Overlay.sweep(entries, openChat: open, messages: messages, queued: m.snapshot?.replies ?? [],
                                      prompt: { [answered] cid in answered[cid].map(Self.raw) }, now: now)
            for cid in sweep.dismiss { box.dismiss(cid); answered[cid] = nil; lastReread[cid] = nil }
            if !sweep.tombstones.isEmpty { tombs[m.key, default: []].append(contentsOf: sweep.tombstones) }
        }
        if tombs != tombstones { tombstones = tombs }
        if box != outbox { outbox = box }
        saveOutbox(now: false)
        ensureTicker()
    }

    /// A failed command's toast: the Mac's explained issue (what, why, what now) with its fallbacks, or its text.
    private func failureToast(_ e: OutboxEntry) -> Toast {
        let why = e.reason ?? "That didn't go through."
        guard let issue = DeliveryIssue(reason: why) else { return Toast(message: why, isError: true) }
        var chat: String?
        if case .stop(let c) = e.effect { chat = c }
        let m = mac(key: e.mac)
        let terminal = chat.flatMap { c in m?.snapshot?.sessions.first { $0.id == c }?.info.isTerminalChat } ?? false
        let offer = chat.map { FallbackOffer(chatId: MacScope.scope($0, m.flatMap(tag)), fallbacks: issue.fallbacks(terminal: terminal).filter { $0 != .retry },
                                             text: nil, cid: nil) }
        return Toast(message: issue.fullText, isError: true, offer: offer?.fallbacks.isEmpty == false ? offer : nil)
    }

    // MARK: Fallbacks

    /// Does one of a failure's other ways (`DeliveryFallback`). `prompt`: the prompt a take-over answers.
    func runFallback(_ f: DeliveryFallback, chatId: String, text: String? = nil, cid: String? = nil, offer: FallbackOffer? = nil) {
        switch f {
        case .retry:
            if let cid { retry(cid) }
        case .takeOver:
            Task { await report(RemoteCommand.takeOver(chatId: chatId, text: text ?? "continue")) }
        case .endInTerminal:
            Task { await report(RemoteCommand.takeOver(chatId: chatId, text: nil)) }
        case .openOnMac:
            Task { await report(RemoteCommand.openOnMac(chatId: chatId)) }
        case .startInBackground:
            guard let n = offer?.newChat else { return }
            Task { await report(RemoteCommand.newChat(profileId: n.profileId, cwd: n.cwd, prompt: n.prompt, trust: false,
                                                      target: .terminal, attachments: n.attachments)) }
        }
    }

    /// Answers a prompt another way: ends the terminal's claude and continues in the background with the answer
    /// in words. Dismisses a failed key answer to it.
    func takeOver(_ p: PendingPrompt, decision: PromptDecision, answers: [String: String]? = nil) {
        if case .failed(_, let old) = card(for: p) { dismiss(old) }
        let text = TakeOverMessage.text(for: Self.raw(p), decision: decision, answers: answers)
        Task { await report(RemoteCommand.takeOver(chatId: p.chatId, text: text)) }
    }

    /// The decision and answers of a failed answer command (for a take-over of the same answer).
    func failedAnswer(_ cid: String) -> (decision: PromptDecision, answers: [String: String]?)? {
        guard let e = outbox[cid], let data = try? e.command.bodyData(),
              let b = try? WireCoder.decoder.decode(PromptAnswerBody.self, from: data) else { return nil }
        return (b.decision, b.answers)
    }

    /// Runs a command and toasts how it went (its job's text).
    private func report(_ c: RemoteCommand) async {
        guard let job = await perform(c) else { return }
        toast = job.status == .done ? Toast(message: job.reason ?? "\(c.label): done", isError: false)
                                    : failureToast(job.reason ?? "\(c.label) didn't go through.")
    }

    private func failureToast(_ why: String) -> Toast {
        Toast(message: DeliveryIssue(reason: why)?.fullText ?? why, isError: true)
    }

    /// A failed command with nothing drawn for it (or only "stopping…") says so in a toast and goes.
    private static func toastsFailure(_ e: OutboxEffect) -> Bool {
        switch e {
        case .other, .stop: true
        case .answer, .reply: false
        }
    }

    /// Accepted commands whose effect this Mac's state already shows count as done (`Overlay.settled`).
    private func settle(_ m: MacLink) {
        guard outbox.entries.contains(where: { $0.mac == m.key && $0.state == .accepted }), let snap = m.snapshot else { return }
        let open = openChatId.flatMap { mac(for: $0) === m ? MacScope.raw($0) : nil }
        let done = Overlay.settled(outbox.entries.filter { $0.mac == m.key }, prompts: snap.prompts,
                                   working: Set(snap.sessions.filter(\.isWorking).map(\.id)),
                                   messages: open == nil ? [] : messages, queued: snap.replies)
        guard !done.isEmpty else { return }
        mutateOutbox { box in for cid in done { box.apply(LiveChange(causes: [cid])) } }
    }

    private func ensureTicker() {
        guard ticker == nil, !outbox.entries.isEmpty || !tombstones.isEmpty || !pushed.isEmpty else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, self.tick() else { break }
            }
            self?.ticker = nil
        }
    }

    /// Timeouts (no ack in 30 s, a prompt still open 45 s after its answer was taken), re-reads of older Macs' jobs, and
    /// expiry of tombstones and pushed prompts. False once there is nothing left to watch.
    private func tick(now: Date = Date()) -> Bool {
        var box = outbox
        for m in macs {
            let entries = box.entries.filter { $0.mac == m.key }
            var state: LiveState?
            if entries.contains(where: { e in if e.state == .accepted, case .answer = e.effect { true } else { false } }) {
                state = m.mode == .live ? m.live : m.snapshot.map { LiveState(epoch: "v4", seq: 0, entities: LiveEntities(snapshot: $0)) }
            }
            box.tick(now: now, state: state, mac: m.key)
            if m.mode != .live, m.canSend, let client = m.client {
                for e in entries where e.state == .accepted && now.timeIntervalSince(lastReread[e.cid] ?? e.stateAt) >= 5 {
                    lastReread[e.cid] = now
                    Task { await post(e, client: client, on: m) }   // same requestId: reports the job
                }
            }
        }
        if box != outbox { outbox = box; outboxChanged(now: now) }
        let tombs = tombstones.compactMapValues { list -> [PromptTombstone]? in
            let live = list.filter { now.timeIntervalSince($0.at) < Overlay.tombstoneLifetime }
            return live.isEmpty ? nil : live
        }
        if tombs != tombstones { tombstones = tombs }
        let fresh = pushed.filter { now.timeIntervalSince($0.at) < 60 && !caughtUp($0) }
        if fresh != pushed { pushed = fresh }
        return !outbox.entries.isEmpty || !tombstones.isEmpty || !pushed.isEmpty
    }

    private func saveOutbox(now: Bool) {
        guard !isPreview else { return }
        let saved = OutboxStore.Saved(outbox: outbox, tombstones: tombstones)
        outboxSave?.cancel()
        outboxSave = Task.detached(priority: .utility) {
            if !now { try? await Task.sleep(for: .milliseconds(500)) }
            guard !Task.isCancelled else { return }
            OutboxStore.save(saved)
        }
    }

    private static func raw(_ p: PendingPrompt) -> PendingPrompt {
        var p = p
        p.id = MacScope.raw(p.id)
        p.chatId = MacScope.raw(p.chatId)
        return p
    }

    // MARK: Overlays (what the screens draw)

    /// A chat's prompts as the phone shows them: the Mac's, minus the ones answered from here (an answer on its way
    /// keeps its prompt, drawn collapsed), plus one a push brought before the Mac's state had it.
    func visiblePrompts(forChat id: String) -> [PendingPrompt] {
        let all = snapshot?.prompts(forChat: id) ?? []
        guard let m = mac(for: id) else { return all }
        let entries = outbox.entries.filter { $0.mac == m.key }
        var out = all
        if !entries.isEmpty || !(tombstones[m.key] ?? []).isEmpty {
            let keep = Set(Overlay.visible(all.map(Self.raw), entries: entries, tombstones: tombstones[m.key] ?? [],
                                           prompt: { [answered] cid in answered[cid].map(Self.raw) }, now: Date()).map(\.id))
            out = all.filter { keep.contains(MacScope.raw($0.id)) }
        }
        for p in pushed where p.prompt.chatId == id && !all.contains(where: { $0.id == p.prompt.id }) && !caughtUp(p) {
            let tomb = (tombstones[m.key] ?? []).contains { $0.promptId == MacScope.raw(p.prompt.id) }
            if !tomb, Overlay.answerEntry(for: Self.raw(p.prompt), in: entries)?.state != .done { out.append(p.prompt) }
        }
        return out
    }

    /// How a prompt's card draws: normal, collapsed ("✓ allowed") while the answer travels, or failed.
    func card(for p: PendingPrompt) -> Overlay.Card {
        guard let m = mac(for: p.id) ?? mac(for: p.chatId) else { return .normal }
        return Overlay.card(for: Self.raw(p), in: outbox.entries.filter { $0.mac == m.key })
    }

    /// Reply bubbles to draw after a chat's transcript, oldest first.
    func replyBubbles(chat id: String) -> [OutboxEntry] {
        guard let m = mac(for: id) else { return [] }
        let entries = outbox.entries.filter { $0.mac == m.key }
        guard !entries.isEmpty else { return [] }
        return Overlay.bubbles(chat: MacScope.raw(id), entries: entries, messages: id == openChatId ? messages : [],
                               queued: m.snapshot?.replies ?? [])
    }

    /// The chat's activity with this phone's actions on top ("stopping…", "working" after an answer).
    func shown(chat id: String, working: Bool) -> Overlay.Shown {
        guard !outbox.entries.isEmpty, let m = mac(for: id) else { return .mac }
        return Overlay.shown(chat: MacScope.raw(id), working: working, entries: outbox.entries.filter { $0.mac == m.key })
    }

    func isStopping(_ chatId: String) -> Bool { shown(chat: chatId, working: true) == .stopping }

    /// Retry a failed command with the same cid (the Mac runs it at most once).
    func retry(_ cid: String) {
        guard let e = outbox[cid], let m = mac(key: e.mac) else { return }
        toasted.remove(cid)
        mutateOutbox { $0.retry(cid, online: m.canSend) }
        flush(m)
    }

    /// Forget a failed or waiting command.
    func dismiss(_ cid: String) {
        answered[cid] = nil
        mutateOutbox { $0.dismiss(cid) }
    }

    /// Edit a failed or waiting reply: it is taken back (a new command with a new cid goes when sent again) and its
    /// text returned for the composer.
    func edit(_ cid: String) -> String? {
        guard let e = outbox[cid], case .reply(_, let text) = e.effect else { return nil }
        dismiss(cid)
        return text
    }

    /// A prompt from a push (`livePrompt`), shown before the Mac's state has it. `device`: the push's device id.
    func pushedPrompt(_ p: PendingPrompt, device: String?, epoch: String?, seq: UInt64?) {
        let scoped = PendingPrompt(id: scopedId(p.id, device), chatId: scopedId(p.chatId, device), profileId: scopedId(p.profileId, device),
                                   chatTitle: p.chatTitle, toolName: p.toolName, summary: p.summary, detail: p.detail,
                                   source: p.source, kind: p.kind, at: p.at, canAllowAlways: p.canAllowAlways,
                                   viewOnly: p.viewOnly, questions: p.questions, viewOnlyReason: p.viewOnlyReason)
        guard let m = mac(for: scoped.chatId) else { return }
        let entry = PushedPrompt(prompt: scoped, mac: m.key, epoch: epoch, seq: seq, at: Date())
        guard !caughtUp(entry) else { return }
        pushed.removeAll { $0.prompt.id == scoped.id }
        pushed.append(entry)
        ensureTicker()
    }

    private func scopedId(_ raw: String, _ device: String?) -> String { MacRoute.scope(raw, device: device, keys: keys) }

    /// The Mac's state has caught up with a pushed prompt: it is connected and at (or past) the push's seq.
    private func caughtUp(_ p: PushedPrompt) -> Bool {
        guard let m = mac(key: p.mac), m.canSend else { return false }
        guard m.mode == .live else { return true }   // an older Mac's snapshot is complete
        guard let seq = p.seq, p.epoch == m.live.epoch else { return m.live.isLoaded }
        return m.live.seq >= seq
    }

    /// A Lock Screen answer to a prompt went through: keep it hidden in the app until the Mac's state drops it.
    func answeredElsewhere(promptId: String, chatId: String) {
        guard let m = mac(for: chatId) else { return }
        let p = snapshot?.prompts.first { $0.id == promptId }
        tombstones[m.key, default: []].append(PromptTombstone(
            chatId: MacScope.raw(chatId), promptId: MacScope.raw(promptId), toolUseId: Overlay.toolUseId(promptId: promptId, chatId: chatId),
            question: p?.kind == .question, toolName: p?.toolName ?? "", summary: p?.summary ?? "",
            promptAt: p?.at ?? Date(), at: Date()))
        ensureTicker()
    }

    /// Demo mode: the overlay at once, as the real thing draws it.
    private func simulateStart(_ c: RemoteCommand, prompt: PendingPrompt?) {
        guard c.effect != .other, let m = mac(key: c.mac), outbox[c.requestId] == nil else { return }
        if let prompt { answered[c.requestId] = prompt }
        mutateOutbox { $0.add(c.liveCommand, effect: c.effect, mac: m.key, online: true); $0.markSent(c.requestId) }
    }

    /// Demo mode: pretend the Mac did it after a moment.
    private func simulate(_ c: RemoteCommand, prompt: PendingPrompt? = nil) async -> Job {
        let m = mac(key: c.mac)
        let tag = m.map(self.tag)
        let cmd = c.liveCommand
        if outbox[cmd.cid] != nil {
            try? await Task.sleep(for: .milliseconds(250))
            mutateOutbox { $0.apply(ack: LiveAck(cid: cmd.cid, job: "demo-" + cmd.cid, st: .running)) }
        }
        try? await Task.sleep(for: .seconds(1))
        // An answered prompt goes away, as it would once the Mac passed the answer on.
        if c.key.hasPrefix("prompt:"), let m, var s = m.snapshot {
            let id = MacScope.raw(String(c.key.dropFirst("prompt:".count)))
            s.prompts.removeAll { $0.id == id }
            m.setPreview(snapshot: s)
        }
        // A reply shows up in the open transcript, replacing its bubble.
        if case .reply(let chat, let text) = c.effect, let open = openChatId, MacScope.raw(open) == chat {
            upsert([ChatMessage(id: "demo-" + cmd.cid, kind: .user, at: Date(), text: text)])
        }
        // A hidden account leaves the lists (and comes back), as the Mac would do it.
        if c.key.hasPrefix("account:"), let b = try? WireCoder.decoder.decode(AccountVisibilityBody.self, from: c.body),
           let m, var s = m.snapshot {
            if b.hidden, let a = s.accounts.first(where: { $0.hideKey == b.key }) {
                s.accounts.removeAll { $0.hideKey == b.key }
                s.hiddenAccounts.append(HiddenAccount(id: b.key, name: a.profile.name, lastActiveAt: ProfileOrder.lastActive(a)))
            } else if !b.hidden, let i = s.hiddenAccounts.firstIndex(where: { $0.id == b.key }) {
                s.hiddenAccounts.remove(at: i)
                if let a = Fixtures.snapshot.accounts.first(where: { $0.hideKey == b.key }) { s.accounts.append(a) }
            }
            m.setPreview(snapshot: s.ordered())
        }
        mutateOutbox { $0.apply(LiveChange(causes: [cmd.cid])) }
        if isDemo { toast = Toast(message: "demo · \(c.label.lowercased()) simulated, nothing was sent", isError: false) }
        return Job(id: "demo-" + c.requestId, requestId: c.requestId, command: c.label, target: nil, status: .done, at: Date())
            .scoped(tag ?? nil)
    }

    private func record(_ j: Job) {
        if let old = jobs[j.id], old.status.isFinal, !j.status.isFinal { return }
        jobs[j.id] = j
        if jobs.count > 200 {
            for old in jobs.values.sorted(by: { $0.at < $1.at }).prefix(jobs.count - 150) { jobs[old.id] = nil }
        }
    }

    func show(_ error: Error) {
        toast = Toast(message: error.localizedDescription, isError: true)
    }

    // MARK: Reads

    func folders(profileId: String) async -> [FolderSuggestion] {
        if isPreview { return Fixtures.folders }
        return (try? await mac(for: profileId)?.client?.folders(profileId: MacScope.raw(profileId))) ?? []
    }

    /// Whether a folder on the Mac of `profileId` (the first Mac when nil) can take a new chat. Nil when the Mac can't
    /// say (older Mac, offline).
    func checkFolder(_ path: String, profileId: String? = nil) async -> FolderCheck? {
        if isPreview {
            let known = Fixtures.folders.contains { $0.cwd == path }
            return FolderCheck(path: path, exists: known || path.hasPrefix("/Users/"), trusted: known)
        }
        let m = profileId.flatMap(mac(for:)) ?? macs.first
        return try? await m?.client?.checkFolder(path)
    }

    // MARK: Attachments

    /// The largest file the Mac of `profileId` (the first Mac when nil) takes for a new chat; nil when it takes none
    /// (an older Mac, or no snapshot yet). The attach button shows only with a limit.
    func attachmentLimit(profileId: String?) -> Int? {
        let m = profileId.flatMap(mac(for:)) ?? macs.first
        return m?.snapshot?.newChat?.attachmentMaxBytes
    }

    /// Chats ignored on their Mac, by the ids used here: they don't worry this phone's buddy either.
    var buddyIgnored: [String: Date] {
        var out: [String: Date] = [:]
        for s in snapshot?.sessions ?? [] {
            if let at = mac(for: s.id)?.snapshot?.buddy?.ignored[MacScope.raw(s.id)] { out[s.id] = at }
        }
        return out
    }

    /// What the Mac of an account can do for a new chat.
    func newChatSupport(profileId: String?) -> NewChatSupport? {
        (profileId.flatMap(mac(for:)) ?? macs.first)?.snapshot?.newChat
    }

    /// The largest file the Mac of `chatId` takes on a reply; nil when it takes none there (older Macs only take
    /// them on new chats).
    func replyAttachmentLimit(chatId: String) -> Int? {
        guard let n = mac(for: chatId)?.snapshot?.newChat, n.replyAttachments == true else { return nil }
        return n.attachmentMaxBytes
    }

    /// Sends the picked files to the Mac of `profileId`, in order, and returns their ids for `RemoteCommand.newChat`.
    /// Nil when one can't be sent (a toast says which and why): start nothing then.
    func upload(_ items: [PickedAttachment], profileId: String) async -> [String]? {
        guard !items.isEmpty else { return [] }
        if isPreview { return items.map { _ in UUID().uuidString } }
        guard let m = mac(for: profileId), let client = m.client, m.canSend else {
            toast = Toast(message: "Your Mac is offline — the files weren't sent.", isError: true)
            return nil
        }
        var ids: [String] = []
        for item in items {
            do {
                ids.append(try await client.upload(item.data, filename: item.name, contentType: item.contentType).id)
            } catch {
                toast = Toast(message: "Couldn't send \(item.name): \(error.localizedDescription)", isError: true)
                return nil
            }
        }
        return ids
    }

    func usage(profileId: String) async throws -> [UsageSample] {
        if isPreview { return Fixtures.usage }
        guard let client = mac(for: profileId)?.client else { return [] }
        return try await client.usage(profileId: MacScope.raw(profileId))
    }

    /// Every Mac's status (and what the phone learns from it: relay room, the Mac's id).
    func refreshStatus() async {
        await withTaskGroup(of: Void.self) { group in
            for m in macs { group.addTask { await m.refreshStatus() } }
        }
    }

    // MARK: Device settings

    /// `key`: a `NotifyEvent` or `NotifyOption`.
    func setNotify(_ key: String, on: Bool, mac m: MacLink? = nil) async {
        guard let m = m ?? macs.first else { return }
        if isPreview {
            if var s = m.bridgeStatus { s.notify[key] = on; m.setStatus(s) }
            return
        }
        guard let client = m.client else { return }
        do { m.setStatus(try await client.register(DeviceRegistration(notify: [key: on]))) } catch { show(error) }
    }

    static let apnsTokenKey = "apnsToken"
    private static let registeredTokenKey = "apnsRegistered"

    func didReceivePushToken(_ hex: String) {
        UserDefaults.standard.set(hex, forKey: Self.apnsTokenKey)
        Task { await registerPushIfNeeded() }
    }

    /// Sends a device registration (Live Activity tokens and the like) to the first Mac, which drives the Live Activity.
    private func registerFirst(_ r: DeviceRegistration) async -> Bool {
        guard !isDemo, let m = macs.first else { return false }
        return await m.register(r) != nil
    }

    /// Sends the APNs token to every Mac once per pairing (and again if it changes): each Mac pushes its own prompts.
    private func registerPushIfNeeded() async {
        for m in macs { await registerPush(m) }
    }

    private func registerPush(_ m: MacLink) async {
        guard !isPreview, let token = UserDefaults.standard.string(forKey: Self.apnsTokenKey) else { return }
        let marker = m.credentials.deviceId + ":" + token + ":sealed"   // sent again once by builds with a push key
        let key = Self.registeredTokenKey + "." + m.key
        // A pairing from before several Macs recorded its marker under the plain key.
        guard UserDefaults.standard.string(forKey: key) != marker,
              UserDefaults.standard.string(forKey: Self.registeredTokenKey) != marker else { return }
        #if DEBUG
        let env = "sandbox"
        #else
        let env = "production"
        #endif
        if await m.register(DeviceRegistration(apnsToken: token, environment: env)) != nil {
            UserDefaults.standard.set(marker, forKey: key)
        }
    }
}
