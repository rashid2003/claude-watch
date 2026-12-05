import Foundation
import Observation
import WatchProtocol

struct Toast: Identifiable, Equatable {
    let id = UUID()
    var message: String
    var isError: Bool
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
    /// The Macs' snapshots merged (only `macFilter`'s when one is picked).
    private(set) var snapshot: Snapshot?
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
    private(set) var messages: [ChatMessage] = []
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

    private(set) var jobs: [String: Job] = [:]
    private var pending: [String: RemoteCommand] = [:]    // by requestId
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
    @ObservationIgnored private var isPreview = false
    @ObservationIgnored private var running = false

    private static let macFilterKey = "macFilter"

    init() {
        Keychain.migrate()
        let list = Keychain.loadAll()
        macFilter = UserDefaults.standard.string(forKey: Self.macFilterKey)
        for (i, c) in list.enumerated() { attach(MacLink(credentials: c, cachedFirst: i == 0)) }
        if let f = macFilter, !macs.contains(where: { $0.key == f }) { macFilter = nil }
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
                                      notify: ["prompt": true, "finished": true, "failed": true, "account": false])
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
        m.onConnect = { [weak self] m, s in self?.didConnect(m, s) }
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
        if m === macs.first, let s = m.snapshot, !isPreview {
            live.update(s, macName: m.name)
        }
    }

    /// Re-merges the snapshots on screen.
    private func rebuild() {
        let ks = keys
        let parts = shown.compactMap { m in m.snapshot?.scoped(MacRoute.tag(for: m.key, keys: ks)) }
        snapshot = Snapshot.merged(parts)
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
        var snap = Fixtures.snapshot
        snap.systemLevel = Fixtures.system.level
        let c = Credentials(baseURLs: [URL(string: "http://demo-mac.local:7433")!], token: "demo",
                            deviceId: "demo-iphone", macName: "Demo MacBook Pro")
        let status = BridgeStatus(macName: "Demo MacBook Pro", version: "demo", warnings: [],
                                  pushConfigured: true, deviceId: "demo-iphone",
                                  notify: ["prompt": true, "finished": true, "failed": true, "account": false])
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
        snapshot = nil
        messages = []
        openChatId = nil
        pending = [:]
        jobs = [:]
        toast = nil
        macFilter = nil
    }

    var isPaired: Bool { !macs.isEmpty }
    var canSend: Bool { connection == .connected }
    var prompts: [PendingPrompt] { snapshot?.prompts ?? [] }

    func isPending(_ key: String) -> Bool { pending.values.contains { $0.key == key } }
    func isPending(prefix: String) -> Bool { pending.values.contains { $0.key.hasPrefix(prefix) } }

    // MARK: Lifecycle

    func start() {
        running = true
        for m in macs { m.start() }
    }

    func stop() {
        running = false
        if isPreview { return }
        for m in macs { m.stop() }
        RelayProxy.resetAll()
    }

    /// Retry now instead of waiting out the backoff (pull to refresh, the retry buttons). An attempt
    /// already under way is left to finish, so pulling or scrolling repeatedly doesn't restart it.
    func reconnect() {
        for m in shown { m.reconnect() }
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
            snapshot = nil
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

    private func didConnect(_ m: MacLink, _ s: StreamSocket) {
        lastError = nil
        if let id = openChatId, mac(for: id) === m {
            Task { try? await s.send(WSClientMessage(type: .subscribe, chatId: MacScope.raw(id), cursors: true)) }
        }
        Task {
            await m.refreshStatus()
            await registerPush(m)
            await prefetchRecent(m)
        }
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
        case .work(let raw, let w):
            guard MacScope.scope(raw, tag) == openChatId else { return }
            work = w
        case .job(let j):
            record(j.scoped(tag))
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
        mac(for: id)?.send(WSClientMessage(type: .subscribe, chatId: MacScope.raw(id), cursors: true))
    }

    func close(chat id: String) {
        guard openChatId == id else { return }
        if !isPreview, !isDemo, !messagesStale { saveOpenChat(after: 0) }
        openChatId = nil
        mac(for: id)?.send(WSClientMessage(type: .unsubscribe, chatId: MacScope.raw(id)))
    }

    func loadOlder() async {
        guard let id = openChatId, let cursor = olderCursor, !loadingOlder, let client = mac(for: id)?.client else { return }
        loadingOlder = true
        defer { loadingOlder = false }
        do {
            let page = try await client.messages(chatId: MacScope.raw(id), older: cursor, limit: 50)
            guard id == openChatId else { return }
            let fresh = page.messages.filter { messageIndex[$0.id] == nil }
            messages.insert(contentsOf: fresh, at: 0)
            olderCursor = page.older
            rebuildIndex()
        } catch {
            show(error)
        }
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

    /// Sends a command to its Mac (`RemoteCommand.mac`) and waits for its final job. Nothing is queued while offline.
    @discardableResult
    func perform(_ c: RemoteCommand) async -> Job? {
        if isPreview { return await simulate(c) }
        guard let m = mac(key: c.mac) else {
            toast = Toast(message: "That Mac isn't paired with this iPhone any more.", isError: true)
            return nil
        }
        guard let client = m.client, m.canSend else {
            toast = Toast(message: (hasSeveralMacs ? m.name : "Your Mac") + " is offline — nothing was sent.", isError: true)
            return nil
        }
        let tag = self.tag(m)
        pending[c.requestId] = c
        defer { pending[c.requestId] = nil }
        do {
            let job = try await client.perform(c).scoped(tag)
            record(job)
            let final = await waitForFinal(job, c, on: m)
            if final.status == .failed || final.status == .blocked {
                toast = Toast(message: final.reason ?? "\(c.label) failed.", isError: true)
            }
            return final
        } catch RemoteError.unauthorized {
            lostPairing(m)
            return nil
        } catch {
            show(error)
            return nil
        }
    }

    /// Demo mode: pretend the Mac did it after a moment.
    private func simulate(_ c: RemoteCommand) async -> Job {
        pending[c.requestId] = c
        try? await Task.sleep(for: .seconds(1))
        pending[c.requestId] = nil
        let m = mac(key: c.mac)
        let tag = m.map(self.tag)
        // An answered prompt goes away, as it would once the Mac passed the answer on.
        if c.key.hasPrefix("prompt:"), let m, var s = m.snapshot {
            let id = MacScope.raw(String(c.key.dropFirst("prompt:".count)))
            s.prompts.removeAll { $0.id == id }
            m.setPreview(snapshot: s)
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
        if isDemo { toast = Toast(message: "demo · \(c.label.lowercased()) simulated, nothing was sent", isError: false) }
        return Job(id: "demo-" + c.requestId, requestId: c.requestId, command: c.label, target: nil, status: .done, at: Date())
            .scoped(tag ?? nil)
    }

    /// Final status arrives over the WebSocket; the command is also resent now and then (same requestId,
    /// so the bridge just reports the job) in case that event was lost in a reconnect.
    private func waitForFinal(_ start: Job, _ c: RemoteCommand, on m: MacLink) async -> Job {
        var job = start
        var waited: Double = 0, sinceResend: Double = 0
        while !job.status.isFinal && waited < 600 {
            try? await Task.sleep(for: .milliseconds(250))
            waited += 0.25; sinceResend += 0.25
            if let j = jobs[job.id] { job = j }
            if !job.status.isFinal, m.canSend, sinceResend >= (waited < 30 ? 5 : 15), let client = m.client {
                sinceResend = 0
                if let j = try? await client.perform(c).scoped(tag(m)) { record(j); job = j }
            }
        }
        return job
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

    func setNotify(_ event: NotifyEvent, on: Bool, mac m: MacLink? = nil) async {
        guard let m = m ?? macs.first else { return }
        if isPreview {
            if var s = m.bridgeStatus { s.notify[event.rawValue] = on; m.setStatus(s) }
            return
        }
        guard let client = m.client else { return }
        do { m.setStatus(try await client.register(DeviceRegistration(notify: [event.rawValue: on]))) } catch { show(error) }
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
        let marker = m.credentials.deviceId + ":" + token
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
