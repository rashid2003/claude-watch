import AppKit
import Foundation
import IOKit.ps
import IOKit.pwr_mgt
import WatchBridge
import WatchCore

extension ChatFeed: MessageSource {
    public var liveWork: LiveWork? { work }
}

extension CommandFeed: MessageSource {}

/// Connects the iPhone bridge to the Monitor: answers its reads, runs its commands, and turns
/// events into push notifications.
final class BridgeController: BridgeHandler, @unchecked Sendable {
    let monitor: Monitor
    let server: BridgeServer
    let broker = PromptBroker(path: Paths.bridgeSocket)
    /// Sends through the relay (`syncRelay` points it there).
    let pusher = Pusher()
    let liveActivities = LiveActivityDriver()
    let runner: HeadlessRunner
    private let lock = NSLock()
    private var latest: Snapshot?
    /// Signalled with every new Monitor snapshot (`latest`), so a command can wait for the poll that shows its effect.
    private let snapshotArrived = NSCondition()
    private var snapshotCount = 0
    private var touched: [String: Date] = [:]          // chats the phone acted on -> when
    /// Replies sent from the phone while their chat was busy.
    let replies = ReplyQueue(url: Paths.replyQueue)
    private var sentAt: [String: Date] = [:]           // chat -> when a reply last went out
    /// One model switch is typed at a time: each puts the settings file back when it's done.
    private let modelTyping = NSLock()
    private var draining = Set<String>()                // chats whose queued replies are being sent
    /// Unsent text per chat: posted by the phone, or read from the desktop composer while a phone watches the chat.
    let drafts = DraftBook(url: Paths.drafts)
    /// "Continue at reset" requests; sent from `update` once due.
    let schedule = ContinueSchedule(url: Paths.continueSchedule)
    /// Called on the main queue with the scheduled continues when they change (Mac chat list).
    var onSchedule: (([ScheduledContinue]) -> Void)?
    private let draftReader = DesktopDraftReader()
    private let draftQueue = DispatchQueue(label: "claude-watch.drafts", qos: .utility)
    private var draftTimer: DispatchSourceTimer?
    private var powerObservers: [NSObjectProtocol] = []
    /// Called on the main queue with every chat's draft when one changes (Mac chat list).
    var onDrafts: (([String: ChatDraft]) -> Void)?
    /// Transcripts read from their end, so opening a chat on the phone reads only its newest lines and reopening only what is new.
    private let transcripts: TranscriptCache
    private var chatNotices = ChatNoticeLedger()
    /// Which prompts were pushed already (one push per prompt) and which went away (their pushes get cleared).
    private var promptPushes = PromptPushLedger()
    private var firstSnapshot = true
    private var sleepAssertion: IOPMAssertionID = 0
    /// Between willSleep and didWake: the relay stays off (it said "away") until the Mac is back.
    private var asleep = false
    private var asleepAt: Date?
    private let work = DispatchQueue(label: "claude-watch.remote-actions")
    /// Rename / archive / delete / end from the phone, each chat its own agent's way.
    private lazy var chats: ChatManager = {
        let monitor = monitor
        return ChatManager(
            edits: monitor.edits,
            profiles: { monitor.desktopProfiles },
            isRunning: { ClaudeProcesses.pid(for: $0, in: ClaudeProcesses.list()) != nil },
            transcripts: { info in
                let ids = (info.cliSessionId.map { [$0] } ?? []) + info.priorCliSessionIds
                return monitor.sync { m in ids.flatMap { m.transcriptURLs(cliSessionId: $0) } }
            },
            window: { action, title, chat, profile, verify in
                DesktopActions.manageInWindow(action, title: title, session: chat, profile: profile, verify: verify)
            },
            archive: monitor.terminalArchive)
    }()
    /// CLI dirs and whether the `claude` CLI is found: looked up off the snapshot path, at most once a minute.
    private var cliInfo: (at: Date, cliFound: Bool, dirs: [CLIDir], iterm: Bool)?
    private var cliInfoLoading = false
    private let cliInfoQueue = DispatchQueue(label: "claude-watch.cli-info", qos: .utility)
    /// Set by WatchModel; the source of `systemHealth()` and of re-measuring after a clean.
    weak var systemWatch: SystemWatch?
    private var health: SystemHealth?
    /// Called on the main queue when devices, pairing or status change (menu UI).
    var onChange: (() -> Void)?

    static var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev" }

    /// Refuses tailnet peers that aren't signed into this Mac's Tailscale account.
    let owner = TailnetOwner()
    /// The relay connection, while Settings has it on.
    private(set) var relay: RelayConnector?
    private var relayError: String?

    init(monitor: Monitor) {
        self.monitor = monitor
        // Live work of a chat opened from its end starts from the scanner's full read. The cache is only
        // used on the bridge queue, never the monitor's, so waiting on the monitor queue here is safe.
        transcripts = TranscriptCache(workSeed: { [weak monitor] url in monitor?.sync { $0.workSeed(transcript: url) } })
        let cfg = monitor.config
        server = BridgeServer(port: UInt16(clamping: cfg.bridgePort), devices: DeviceStore(url: Paths.devices),
                              audit: AuditLog(url: Paths.remoteLog), macName: Host.current().localizedName ?? "Mac",
                              handler: nil, hosts: { ["127.0.0.1"] + TailscaleAddresses.current() })
        let socket = Paths.bridgeSocket
        let tool = Self.cliPath()
        runner = HeadlessRunner(promptTool: { sid in tool.map { [$0, "prompt-tool", "--socket", socket, "--session", sid] } })
        server.handler = self
        let uploads = UploadStore(root: Paths.uploads)
        server.uploads = uploads
        DispatchQueue.global(qos: .utility).async { uploads.cleanup() }
        let macId = MacIdentity.load(at: Paths.devices.deletingLastPathComponent().appendingPathComponent("mac-id"))
        server.macId = macId
        pusher.macId = macId
        // Read the setting per connection, so turning it off or on in Settings applies right away.
        server.peerCheck = { [owner, monitor] in !monitor.config.requireTailnetOwner || owner.allows($0) }
        server.onDevicesChanged = { [weak self] in self?.devicesChanged() }
        // A transcript was written: the chats open on a phone get their new messages now, not at the next tick.
        monitor.onFilesChanged = { [weak server] paths in
            if paths.contains(where: { $0.hasSuffix(".jsonl") }) { server?.pokeFeeds() }
        }
        // Claude Code lifecycle hooks (`claude-watch hook-event`): a turn started or ended, poll now.
        server.hookToken = HookToken.loadOrCreate()
        server.onHook = { [weak monitor] body in
            if let h = HookSignal(hookInput: body) { monitor?.hook(h) }
        }
        server.pairing.onClose = { [weak self] in DispatchQueue.main.async { self?.onChange?() } }
        broker.describe = { [weak self] id in
            guard let s = self?.session(id) else { return nil }
            return (s.info.title, s.info.profileId)
        }
        broker.onChange = { [weak self] _ in self?.republish() }
        // Terminal prompt hook: hold the terminal's request while a phone can be asked; with one paired but out of
        // reach (or a chat not listed yet), hold it briefly in case that changes.
        broker.holdHook = { [weak self] id in
            guard let self else { return .release }
            let devices = self.server.devices.all
            return .decide(paired: !devices.isEmpty, reachable: self.phoneReachable(devices),
                           terminalChat: self.session(id).map { $0.info.isTerminalChat })
        }
        pusher.onError = { [weak self] e in
            self?.server.audit.append(device: "this Mac", command: "push", target: nil, result: "failed", reason: e)
        }
        pusher.onInvalidToken = { [weak self] id in self?.server.devices.update(id) { $0.apnsToken = nil } }
        runner.onExit = { [weak self] sid, _ in self?.broker.clear(chatId: sid); self?.monitor.refreshNow() }
    }

    /// The claude-watch CLI (it serves the prompt tool): next to the app binary, else ~/.local/bin.
    static func cliPath() -> String? {
        let fm = FileManager.default
        let sibling = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("claude-watch").path
        for p in [sibling, Paths.home.appendingPathComponent(".local/bin/claude-watch").path].compactMap({ $0 })
        where fm.isExecutableFile(atPath: p) { return p }
        return nil
    }

    func start() {
        guard monitor.config.bridgeEnabled else { return }
        try? broker.start()
        server.start()
        syncRelay()
        // How push stands goes in the log: without it a phone that hears nothing can't be explained.
        server.audit.append(device: "this Mac", command: "push-setup", target: nil, result: pusher.isConfigured ? "ready" : "off",
                            reason: pushOff)
        let t = DispatchSource.makeTimerSource(queue: draftQueue)
        t.schedule(deadline: .now() + 2, repeating: 2, leeway: .milliseconds(500))
        t.setEventHandler { [weak self] in self?.pollDesktopDrafts() }
        t.resume()
        draftTimer = t
        let all = drafts.all
        let scheduled = schedule.all
        DispatchQueue.main.async { [weak self] in self?.onDrafts?(all); self?.onSchedule?(scheduled) }
        observeSleep()
        // Development: pair the Simulator without the menu (CLAUDE_WATCH_DEV_PAIR_CODE=123456).
        if let code = ProcessInfo.processInfo.environment["CLAUDE_WATCH_DEV_PAIR_CODE"], code.count == 6 {
            server.pairing.open(code: code, lifetime: 3600)
        }
    }

    func stop() {
        powerObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        powerObservers = []
        draftTimer?.cancel()
        draftTimer = nil
        relay?.stop()
        relay = nil
        server.stop()
        broker.stop()
        setKeepAwake(false)
    }

    /// Live Activities show the Mac offline as soon as it sleeps, and current again as soon as it wakes.
    private func observeSleep() {
        BuddyPrefs.shared.onSync = { [weak self] in self?.republish() }   // the phone's buddy follows
        let nc = NSWorkspace.shared.notificationCenter
        // Delivered on the main thread; the system waits for observers, so the goodbye push gets out before sleep.
        powerObservers = [
            nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { [weak self] _ in
                guard let self else { return }
                // Tell the relay first (phones then hear "asleep since …"), in parallel with the Live Activity pushes.
                let away = DispatchGroup()
                if let r = lock.withLock({ self.asleep = true; self.asleepAt = Date(); return self.relay }) {
                    away.enter()
                    r.goAway("sleep") { away.leave() }
                }
                macGoingOffline(LiveLimits.Offline.sleep)
                _ = away.wait(timeout: .now() + 1)
            },
            nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [weak self] _ in
                guard let self else { return }
                let r = lock.withLock { self.asleep = false; return self.relay }
                r?.start()
                macWoke()
            },
        ]
    }

    /// A paired phone is connected now, or can be reached with a push.
    private func phoneReachable(_ devices: [Device]) -> Bool {
        guard !devices.isEmpty else { return false }
        return server.hasSocketClients || (pusher.isConfigured && devices.contains { $0.apnsToken != nil && $0.wants(.prompt) })
    }


    // MARK: Snapshot fan-out

    func update(_ s: Snapshot) {
        releaseStaleHookPrompts(s)
        let merged = merge(s)
        lock.withLock { latest = s }
        snapshotArrived.lock(); snapshotCount += 1; snapshotArrived.broadcast(); snapshotArrived.unlock()
        server.publish(snapshot: merged)
        notifyTransitions(merged)
        driveLiveActivities(merged)
        drainModels(merged)
        drainReplies(merged)
        fireScheduled(merged)
        evaluateKeepAwake(merged)
        syncRelay()
    }

    // MARK: Relay

    /// A sleep that was called off, or a didWake that never came, would leave the Mac "away" for good. The display being
    /// on well after willSleep says it's awake (a dark wake keeps it off).
    private func noticeMissedWake() {
        guard let since = lock.withLock({ asleep ? asleepAt : nil }), Date().timeIntervalSince(since) > 10,
              CGDisplayIsAsleep(CGMainDisplayID()) == 0 else { return }
        lock.withLock { asleep = false }
        macWoke()
    }

    var relayStatus: RelayConnector.Status { relay?.status ?? (relayError.map { .failed($0) } ?? .off) }

    /// Follows the Settings toggle and address (checked on every snapshot, so edits apply within a poll).
    private func syncRelay() {
        let cfg = monitor.config
        let want = cfg.bridgeEnabled && cfg.relayEnabled
        if let r = relay, !want || r.url != cfg.relayURL {
            r.stop()
            relay = nil
        }
        if !want { pusher.endpoint = nil }
        noticeMissedWake()
        // start() does nothing when already running.
        if want, let r = relay, !lock.withLock({ asleep }) { r.start() }
        guard want, relay == nil else { return }
        do {
            let r = try RelayConnector(url: cfg.relayURL, identity: RelayIdentity.loadOrCreate(at: Paths.relayIdentity),
                                       localPort: server.port)
            r.onStatus = { [weak self] _ in DispatchQueue.main.async { self?.onChange?() } }
            relay = r
            relayError = nil
            // A side-by-side build shares the iPhone with the installed app: only that one pushes.
            pusher.endpoint = Paths.isSideBySide ? nil : Pusher.Endpoint(relay: r.url, identity: r.identity)
            r.start()
        } catch {
            relayError = "Relay identity: \(error.localizedDescription)"
        }
    }

    /// Why a locked iPhone hears nothing from this Mac; nil when push is on.
    var pushOff: String? {
        if pusher.isConfigured { return nil }
        if Paths.isSideBySide { return "this side-by-side build doesn't send notifications" }
        return relayError ?? (monitor.config.relayEnabled ? "the relay address isn't valid" : "the relay is off in Settings, and notifications go through it")
    }

    private func republish() {
        guard let s = lock.withLock({ latest }) else { return }
        let merged = merge(s)
        server.publish(snapshot: merged)
        notifyTransitions(merged)
        driveLiveActivities(merged)
    }

    /// A terminal hook prompt goes back to the terminal once it was answered there (the transcript
    /// moved on) or the terminal session closed.
    private func releaseStaleHookPrompts(_ s: Snapshot) {
        for p in broker.prompts where PromptBroker.isHook(p.id) {
            guard let sess = s.sessions.first(where: { $0.id == p.chatId }) else {
                // A chat started seconds ago may not be listed yet: the broker's grace covers that.
                if Date().timeIntervalSince(p.at) > broker.hookGrace { broker.release(id: p.id) }
                continue
            }
            // A sub-agent's prompt: the chat's own transcript moving says nothing (another agent or the chat goes on).
            let movedOn = p.agent == nil && (sess.tail.lastAt.map { $0 > p.at.addingTimeInterval(1) } ?? false)
            if movedOn || sess.info.openInTerminal != true { broker.release(id: p.id) }
        }
    }

    /// Adds headless prompts; a chat with one counts as waiting.
    private func merge(_ s: Snapshot) -> Snapshot {
        var m = s
        m.systemLevel = lock.withLock { health?.level }
        m.replies = replies.all
        m.drafts = drafts.all
        m.scheduled = schedule.all
        m.newChat = newChatSupport()
        m.buddy = BuddyPrefs.shared.sync
        var tokens: [String: Bool] = [:]   // asked once per account
        for a in m.accounts.indices {
            for i in m.accounts[a].sessions.indices {
                let info = m.accounts[a].sessions[i].info
                guard info.isCommand != true else { continue }
                let ok = info.isTerminalChat || tokens[info.profileId] ?? TokenStore.has(info.profileId)
                if !info.isTerminalChat { tokens[info.profileId] = ok }
                m.accounts[a].sessions[i].info.canSetModel = ok ? true : nil
            }
        }
        // One identity per prompt: once the phone answered a hook/headless prompt, the transcript's copy of the same
        // tool call stays hidden until the transcript moves on (it used to come back with fresh buttons for up to a
        // poll: "the question again").
        let before = m.prompts
        m.prompts = broker.removingAnswered(before).map { explainViewOnly($0) }
        let extra = broker.prompts
        // A chat whose only prompt was hidden that way reads "working" (Claude goes on), not "waiting".
        if m.prompts.count != before.count {
            let hidden = Set(before.map(\.chatId)).subtracting(m.prompts.map(\.chatId)).subtracting(extra.map(\.chatId))
            for a in m.accounts.indices {
                for i in m.accounts[a].sessions.indices
                where hidden.contains(m.accounts[a].sessions[i].id) && m.accounts[a].sessions[i].activity == .waiting {
                    m.accounts[a].sessions[i].activity = .working
                }
            }
        }
        guard !extra.isEmpty else { return m }
        // A terminal prompt the phone can answer (through the hook) replaces its view-only copy.
        let answerable = Set(extra.map(\.chatId))
        m.prompts.removeAll { $0.source != .headless && answerable.contains($0.chatId) }
        m.prompts += extra
        let waiting = Set(extra.map(\.chatId))
        for a in m.accounts.indices {
            for i in m.accounts[a].sessions.indices where waiting.contains(m.accounts[a].sessions[i].id) {
                m.accounts[a].sessions[i].activity = .waiting
            }
        }
        return m
    }

    /// A terminal question the phone can only look at gets a reason from what the prompt hook saw of it: no phone
    /// then, or no hook at all (it's off, or the chat started before it was set up).
    private func explainViewOnly(_ p: PendingPrompt, now: Date = Date()) -> PendingPrompt {
        guard p.viewOnlyReason == ViewOnlyReason.terminalKeys || p.viewOnlyReason == ViewOnlyReason.terminalPlan,
              p.id.hasPrefix(p.chatId + "/") else { return p }
        let toolUseId = String(p.id.dropFirst(p.chatId.count + 1))
        let outcome = broker.hookOutcome(chatId: p.chatId, toolUseId: toolUseId, now: now)
        let age = now.timeIntervalSince(p.at)
        // Only read the settings when it matters: no hook request came for it.
        let installed = outcome == nil && age >= PromptBroker.hookLateness
            ? CLIConfigDir.profile(id: p.profileId).map { PromptHookInstaller.isInstalled(settings: $0.dataDir.appendingPathComponent("settings.json")) } ?? true
            : true
        guard let why = PromptBroker.hookReason(outcome: outcome, hookInstalled: installed, age: age) else { return p }
        var q = p
        q.viewOnlyReason = why
        return q
    }

    // MARK: New chat

    /// What the phone's new-chat sheet needs to know about this Mac. The CLI lookup runs in the background; until the
    /// first one finishes there is none.
    private func newChatSupport() -> NewChatSupport? {
        let info = lock.withLock { () -> (at: Date, cliFound: Bool, dirs: [CLIDir], iterm: Bool)? in
            if (cliInfo.map { Date().timeIntervalSince($0.at) > 60 } ?? true) && !cliInfoLoading {
                cliInfoLoading = true
                cliInfoQueue.async { [weak self] in self?.loadCLIInfo() }
            }
            return cliInfo
        }
        guard let info else { return nil }
        let cfg = monitor.config
        return NewChatSupport(cliFound: info.cliFound, cliDirs: info.dirs,
                              terminalApp: cfg.terminalApp ?? (info.iterm ? .iterm2 : .terminal),
                              runCommandAllowed: cfg.remoteRunCommand, attachmentMaxBytes: server.uploads?.maxBytes,
                              replyAttachments: server.uploads == nil ? nil : true, shellSessions: true,
                              models: ModelCatalog.models, efforts: ModelCatalog.efforts)
    }

    @discardableResult
    private func loadCLIInfo() -> (cliFound: Bool, dirs: [CLIDir]) {
        let dirs = CLIConfigDir.discover().map {
            CLIDir(id: $0.profileId, name: $0.profile.name, accountUuid: $0.account?.identity, email: $0.account?.email)
        }
        let found = CLIRetry.binary(for: CLIConfigDir.profile(id: Profile.terminalId) ?? Profile(id: Profile.terminalId, name: "Terminal",
                                                                                                    dataDir: Paths.home.appendingPathComponent(".claude"))) != nil
        let iterm = TerminalInjector.isRunning("iTerm2")
        lock.withLock { cliInfo = (Date(), found, dirs, iterm); cliInfoLoading = false }
        return (found, dirs)
    }

    /// The phone's pre-flight, run again here on what the Mac sees now: the first thing that blocks, if any.
    private func preflight(profileId: String, profile p: Profile, cwd: String, prompt: String, target: NewChatTarget,
                           openWindow: Bool) -> NewChatPreflight.Issue? {
        let info = lock.withLock({ cliInfo }).map { ($0.cliFound, $0.dirs) } ?? loadCLIInfo()
        var snap = lock.withLock { latest }
        snap?.newChat = NewChatSupport(cliFound: info.0, cliDirs: info.1)
        let choice = NewChatChoice.list(target, snapshot: snap).first { $0.id == profileId }
            ?? NewChatChoice(id: profileId, name: p.name, account: snap?.account(forProfile: profileId) ?? snap?.accounts.first { $0.id == profileId },
                             cliDir: info.1.first { $0.id == profileId })
        let check = checkFolder(cwd)
        let folder: NewChatPreflight.Folder = check.map { !$0.exists ? .missing : $0.trusted ? .trusted : .untrusted } ?? .unknown
        return NewChatPreflight.check(.init(target: target, openWindow: openWindow, connected: true, choice: choice,
                                            support: snap?.newChat, folder: cwd, folderStatus: folder, prompt: prompt)).blocking.first
    }

    /// "Start in Terminal": a new terminal window in the folder running `claude` under the account's CLI login.
    private func newChatWindow(profile p: Profile, cwd: String, prompt: String, addDirs: [String],
                               model: ModelChoice?) -> (JobStatus, String?) {
        guard let run = terminalProfile(for: p) else { return (.failed, "\(p.name) has no terminal (CLI) login on the Mac") }
        guard let bin = CLIRetry.binary(for: run) else { return (.failed, "claude CLI not found") }
        // The default dir runs with no CLAUDE_CONFIG_DIR, like HeadlessRunner does.
        let dir = run.id == Profile.terminalId ? nil : CLIConfigDir(dir: run.dataDir, isDefault: false).env
        let app = TerminalLaunch.app(for: monitor.config.terminalApp)
        return result(TerminalLaunch.open(TerminalLaunch.newChat(binary: bin, cwd: cwd, configDir: dir, prompt: prompt,
                                                                addDirs: addDirs, model: model), in: app))
    }

    // MARK: Drafts

    func setDraft(chatId: String, text: String, device: Device) -> Bool {
        guard session(chatId) != nil else { return false }
        if drafts.setPhone(chatId: chatId, text: text) { draftsChanged() }
        return true
    }

    /// Reads the desktop composer of chats a phone has open (every 2 s; nothing when no phone watches).
    private func pollDesktopDrafts() {
        let watched = server.watchedChats
        drafts.forgetDesktop(except: watched)
        guard !watched.isEmpty else { return draftReader.reset() }
        var changed = false
        for id in watched.sorted() {
            guard let s = session(id), !s.info.isTerminalChat, let p = profile(s.info.profileId),
                  let text = draftReader.read(session: s.info, profile: p) else { continue }
            if drafts.observeDesktop(chatId: id, text: text) { changed = true }
        }
        if changed { draftsChanged() }
    }

    private func draftsChanged() {
        if let s = lock.withLock({ latest }) { server.publish(snapshot: merge(s)) }
        let all = drafts.all
        DispatchQueue.main.async { [weak self] in self?.onDrafts?(all) }
    }

    private func session(_ id: String) -> SessionStatus? {
        lock.withLock { latest }?.accounts.lazy.flatMap(\.sessions).first { $0.id == id }
    }

    /// The terminal (CLI config dir) profile signed into the same account as `p`, if there is one.
    private func terminalProfile(for p: Profile) -> Profile? {
        if p.isTerminal { return p }
        guard let snap = lock.withLock({ latest }), let a = snap.account(forProfile: p.id) else { return nil }
        return snap.profiles.first { a.memberProfileIds.contains($0.id) && $0.isTerminal }
    }

    private func profile(_ id: String) -> Profile? {
        lock.withLock { latest }?.profiles.first { $0.id == id } ?? monitor.profile(id: id)
    }

    // MARK: System health

    /// Every reading: streams it to watching phones, and republishes the snapshot when the level changes.
    func systemSample(_ h: SystemHealth) {
        let changed = lock.withLock { () -> Bool in
            let c = health?.level != h.level
            health = h
            return c
        }
        server.publish(system: h)
        if changed { republish() }
    }

    func systemAlert(_ level: HealthLevel, _ h: SystemHealth) {
        pushSystem(title: SystemText.title(level, reasons: h.reasons), body: SystemText.body(reasons: h.reasons, apps: h.apps))
    }

    func pushSystem(title: String, body: String) {
        push(PushNote(category: PushCategory.system, title: title, body: body, collapseId: "system"), .system)
    }

    func systemHealth() -> SystemHealth? {
        systemWatch?.wantCleanable()
        guard var h = systemWatch?.latest ?? lock.withLock({ health }) else { return nil }
        h.auto = monitor.config.system.auto.summary
        return h
    }

    // MARK: BridgeHandler reads

    func snapshot() -> Snapshot? { lock.withLock { latest }.map(merge) }

    func status(for device: Device) -> BridgeStatus {
        var w: [String] = []
        if !UIRetry.isTrusted { w.append("Accessibility permission is missing on the Mac, so prompts can't be answered and new chats can't be started.") }
        if let why = pushOff { w.append("Notifications are off: " + why) }
        if let e = pusher.lastError { w.append(e) }
        let relayUp = relayStatus == .connected
        if TailscaleAddresses.current().isEmpty && !relayUp {
            w.append("Tailscale isn't connected on the Mac and the relay is off; only this Mac can reach the bridge.")
        }
        if case .failed(let why) = relayStatus { w.append("Relay: \(why)") }
        if let e = server.lastError { w.append(e) }
        if monitor.config.requireTailnetOwner && owner.unavailable && !TailscaleAddresses.current().isEmpty {
            w.append("The Tailscale CLI isn't available, so the bridge can't check that connecting devices are yours.")
        }
        if let r = owner.lastRefused { w.append(r) }
        let profiles = lock.withLock { latest }?.profiles ?? []
        let noToken = profiles.filter { !$0.isTerminal && !TokenStore.has($0.id) }.map(\.name)
        if !noToken.isEmpty {
            w.append("No CLI token for \(noToken.joined(separator: ", ")): replies there are typed into the desktop window instead.")
        }
        let denied = profiles.filter { TokenStore.wasDenied($0.id) }.map(\.name)
        if !denied.isEmpty {
            w.append("Keychain access to the CLI token for \(denied.joined(separator: ", ")) was denied, so Session Watch "
                     + "won't ask again until it restarts; replies there are typed into the desktop window instead.")
        }
        if Self.cliPath() == nil { w.append("claude-watch CLI not found, so background replies can't ask you about tools.") }
        return BridgeStatus(macName: server.macName, version: Self.version, warnings: w, pushConfigured: pusher.isConfigured,
                            deviceId: device.id, notify: device.notifySettings, relay: relay?.info, macId: server.macId)
    }

    private func transcript(_ chatId: String) -> URL? {
        guard let cli = session(chatId)?.info.cliSessionId else { return nil }
        return monitor.sync { $0.transcriptURL(cliSessionId: cli) }
    }

    /// A command run from the phone: all of it is one page (the command, its output, how it ended).
    private func commandPage(_ chatId: String) -> MessagesPage? {
        CommandRuns.messages(chatId).map { MessagesPage(messages: $0, before: nil) }
    }

    func messages(chatId: String, before: Int?, limit: Int) -> MessagesPage? {
        if CommandRuns.isId(chatId) { return before == nil ? commandPage(chatId) : MessagesPage(messages: [], before: nil) }
        return transcript(chatId).map { transcripts.page($0, before: before, limit: limit) }
    }

    func messages(chatId: String, cursor: String?, limit: Int) -> MessagesPage? {
        if CommandRuns.isId(chatId) { return cursor == nil ? commandPage(chatId) : MessagesPage(messages: [], before: nil) }
        return transcript(chatId).map { transcripts.page($0, cursor: cursor, limit: limit) }
    }

    func agentMessages(chatId: String, agent: String, cursor: String?, limit: Int) -> Result<MessagesPage, PageRefusal> {
        Self.agentPage(transcript: CommandRuns.isId(chatId) ? nil : transcript(chatId), agent: agent, cursor: cursor, limit: limit)
    }

    func file(chatId: String, path: String, base: String?) -> Result<ServedFile, PageRefusal> {
        guard let s = session(chatId) else { return .failure(PageRefusal(404, "That chat isn't listed on the Mac any more")) }
        let access = CommandRuns.isId(chatId) ? CommandRuns.fileAccess(chatId)
            : FileAccess(folders: [s.info.cwd], record: transcript(chatId))
        return access.find(path, base: base).map { found in
            switch found {
            case .file(let path, let data): .file(path: path, data: data)
            case .folder(let l): .folder(l)
            }
        }.mapError { PageRefusal($0.status, $0.message) }
    }

    /// A sub-agent's page, or why there is none.
    static func agentPage(transcript: URL?, agent: String, cursor: String?, limit: Int) -> Result<MessagesPage, PageRefusal> {
        guard let transcript else {
            return .failure(PageRefusal(404, "The Mac can't find this chat's transcript. Pull to refresh the chat list and open the chat again."))
        }
        guard let meta = Subagents.find(transcript: transcript, key: agent) else {
            return .failure(PageRefusal(404, "This sub-agent has no transcript on the Mac yet (it may not have started, or Claude Code removed it). Its result shows in the chat when it ends."))
        }
        return .success(Subagents.page(transcript: meta.transcript, cursor: cursor, limit: limit))
    }

    func subscribe(chatId: String) -> (source: MessageSource, initial: [ChatMessage])? {
        if CommandRuns.isId(chatId) {
            let feed = CommandFeed(id: chatId)
            return CommandRuns.messages(chatId).map { (feed, $0) }
        }
        guard let url = transcript(chatId) else { return nil }
        let (all, feed) = transcripts.open(url)
        return (feed, all)
    }

    func subscribe(chatId: String, limit: Int) -> (source: MessageSource, page: MessagesPage)? {
        if CommandRuns.isId(chatId) {
            let feed = CommandFeed(id: chatId)
            return commandPage(chatId).map { (feed, $0) }
        }
        guard let url = transcript(chatId) else { return nil }
        let (page, feed) = transcripts.open(url, limit: limit)
        return (feed, page)
    }

    func folders(profileId: String) -> [FolderSuggestion] {
        guard let s = lock.withLock({ latest }) else { return [] }
        let members = s.account(forProfile: profileId)?.memberProfileIds ?? [profileId]
        var best: [String: Date] = [:]
        let index = SessionIndex()
        for p in s.profiles where members.contains(p.id) {
            for info in index.sessions(for: p) where !info.cwd.isEmpty {
                best[info.cwd] = max(best[info.cwd] ?? .distantPast, info.lastActivityAt)
            }
        }
        let accepted = WorkspaceTrust.acceptedFolders()
        return best.filter { FileManager.default.fileExists(atPath: $0.key) }
            .map { FolderSuggestion(cwd: $0.key, lastUsedAt: $0.value, trusted: WorkspaceTrust.isTrusted($0.key, accepted: accepted)) }
            .sorted { $0.lastUsedAt > $1.lastUsedAt }.prefix(40).map { $0 }
    }

    func checkFolder(_ path: String) -> FolderCheck? {
        let p = (path.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        var dir: ObjCBool = false
        let exists = p.hasPrefix("/") && FileManager.default.fileExists(atPath: p, isDirectory: &dir) && dir.boolValue
        return FolderCheck(path: p, exists: exists, trusted: exists && WorkspaceTrust.isTrusted(p))
    }

    func usage(profileId: String) -> [UsageSample] {
        guard let s = lock.withLock({ latest }), let a = s.account(forProfile: profileId) else { return [] }
        let org = a.accountUuid?.split(separator: "/").last.map(String.init)
        let since = Date().addingTimeInterval(-7 * 86400)
        return s.profiles.filter { a.memberProfileIds.contains($0.id) }
            .map { UsageHistoryReader.read(profile: $0).filter { (org == nil || $0.org == org) && $0.t > since } }
            .max { ($0.last?.t ?? .distantPast) < ($1.last?.t ?? .distantPast) } ?? []
    }

    // MARK: Commands

    func check(_ command: BridgeCommand) -> (Int, String)? {
        switch command {
        case .reply(let id, _):
            guard let s = session(id) else { return (404, "That chat isn't listed on the Mac any more") }
            if s.info.openInTerminal == true, s.activity == .waiting { return (409, TerminalInjector.waitingMessage) }
        case .answer(let cid, let pid, _, _):
            switch matchPrompt(chatId: cid, promptId: pid) {
            case .alreadyAnswered: break   // run says so as done: the prompt is closed, which is what the tap was for
            case .changed: return (409, DeliveryIssue.promptChanged.reason)
            case .found(let p):
                if !p.isAnswerable { return (409, p.viewOnlyReason ?? (p.kind == .question ? "Answer this question on the Mac" : Self.answerInTerminal)) }
            }
        case .sendNow(let rid):
            guard replies.all.contains(where: { $0.id == rid }) else { return (404, "That message was already sent") }
        case .stop(let id):
            guard let s = session(id) else { return (404, "That chat isn't listed on the Mac any more") }
            if s.info.isCommand == true { if s.info.openInTerminal != true { return (409, "That command has finished") } }
            else if s.info.isTerminalChat, !runner.isRunning(sessionId: id), s.info.openInTerminal != true {
                return (409, "This chat isn't running anywhere: nothing to stop")
            }
        case .takeOver(let id, _):
            guard let s = session(id) else { return (404, "That chat isn't listed on the Mac any more") }
            if case .refuse(let why) = takeOverPlan(s, text: "x") { return (409, why) }
        case .move(let id, _):
            if session(id)?.info.isTerminalChat == true { return (409, "Terminal chats can't be moved to another window") }
        case .newChat(let p, let cwd, let prompt, let trust, let target, let window, _, _):
            guard let prof = profile(p) else { return (404, "Unknown account") }
            if target == .desktop, prof.isTerminal { return (400, "Start terminal chats in a terminal on the Mac") }
            guard FileManager.default.fileExists(atPath: cwd) else { return (400, "No such folder on the Mac: \(cwd)") }
            if let issue = preflight(profileId: p, profile: prof, cwd: cwd, prompt: prompt, target: target, openWindow: window) {
                switch issue.code {
                case .noFolder, .folderMissing, .noPrompt, .promptTooLong, .noAccount: return (400, issue.message)
                default: return (409, issue.message)
                }
            }
            // In a window, claude asks about the folder itself.
            if !trust && !window && !WorkspaceTrust.isTrusted(cwd) { return (409, DesktopActions.untrustedMessage) }
        case .runCommand(let cwd, _):
            guard monitor.config.remoteRunCommand else {
                return (403, "Running commands from the iPhone is off. Turn it on in Session Watch → Settings on the Mac")
            }
            var dir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: cwd, isDirectory: &dir), dir.boolValue else {
                return (400, "No such folder on the Mac: \(cwd)")
            }
        case .retry(let item), .cancelRetry(let item):
            guard lock.withLock({ latest })?.queue.contains(where: { $0.id == item }) == true else { return (404, "Not in the retry queue") }
        case .quitApp(let id):
            guard lock.withLock({ health })?.apps.contains(where: { $0.id == id && $0.canQuit }) == true else {
                return (404, "That app isn't running any more")
            }
        case .killProcess(let pid):
            let g = KillGuard.allowsLive(pid: pid)
            if !g.ok { return (403, g.message) }
        case .cleanDisk(let t):
            if let bad = t.first(where: { !DiskCleaner.ids.contains($0) }) { return (400, "Unknown disk target \(bad)") }
        case .continueElsewhere(let id, let to, _):
            guard let s = session(id), let snap = lock.withLock({ latest }) else { return (404, "That chat isn't listed on the Mac any more") }
            if s.activity == .working || runner.isRunning(sessionId: id) { return (409, HeadlessRunner.busyMessage) }
            let targets = LimitPolicy.continueTargets(for: s, in: snap)
            if targets.isEmpty { return (409, "No other account with a terminal login is under its limit") }
            if let to, !targets.contains(where: { $0.profileId == to }) { return (409, "That account can't take the chat now") }
        case .scheduleContinue(let id, let at):
            guard let s = session(id) else { return (404, "That chat isn't listed on the Mac any more") }
            if at == nil, LimitPolicy.resetAt(s, account: lock.withLock({ latest })?.account(forProfile: s.info.profileId)) == nil {
                return (409, "The Mac doesn't know when this limit resets")
            }
        case .openOnMac(let id):
            guard session(id) != nil else { return (404, "That chat isn't listed on the Mac any more") }
        case .manageChat(let id, let action, _):
            if CommandRuns.isId(id) {
                guard CommandRuns.state(id) != nil else { return (404, "That terminal session isn't on the Mac any more") }
                break
            }
            // Unarchiving acts on a chat the list doesn't show; the manager finds it by id.
            guard let s = session(id) else {
                return action == .unarchive ? nil : (404, "That chat isn't listed on the Mac any more")
            }
            if let why = ChatActions.unsupportedReason(action, s.info) { return (409, "Can't \(action.label) this chat: \(why)") }
            if action == .archive || action == .delete, s.activity == .working || s.activity == .waiting || runner.isRunning(sessionId: id) {
                return (409, "Claude is busy in this chat. Stop it first, or try again when it's done")
            }
        case .setModel(let id, _):
            guard let s = session(id) else { return (404, "That chat isn't listed on the Mac any more") }
            if let why = modelBlocker(s.info) { return (409, why) }
        case .restartEdit(let id), .cancelEdit(let id):
            guard monitor.edits.pending.contains(where: { $0.id == id }) else { return (404, "That change isn't waiting any more") }
        default: break
        }
        return nil
    }

    func perform(_ command: BridgeCommand, device: Device, done: @escaping (JobStatus, String?) -> Void) {
        switch command {
        case .reply(let id, _), .answer(let id, _, _, _), .stop(let id): lock.withLock { touched[id] = Date() }
        default: break
        }
        if case .reply(let id, _) = command, drafts.clear(chatId: id) { draftsChanged() }   // the draft was sent
        work.async { [self] in
            let (status, reason) = run(command)
            done(status, reason)
            monitor.refreshNow()
        }
    }

    private func result(_ r: Result<String, RetryError>) -> (JobStatus, String?) {
        switch r {
        case .success(let m): return (.done, m)
        case .failure(let e): return (e.blocked ? .blocked : .failed, e.message)
        }
    }

    /// A chat can't take a reply now: Claude is working or waiting on a prompt, a background run is
    /// going, or a reply went out moments ago and the transcript hasn't caught up yet.
    private func isBusy(_ s: SessionStatus) -> Bool {
        let recent = lock.withLock { sentAt[s.id] }.map { Date().timeIntervalSince($0) < 8 } ?? false
        return s.activity == .working || s.activity == .waiting || runner.isRunning(sessionId: s.id) || recent
    }

    static let answerInTerminal = "Answer this in the terminal on the Mac"
    /// How long a pressed key or button gets to close its prompt before the terminal's screen is checked. The 10 s
    /// this used to be failed answers that closed a moment later (remote log 12-09 01:28: "still showing" at 01:28:24,
    /// the same prompt answered at 01:28:24).
    static let answerConfirmTimeout: TimeInterval = 15

    /// The prompt an answer is for, as listed now (see `PromptMatch`).
    private func matchPrompt(chatId: String, promptId: String) -> PromptMatch {
        PromptMatch.resolve(promptId: promptId, chatId: chatId, prompts: snapshot()?.prompts ?? [],
                            toolUse: { [broker] p in broker.toolUseId(promptId: p.id) ?? PromptMatch.transcriptToolUse(p.id, chatId: p.chatId) },
                            answeredToolUse: broker.toolUseId(promptId: promptId))
    }

    /// What a take-over of this chat would do.
    private func takeOverPlan(_ s: SessionStatus, text: String?) -> TakeOverPlan {
        let pid = profile(s.info.profileId).flatMap { p in
            s.info.openInTerminal == true ? TerminalInjector.entry(for: s.info, in: p.dataDir)?.pid : nil
        }
        return TakeOverPlan.decide(isTerminalChat: s.info.isTerminalChat, runningInBackground: runner.isRunning(sessionId: s.id),
                                   terminalPid: pid, text: text)
    }

    /// Ends the `claude` in the chat's terminal (its prompts go with it), then carries the chat on as a background run
    /// with `text`. Works with the Mac locked or asleep: no keys, no windows.
    private func takeOver(_ id: String, text: String?) -> (JobStatus, String?) {
        guard let s = session(id), let p = profile(s.info.profileId) else { return (.failed, "Chat not found") }
        let plan = takeOverPlan(s, text: text)
        guard case .endThenRun(let pid, let body) = plan else {
            if case .refuse(let why) = plan { return (.failed, why) }
            return (.failed, "Can't take this chat over")
        }
        if let pid {
            kill(pid, SIGTERM)
            var gone = false
            for _ in 0..<40 { if kill(pid, 0) != 0 { gone = true; break }; Thread.sleep(forTimeInterval: 0.1) }
            if !gone { kill(pid, SIGKILL); Thread.sleep(forTimeInterval: 0.5) }
            if kill(pid, 0) == 0 { return (.failed, "claude in the Mac's terminal didn't end (pid \(pid)). Try again") }
            // Its prompts went with it: their transcript copies stay hidden.
            broker.tombstone(chatId: s.id, toolUseId: nil)
            for hp in broker.prompts where hp.chatId == s.id { broker.release(id: hp.id) }
        }
        guard let body else { monitor.refreshNow(); return (.done, "Ended claude in the terminal. The chat is kept") }
        var info = s.info
        info.openInTerminal = false
        switch runner.reply(body, session: info, profile: p, activity: .idle) {
        case .success:
            lock.withLock { touched[id] = Date() }
            monitor.refreshNow()
            return (.done, pid == nil ? "Continuing in the background" : "Ended claude in the terminal; continuing in the background")
        case .failure(let e):
            return (.failed, (pid == nil ? "" : "Ended claude in the terminal, but ") + "couldn't start the background run: " + e.message)
        }
    }

    /// Waits until a Monitor snapshot taken after now no longer has the prompt (true), or `timeout` passes.
    /// Event-driven: wakes on each new snapshot instead of sleeping in fixed steps.
    private func confirmGone(promptId: String, timeout: TimeInterval) -> Bool {
        let pressedAt = Date()
        let deadline = pressedAt.addingTimeInterval(timeout)
        var nudge = pressedAt.addingTimeInterval(1)
        monitor.refreshNow()
        snapshotArrived.lock()
        defer { snapshotArrived.unlock() }
        while true {
            if let s = lock.withLock({ latest }), s.at > pressedAt, !s.prompts.contains(where: { $0.id == promptId }) {
                return true
            }
            let now = Date()
            if now >= deadline { return false }
            if now >= nudge {
                monitor.refreshNow()
                nudge = now.addingTimeInterval(1)
            }
            let seen = snapshotCount
            while snapshotCount == seen, snapshotArrived.wait(until: min(deadline, nudge)) {}
        }
    }

    /// Sends a reply now: in the background with the account's CLI token, else typed into the desktop window.
    /// Terminal chats always go in the background, as whoever the `claude` CLI is signed into.
    private func send(_ text: String, to s: SessionStatus) -> (JobStatus, String?) {
        guard let p = profile(s.info.profileId) else { return (.failed, "Chat not found") }
        lock.withLock { sentAt[s.id] = Date() }
        if s.info.openInTerminal == true {   // a live terminal owns the chat: type into it, never a second writer
            if s.activity == .waiting { return (.failed, TerminalInjector.waitingMessage) }
            if case .failure(let e)? = typeModel(s, profile: p) { return (.failed, e.message) }   // the message goes to the picked model
            return result(TerminalInjector().send(text, session: s.info, dataDir: p.dataDir))
        }
        if !s.info.isTerminalChat, !TokenStore.has(p.id) || TokenStore.get(p.id) == nil {
            return result(UIRetry.type(message: text, session: s.info, profile: p).map { _ in "Typed into the \(p.name) window" })
        }
        return result(runner.reply(text, session: s.info, profile: p, activity: s.activity)
            .map { "Sent in the background (pid \($0))" })
    }

    /// Types a model picked on the phone into the chat's open terminal; nil when none waits. One that fails isn't tried
    /// again, so it can't hold back later messages.
    private func typeModel(_ s: SessionStatus, profile p: Profile) -> Result<String, RetryError>? {
        modelTyping.lock()
        defer { modelTyping.unlock() }
        guard let e = monitor.chatModels.entry(s.id), e.toType else { return nil }
        guard let cli = s.info.cliSessionId, let url = monitor.sync({ $0.transcriptURL(cliSessionId: cli) }) else {
            monitor.chatModels.remove(s.id)
            return .failure(TerminalModelSwitch.noTranscript)
        }
        let r = TerminalModelSwitch(settings: p.dataDir.appendingPathComponent("settings.json"), transcript: url) {
            TerminalInjector().send($0, session: s.info, dataDir: p.dataDir)
        }.run(e.choice)
        if case .success = r { monitor.chatModels.typed(s.id, e) } else { monitor.chatModels.remove(s.id) }
        return r
    }

    /// Switches chats whose model was picked while Claude was working, once they're idle.
    private func drainModels(_ snap: Snapshot) {
        for id in monitor.chatModels.toType {
            guard let s = snap.sessions.first(where: { $0.id == id }), s.info.openInTerminal == true, !isBusy(s),
                  !replies.has(chatId: id) else { continue }   // a queued message switches first by itself
            guard lock.withLock({ draining.insert(id).inserted }) else { continue }
            work.async { [self] in
                defer { lock.withLock { _ = draining.remove(id) } }
                guard let fresh = session(id), fresh.info.openInTerminal == true, !isBusy(fresh), let p = profile(fresh.info.profileId) else { return }
                _ = typeModel(fresh, profile: p)
                monitor.refreshNow()
            }
        }
    }

    private func setModel(_ id: String, _ choice: ModelChoice) -> (JobStatus, String?) {
        guard let s = session(id), let p = profile(s.info.profileId) else { return (.failed, "Chat not found") }
        let open = s.info.openInTerminal == true
        monitor.chatModels.set(choice, for: id, toType: open)
        defer { monitor.refreshNow() }
        guard open else { return (.done, "\(choice.label) from your next message") }
        if isBusy(s) { return (.done, "\(choice.label) once Claude finishes this turn") }
        return typeModel(s, profile: p).map(result) ?? (.done, "Switched to \(choice.label)")
    }

    /// Why the chat's model can't be changed from the phone; nil when it can.
    private func modelBlocker(_ info: SessionInfo) -> String? {
        if info.isCommand == true { return "A terminal session has no model" }
        if !info.isTerminalChat, !TokenStore.has(info.profileId) { return "This chat runs in the Claude window. Change its model there" }
        return nil
    }

    /// Stops whatever the chat is doing so a queued reply can go now.
    private func interrupt(_ s: SessionStatus, profile p: Profile) -> Result<String, RetryError> {
        if runner.stop(sessionId: s.id) { return .success("Interrupted the background run") }
        if s.info.isTerminalChat {
            guard s.info.openInTerminal == true else { return .failure(TerminalInjector.stopInTerminal) }
            return TerminalInjector().interrupt(session: s.info, dataDir: p.dataDir)
        }
        return DesktopActions.stop(session: s.info, profile: p)
    }

    /// Sends queued replies for chats that have gone idle, all of a chat's queued replies as one message.
    private func drainReplies(_ snap: Snapshot) {
        for id in replies.waitingChats {
            guard let s = snap.sessions.first(where: { $0.id == id }), !isBusy(s) else { continue }
            guard lock.withLock({ draining.insert(id).inserted }) else { continue }
            work.async { [self] in
                defer { lock.withLock { _ = draining.remove(id) } }
                guard let fresh = session(id), !isBusy(fresh) else { return }
                let batch = replies.take(chatId: id)
                guard !batch.isEmpty else { return }
                let (status, reason) = send(ReplyQueue.combined(batch), to: fresh)
                if status != .done { replies.fail(batch, error: reason ?? "Couldn't send it") }
                republish()
                monitor.refreshNow()
            }
        }
    }

    /// Runs one command on the remote-actions queue (may block for seconds).
    private func run(_ command: BridgeCommand) -> (JobStatus, String?) {
        switch command {
        case .reply(let id, let text):
            guard let s = session(id) else { return (.failed, "Chat not found") }
            // A running command takes input whenever it's sent: it's what the command is waiting for.
            if s.info.isCommand == true { return result(CommandRuns.type(text, id: id)) }
            if isBusy(s) || replies.has(chatId: id) {   // behind earlier queued replies too, so order holds
                replies.add(chatId: id, text: text)
                republish()
                return (.done, "Queued. It's sent when Claude finishes this turn.")
            }
            return send(text, to: s)

        case .sendNow(let rid):
            guard let r = replies.all.first(where: { $0.id == rid }) else { return (.failed, "That message was already sent") }
            guard let s = session(r.chatId), let p = profile(s.info.profileId) else { return (.failed, "Chat not found") }
            if r.error != nil { replies.retry(id: rid) }
            // Interrupt the turn; the drain sends the queue as soon as the chat reads idle.
            if !isBusy(s) { monitor.refreshNow(); return (.done, "Sending") }
            switch interrupt(s, profile: p) {
            case .success(let how): republish(); monitor.refreshNow(); return (.done, how)
            case .failure(let e): return (.failed, e.message)
            }

        case .cancelReply(let rid):
            guard replies.remove(id: rid) else { return (.failed, "That message was already sent") }
            republish()
            return (.done, nil)

        case .answer(let chatId, let asked, let decision, let answers):
            let prompt: PendingPrompt
            switch matchPrompt(chatId: chatId, promptId: asked) {
            case .found(let p): prompt = p
            case .alreadyAnswered: return (.done, DeliveryIssue.alreadyAnswered.reason)
            case .changed: return (.failed, DeliveryIssue.promptChanged.reason)
            }
            let promptId = prompt.id
            if prompt.source == .headless {
                switch broker.answer(id: promptId, decision: decision, answers: answers) {
                case .success: return (.done, nil)
                case .failure(.gone): return (.done, DeliveryIssue.alreadyAnswered.reason)
                case .failure(let e): return (.failed, e.message)
                }
            }
            guard prompt.isAnswerable else {
                return (.failed, prompt.viewOnlyReason ?? (prompt.kind == .question ? "Answer this question on the Mac" : Self.answerInTerminal))
            }
            guard let s = session(chatId), let p = profile(s.info.profileId) else { return (.failed, "Chat not found") }
            if prompt.kind == .question, !prompt.isPlan, decision != .deny, answers?.isEmpty != false {
                return (.failed, "Pick an answer first")
            }
            let r: Result<String, RetryError>
            switch AnswerRoute.decide(prompt: prompt, terminal: s.info.isTerminalChat, openInTerminal: s.info.openInTerminal == true,
                                      decision: decision, answers: answers) {
            case .broker: return (.failed, "Prompt no longer pending")   // headless: handled above
            case .refuse(let why): return (.failed, why)
            case .terminalKey(let key): r = TerminalInjector().press(key, session: s.info, dataDir: p.dataDir)
            case .desktopQuestion: r = DesktopActions.answerQuestions(answers ?? [:], questions: prompt.questions ?? [], session: s.info, profile: p)
            case .desktopButton: r = DesktopActions.answer(decision: decision, session: s.info, profile: p)
            }
            let pressed: String
            switch r {
            case .success(let m): pressed = m
            case .failure(let e):
                // A failed click in the Claude window on a locked or sleeping Mac: say that, not the AX detail alone.
                if !s.info.isTerminalChat, MacScreen.probe().blocksKeys, DeliveryIssue(reason: e.message) == nil {
                    return (.failed, DeliveryIssue.desktopUnreachable.reason(detail: e.message))
                }
                return result(r)
            }
            // Pressed: done as soon as a poll after the press no longer finds the prompt. The tool_result Claude
            // writes triggers that poll through file events (typically 100–400 ms); a refresh every second backs it up.
            if confirmGone(promptId: promptId, timeout: Self.answerConfirmTimeout) { return (.done, nil) }
            // Still listed: a terminal whose screen no longer shows the dialog took the key. The transcript keeps the
            // tool call open until the tool ends (a long build), which used to fail here as "still showing".
            let onScreen = s.info.isTerminalChat ? TerminalInjector().promptShowing(session: s.info, dataDir: p.dataDir) : nil
            switch AnswerVerdict.decide(listed: true, onScreen: onScreen, terminal: s.info.isTerminalChat,
                                        viaSystemEvents: TerminalInjector.pressedThroughSystemEvents(pressed), screen: MacScreen.probe()) {
            case .closed:
                broker.tombstone(chatId: s.id, toolUseId: PromptMatch.transcriptToolUse(promptId, chatId: s.id))
                republish()
                return (.done, pressed + ". The prompt closed; the tool is running")
            case .open(let issue):
                return (.failed, issue.reason)
            }

        case .stop(let id):
            if runner.stop(sessionId: id) { return (.done, "Stopped the background run") }
            if CommandRuns.isId(id) { return result(CommandRuns.interrupt(id: id)) }
            guard let s = session(id), let p = profile(s.info.profileId) else { return (.failed, "Chat not found") }
            if s.info.isTerminalChat {
                guard s.info.openInTerminal == true else { return (.failed, "This chat isn't running anywhere: nothing to stop") }
                switch TerminalInjector().interrupt(session: s.info, dataDir: p.dataDir) {
                case .success(let m): return (.done, m)
                case .failure(let e): return (.failed, DeliveryIssue.stopFailed.reason(detail: e.message))
                }
            }
            return result(DesktopActions.stop(session: s.info, profile: p))

        case .takeOver(let id, let text):
            return takeOver(id, text: text)

        case .newChat(let pid, let cwd, let prompt, let trust, let target, let window, let files, let model):
            guard let p = profile(pid), target == .terminal || !p.isTerminal else { return (.failed, "Unknown account") }
            // Attachments sit outside the chat's folder: terminal runs may read their folders without asking. The
            // desktop window has no such switch; Claude asks there, and the phone can answer.
            let addDirs = Array(Set(files.map { URL(fileURLWithPath: $0).deletingLastPathComponent().path })).sorted()
            if target == .terminal, window {
                let r = newChatWindow(profile: p, cwd: cwd, prompt: prompt, addDirs: addDirs, model: model)
                monitor.refreshNow()
                return r
            }
            if target == .terminal {
                // The account's own terminal login when it has one, else its desktop token.
                let run = terminalProfile(for: p) ?? p
                if !trust && !WorkspaceTrust.isTrusted(cwd) { return (.failed, DesktopActions.untrustedMessage) }
                switch runner.start(prompt: prompt, cwd: cwd, profile: run, addDirs: addDirs, model: model) {
                case .success(let sid):
                    if let model { monitor.chatModels.set(model, for: sid, toType: false) }   // its later messages too
                    monitor.refreshNow(); return (.done, "Started in a background terminal run (\(run.name))")
                case .failure(let e): return (.failed, e.message)
                }
            }
            let r = DesktopActions.newChat(profile: p, cwd: cwd, prompt: prompt, allowTrust: trust)
            monitor.refreshNow()
            return result(r)

        case .retry(let itemId):
            guard lock.withLock({ latest })?.queue.contains(where: { $0.id == itemId }) == true else { return (.failed, "Not in the queue") }
            monitor.perform { $0.engine.request(.item(itemId)); $0.refreshNow() }
            return (.done, "Sending continue now")

        case .cancelRetry(let itemId):
            monitor.perform { $0.engine.request(.dismiss(itemId)); $0.refreshNow() }
            return (.done, nil)

        case .setMode(let pid, let mode):
            monitor.setRetryMode(mode, for: pid)
            return (.done, nil)

        case .move(let sid, let toId):
            guard let snap = lock.withLock({ latest }), let s = session(sid) else { return (.failed, "Chat not found") }
            if s.info.isTerminalChat { return (.failed, "Terminal chats can't be moved to another window") }
            if s.activity == .working || s.activity == .waiting { return (.failed, "Can't move a chat while it's working or waiting on you") }
            let parts = s.info.folder.split(separator: "/").map(String.init)
            guard parts.count == 2, let to = snap.locations.first(where: { $0.id == toId }) else { return (.failed, "Unknown destination") }
            let fromId = s.info.profileId + "/" + parts[0] + "/" + parts[1]
            let from = snap.locations.first { $0.id == fromId }
                ?? ChatLocation(profileId: s.info.profileId, accountUuid: parts[0], orgUuid: parts[1])
            guard monitor.requestMove(sessionId: sid, title: s.info.title, from: from, to: to) != nil else {
                return (.failed, "This chat already has a move pending")
            }
            return (.done, "Queued. Restart the windows to finish the move.")

        case .undoMove(let id):
            return monitor.undoMove(id) != nil ? (.done, "Undo queued. Restart the windows to finish.") : (.failed, "Can't undo that move")

        case .cancelMove(let id):
            monitor.cancelMove(id)
            return (.done, nil)

        case .restartMoves:
            let ids = Set((lock.withLock { latest }?.moves ?? []).filter { $0.status == .pending }.map(\.id))
            let (stuck, finished, _) = monitor.restartAndRunMoves(only: ids)
            if !stuck.isEmpty { return (.failed, "Couldn't quit: " + stuck.map(\.name).joined(separator: ", ")) }
            return (.done, "\(finished.filter { $0.status == .done }.count) moved")

        case .quitApp(let id): return system(.quitApp(id))
        case .killProcess(let pid): return system(.kill(pid))
        case .closeIdleClaude: return system(.closeIdleClaude)
        case .cleanDisk(let t):
            defer { systemWatch?.refreshCleanable() }
            return system(.clean(t))
        case .setAutoAct(let on):
            monitor.updateConfig({ $0.system.auto.enabled = on }, done: nil)
            return (.done, on ? "Auto-act on" : "Auto-act off")
        case .setAccountHidden(let key, let hidden):
            monitor.updateConfig({ $0.setAccount(key, hidden: hidden) }, done: nil)
            return (.done, hidden ? "Account hidden" : "Account shown again")

        case .continueElsewhere(let id, let to, let text):
            return continueElsewhere(id, to: to, text: text)

        case .scheduleContinue(let id, let at):
            guard let s = session(id) else { return (.failed, "Chat not found") }
            let account = lock.withLock { latest }?.account(forProfile: s.info.profileId)
            guard let reset = at ?? LimitPolicy.resetAt(s, account: account) else { return (.failed, "The Mac doesn't know when this limit resets") }
            let fire = at ?? reset.addingTimeInterval(LimitPolicy.resetGrace)
            schedule.set(ScheduledContinue(chatId: id, profileId: s.info.profileId, title: s.info.title, fireAt: max(fire, Date())))
            scheduleChanged()
            return (.done, "Continues at " + Fmt.time(fire))

        case .cancelScheduledContinue(let id):
            guard schedule.cancel(chatId: id) else { return (.failed, "Nothing was scheduled for this chat") }
            scheduleChanged()
            return (.done, nil)

        case .openOnMac(let id):
            return openOnMac(id)

        case .runCommand(let cwd, let command):
            // Checked again here: the setting may have been turned off since the check.
            guard monitor.config.remoteRunCommand else { return (.failed, "Running commands from the iPhone is off on the Mac") }
            // A shell under `script`: it lists as a chat that shows its output and takes the next commands.
            let prepared: (run: CommandRuns.Run, line: String)
            do { prepared = try CommandRuns.prepare(command: command, cwd: cwd) } catch {
                return (.failed, "Couldn't set up the run: \(error.localizedDescription)")
            }
            let r = TerminalLaunch.open(prepared.line, in: TerminalLaunch.app(for: monitor.config.terminalApp))
            monitor.refreshNow()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [weak self] in self?.monitor.refreshNow() }
            return result(r.map { _ in "Opened a terminal session. It's in your chats" })

        case .manageChat(let id, let action, let title):
            // A `claude` open in a terminal: end its process, keep the chat.
            if action == .end, !CommandRuns.isId(id) { return takeOver(id, text: nil) }
            let o = chats.perform(action, chatId: id, chat: session(id)?.info, title: title)
            monitor.refreshNow()
            return (o.ok ? .done : .failed, o.message)

        case .setBuddy(let style):
            guard let s = BuddyStyle(rawValue: style) else { return (.failed, "Unknown character") }
            DispatchQueue.main.async { BuddyPrefs.shared.style = s }
            return (.done, nil)

        case .setModel(let id, let choice):
            return setModel(id, choice)

        case .restartEdit(let id):
            guard let e = monitor.edits.pending.first(where: { $0.id == id }) else { return (.failed, "That change isn't waiting any more") }
            let (stuck, finished, waiting) = monitor.restartAndRunEdits(only: [id])
            if !stuck.isEmpty {
                return (.failed, "Couldn't quit \(stuck.map(\.name).joined(separator: ", ")) (a dialog may be open in it). "
                        + "The change still waits: it's done when that window closes")
            }
            if let f = finished.first(where: { $0.id == id }) { return (f.status == .done ? .done : .failed, f.outcome) }
            if !waiting.isEmpty { return (.failed, "\(e.profileName) restarted but the change is still waiting. Try again") }
            return (.done, "Restarted \(e.profileName)")

        case .cancelEdit(let id):
            guard let e = monitor.cancelEdit(id) else { return (.failed, "That change isn't waiting any more") }
            return (.done, "Cancelled: “\(e.title)” stays as it is")
        }
    }

    // MARK: Limit actions

    /// Copies a limited chat into another account's terminal config dir under a new id and continues it there in
    /// the background. The original stays as it was; its retry item and scheduled continue are dropped so the two
    /// copies don't both go on.
    private func continueElsewhere(_ id: String, to: String?, text: String) -> (JobStatus, String?) {
        guard let snap = lock.withLock({ latest }), let s = session(id) else { return (.failed, "Chat not found") }
        if s.activity == .working || runner.isRunning(sessionId: id) { return (.failed, HeadlessRunner.busyMessage) }
        let targets = LimitPolicy.continueTargets(for: s, in: snap)
        guard let target = to.map({ t in targets.first { $0.profileId == t } }) ?? targets.first else {
            return (.failed, "No other account with a terminal login is under its limit")
        }
        guard let p = profile(target.profileId), p.isTerminal else { return (.failed, "That account's terminal login wasn't found") }
        guard let cli = s.info.cliSessionId, let src = monitor.sync({ $0.transcriptURL(cliSessionId: cli) }) else {
            return (.failed, "The chat's transcript wasn't found on the Mac")
        }
        let copy: TranscriptCopier.Copy
        switch TranscriptCopier.copy(source: src, oldSessionId: cli, toConfigDir: p.dataDir) {
        case .success(let c): copy = c
        case .failure(let e): return (.failed, e.message)
        }
        var info = SessionInfo(id: copy.newSessionId, cliSessionId: copy.newSessionId, priorCliSessionIds: [], profileId: p.id,
                               accountUuid: "", title: s.info.title, cwd: s.info.cwd, model: s.info.model,
                               permissionMode: s.info.permissionMode, lastActivityAt: Date(), isArchived: false,
                               desktopError: nil, desktopErrorAt: nil, hasPendingPermission: false)
        info.isTerminal = true
        info.modelChoice = s.info.modelChoice
        if let c = s.info.modelChoice { monitor.chatModels.set(c, for: info.id, toType: false) }
        switch runner.reply(text, session: info, profile: p, activity: .idle) {
        case .success:
            lock.withLock { touched[copy.newSessionId] = Date() }
            if schedule.cancel(chatId: id) { scheduleChanged() }
            for it in snap.queue where it.sessionId == id && it.isActive { monitor.perform { $0.engine.request(.dismiss(it.id)) } }
            monitor.refreshNow()
            return (.done, "Continuing as \(target.accountName) (\(p.name))")
        case .failure(let e):
            try? FileManager.default.removeItem(at: copy.target)
            return (.failed, e.message)
        }
    }

    /// Fronts the chat where it runs: its live terminal tab, a new Terminal window resuming it, or its Claude window.
    private func openOnMac(_ id: String) -> (JobStatus, String?) {
        if CommandRuns.isId(id) {
            guard let tty = CommandRuns.state(id)?.tty, BuddyOpen.focus(tty: tty) else {
                return (.failed, "Its terminal window isn't open any more")
            }
            return (.done, "Brought its terminal to the front")
        }
        guard let s = session(id), let p = profile(s.info.profileId) else { return (.failed, "Chat not found") }
        guard s.info.isTerminalChat else {
            DesktopLink.reveal(sessionId: s.id, profile: p)
            return (.done, "Opened in the \(p.name) window")
        }
        let ids = Set([s.id] + (s.info.cliSessionId.map { [$0] } ?? []))
        if s.info.openInTerminal == true, BuddyOpen.focusTerminal(sessionIds: ids, dataDir: p.dataDir) {
            return (.done, "Brought its terminal to the front")
        }
        if runner.isRunning(sessionId: id) { return (.failed, "It's running in the background now; open it when it finishes") }
        guard let cli = s.info.cliSessionId else { return (.failed, "This chat has no CLI session to resume") }
        guard let bin = CLIRetry.binary(for: p) else { return (.failed, "claude CLI not found") }
        // The default dir runs with no CLAUDE_CONFIG_DIR, like HeadlessRunner does.
        let dir = p.id == Profile.terminalId ? nil : CLIConfigDir(dir: p.dataDir, isDefault: false).env
        return result(TerminalLaunch.open(TerminalLaunch.command(binary: bin, cliSessionId: cli, cwd: s.info.cwd, configDir: dir,
                                                                  model: s.info.modelChoice)))
    }

    /// Sends due scheduled continues, holds back those whose account is still limited, drops those that moved on.
    private func fireScheduled(_ snap: Snapshot) {
        let due = schedule.takeDue(now: Date())
        guard !due.isEmpty else { return }
        for c in due {
            let s = snap.sessions.first { $0.id == c.chatId }
            let account = s.flatMap { snap.account(forProfile: $0.info.profileId) }
            switch ContinueSchedule.decide(c, session: s, account: account, now: Date()) {
            case .drop: continue
            case .postpone(let at): schedule.postpone(c, to: at, note: "Waiting for the limit to reset")
            case .send:
                guard let s else { continue }
                lock.withLock { touched[c.chatId] = Date() }
                work.async { [self] in
                    let (status, reason) = isBusy(s) ? (.done, nil) : send(c.text, to: s)
                    if status != .done {
                        let title = accountName(snap, s.info.profileId) + " · " + s.info.title
                        push(PushNote(category: PushCategory.chat, title: title,
                                      body: "Couldn't continue at reset: " + (reason ?? "unknown error"), threadId: s.id,
                                      collapseId: "chat-" + s.id, userInfo: ["chatId": s.id, "profileId": s.info.profileId]), .failed)
                    }
                    monitor.refreshNow()
                }
            }
        }
        scheduleChanged()
    }

    private func scheduleChanged() {
        republish()
        let all = schedule.all
        DispatchQueue.main.async { [weak self] in self?.onSchedule?(all) }
    }

    /// Runs a command from the Mac's own UI: same checks and work as the phone's, logged as "mac".
    func runFromMac(_ command: BridgeCommand, done: @escaping (JobStatus, String?) -> Void) {
        if let (_, message) = check(command) { done(.failed, message); return }
        work.async { [self] in
            let (status, reason) = run(command)
            server.audit.append(device: "mac", command: command.name, target: command.target, result: status.rawValue, reason: reason)
            done(status, reason)
            monitor.refreshNow()
        }
    }

    private func system(_ a: SystemAction) -> (JobStatus, String?) {
        let r = SystemActions.run(a, snapshot: lock.withLock { latest }, apps: lock.withLock { health }?.apps ?? [])
        return (r.ok ? .done : .failed, r.message)
    }

    // MARK: Push

    /// To every paired phone, whatever its notification settings.
    func sendTestPush() {
        for d in server.devices.all {
            pusher.send(PushNote(category: "TEST", title: "Session Watch", body: "Notifications work. This came from \(server.macName)."), to: d)
        }
    }

    private func push(_ note: PushNote, _ event: NotifyEvent) {
        guard pusher.isConfigured else { return }
        for d in server.devices.all where d.wants(event) { pusher.send(note, to: d) }
    }

    /// Keeps each phone's Lock Screen Live Activity in step with the accounts' limits.
    private func driveLiveActivities(_ s: Snapshot) {
        guard pusher.isConfigured else { return }
        let limits = LiveLimits(s)
        for d in server.devices.all where d.pushKey != nil && (d.liveActivity != nil || d.activityToken != nil) {
            for (token, push) in liveActivities.plan(for: d, limits, macName: server.macName) {
                let id = d.id, isStart = push.event == .start
                pusher.send(push, token: token, to: d, gone: { [weak self] in
                    self?.liveActivities.forget(id)
                    self?.server.devices.update(id) { isStart ? ($0.activityStartToken = nil) : ($0.activityToken = nil) }
                }, done: { [weak self] status in
                    // Never left the Mac (network not up yet, e.g. just after waking): try again on the next snapshot.
                    if status == 0, push.event == .update { self?.liveActivities.forget(id) }
                    if status == 200, isStart { self?.server.devices.update(id) { if $0.activityToken == nil { $0.activityStartSentAt = Date() } } }
                })
                // An ended activity's token is dead; the phone sends the new one once the fresh activity starts.
                if push.event == .end {
                    liveActivities.forget(id)
                    server.devices.update(id) { $0.activityToken = nil; $0.activityStartedAt = nil }
                }
            }
        }
    }

    /// The Mac is going to sleep or quitting: tells each running Live Activity it is offline now, rather than leaving
    /// it to go stale minutes later. Waits up to `wait` for Apple to take the pushes (call it off the bridge's queues;
    /// the URLSession answers on its own). Nothing more goes out until `macWoke`.
    func macGoingOffline(_ reason: String, wait: TimeInterval = 2) {
        guard pusher.isConfigured, let snap = lock.withLock({ latest }).map(merge) else { return }
        let devices = server.devices.all
        let sends = liveActivities.goingOffline(devices, LiveLimits(snap), reason: reason, macName: server.macName)
        guard !sends.isEmpty else { return }
        let group = DispatchGroup()
        for (id, token, push) in sends {
            guard let d = devices.first(where: { $0.id == id }) else { continue }
            group.enter()
            pusher.send(push, token: token, to: d, gone: { [weak self] in
                self?.server.devices.update(id) { $0.activityToken = nil }
            }, done: { _ in group.leave() })
        }
        _ = group.wait(timeout: .now() + wait)
    }

    /// Back from sleep: the next snapshot goes to every Live Activity at once, without waiting for a change.
    func macWoke() {
        liveActivities.resume()
        guard let s = lock.withLock({ latest }) else { return }
        // Give the network a moment; a push that still can't leave is retried on the following snapshot.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self else { return }
            self.driveLiveActivities(self.merge(self.lock.withLock { self.latest } ?? s))
        }
    }

    private func accountName(_ s: Snapshot, _ profileId: String) -> String {
        s.account(forProfile: profileId)?.profile.name ?? profileId
    }

    private func notifyTransitions(_ s: Snapshot) {
        var newPrompts: [PendingPrompt] = []
        var gonePrompts: [String] = []
        var notices: [ChatNoticeLedger.Notice] = []
        var used = Set<String>()
        lock.withLock {
            (newPrompts, gonePrompts) = promptPushes.update(s.prompts)
            touched = touched.filter { Date().timeIntervalSince($0.value) < 86400 }
            used = Set(touched.keys)
            notices = chatNotices.update(s, used: used)
        }
        if lock.withLock({ let f = firstSnapshot; firstSnapshot = false; return f }) { return }

        if !newPrompts.isEmpty, pusher.isConfigured {
            // Each push carries the prompt and the live seq that added it (wire protocol 5).
            let notes = newPrompts.map { ($0, accountName(s, $0.profileId)) }
            server.liveMark { [weak self] epoch, seq in
                for (p, account) in notes { self?.push(.prompt(p, account: account, live: (epoch, seq)), .prompt) }
            }
        }
        // Answered here, on the Mac or on another phone: take its notification off the Lock Screen.
        if !gonePrompts.isEmpty, pusher.isConfigured {
            for d in server.devices.all where d.wants(.prompt) { pusher.sendClear(promptIds: gonePrompts, to: d) }
        }
        guard !notices.isEmpty, pusher.isConfigured else { return }
        let atMac = Self.someoneIsAtTheMac
        for n in notices {
            let c = n.session
            let devices = server.devices.all.filter { $0.wants(n, used: used.contains(c.id), atMac: atMac) }
            guard !devices.isEmpty else { continue }
            let title = accountName(s, c.info.profileId) + " · " + c.info.title
            DispatchQueue.global(qos: .utility).async { [weak self] in   // reads the end of the transcript
                guard let self else { return }
                let note = PushNote(category: PushCategory.chat, title: title, body: noticeBody(n), threadId: c.id,
                                    collapseId: "chat-" + c.id, userInfo: ["chatId": c.id, "profileId": c.info.profileId])
                for d in devices { pusher.send(note, to: d) }
            }
        }
    }

    private func noticeBody(_ n: ChatNoticeLedger.Notice) -> String {
        let c = n.session
        if n.event == .failed { return c.tail.lastRateLimit?.text ?? c.info.desktopError ?? "The chat stopped with an error." }
        if c.info.isShell == true { return "The terminal session ended." }
        if c.info.isCommand == true { return "The command finished." }
        let last = messages(chatId: c.id, cursor: nil, limit: 4)?.messages.last { $0.kind == .assistant || $0.kind == .user }
        return last.flatMap { $0.kind == .assistant ? PushNote.preview($0.text) : nil } ?? "Claude finished its turn."
    }

    /// The display is on and the keyboard or mouse was used in the last 2 minutes.
    private static var someoneIsAtTheMac: Bool {
        guard CGDisplayIsAsleep(CGMainDisplayID()) == 0, let any = CGEventType(rawValue: ~0) else { return false }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any) < 120
    }

    /// Account-level events the Mac already notifies about, forwarded to the phone.
    func event(_ e: WatchEvent) {
        let note: PushNote?
        switch e {
        case .accountFree(let p):
            note = PushNote(category: PushCategory.account, title: "\(p.name) is free", body: "Nothing running. Ready for the next task.",
                            collapseId: "acct-" + p.id, userInfo: ["profileId": p.id])
        case .limitReset(let p):
            note = PushNote(category: PushCategory.account, title: "\(p.name) limit reset", body: "The account can be used again.",
                            collapseId: "acct-" + p.id, userInfo: ["profileId": p.id])
        case .capSoon(let p, let k, let at):
            note = PushNote(category: PushCategory.account, title: "\(p.name) nearing its \(k == .weekly ? "weekly" : "5-hour") limit",
                            body: "At this pace it hits the cap in ~\(Fmt.duration(at.timeIntervalSinceNow)).",
                            collapseId: "acct-" + p.id, userInfo: ["profileId": p.id])
        case .edited(let e) where e.status == .failed:
            // A queued change that ran on its own (its window closed) and failed: the phone isn't watching for it.
            push(PushNote(category: PushCategory.chat, title: "Couldn't \(e.action.label) “\(e.title)”", body: e.note ?? "unknown error",
                          threadId: e.sessionId, collapseId: "edit-" + e.id, userInfo: ["chatId": e.sessionId, "profileId": e.profileId]),
                 .failed)
            note = nil
        default: note = nil
        }
        if let note { push(note, .account) }
    }

    // MARK: Devices, pairing, keep-awake

    private func devicesChanged() {
        evaluateKeepAwake()
        DispatchQueue.main.async { self.onChange?() }
    }

    /// The QR payload for a fresh pairing code (hosts: MagicDNS name, then tailnet IPs, then loopback).
    func openPairing() -> PairingPayload {
        let code = server.pairing.open()
        var hosts: [String] = []
        if let name = TailscaleAddresses.magicDNSName() { hosts.append(name) }
        hosts += TailscaleAddresses.current()
        hosts.append("127.0.0.1")
        return PairingPayload(macName: server.macName, hosts: hosts, port: Int(server.port), code: code, relay: relay?.info,
                              macId: server.macId)
    }

    /// On every snapshot (and when devices change); the assertion itself only changes when the answer does.
    private func evaluateKeepAwake(_ snap: Snapshot? = nil) {
        let cfg = monitor.config
        let onAC = (IOPSGetProvidingPowerSourceType(nil)?.takeUnretainedValue() as String?) == kIOPMACPowerKey
        let reason = KeepAwake.reason(cfg, paired: !server.devices.all.isEmpty, onAC: onAC, snapshot: snap ?? snapshot())
        setKeepAwake(reason != nil)
    }

    private func setKeepAwake(_ on: Bool) {
        lock.withLock {
            if on, sleepAssertion == 0 {
                IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                            IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                            "Session Watch: keep this Mac reachable from the paired iPhone while Claude works" as CFString, &sleepAssertion)
            } else if !on, sleepAssertion != 0 {
                IOPMAssertionRelease(sleepAssertion)
                sleepAssertion = 0
            }
        }
    }
}
