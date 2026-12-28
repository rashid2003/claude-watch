import Foundation

public enum WatchEvent: Sendable {
    case accountFree(Profile)
    case limitReset(Profile)
    case capSoon(Profile, LimitKind, Date)
    case limited(Profile, LimitKind?, Date?)
    case retry(RetryItem, String)   // item, human-readable message
    case moved(PendingMove)
    /// A desktop chat's waiting rename / archive / delete ran (its window closed), done or failed.
    case edited(ChatEdit)
}

/// Weighted-token time series for one account, with O(log n) range sums.
struct AccountTokens {
    private var keys: [Int] = []
    private var prefix: [Double] = [0]

    init(_ buckets: [TokenBuckets]) {
        var merged: [Int: Double] = [:]
        for b in buckets { for (k, v) in b.b { merged[k, default: 0] += v.weighted } }
        keys = merged.keys.sorted()
        prefix.reserveCapacity(keys.count + 1)
        for k in keys { prefix.append(prefix.last! + merged[k]!) }
    }

    private func lowerBound(_ k: Int) -> Int {
        var lo = 0, hi = keys.count
        while lo < hi { let m = (lo + hi) / 2; if keys[m] < k { lo = m + 1 } else { hi = m } }
        return lo
    }

    func sum(_ from: Date, _ to: Date) -> Double {
        guard to > from else { return 0 }
        let a = lowerBound(Int(from.timeIntervalSince1970 / TokenBuckets.width))
        let b = lowerBound(Int(to.timeIntervalSince1970 / TokenBuckets.width) + 1)
        return prefix[b] - prefix[a]
    }
}

public final class Monitor {
    /// Read from any thread (the bridge checks it per connection); written on the monitor queue.
    public private(set) var config: Config {
        get { configLock.withLock { _config } }
        set { configLock.withLock { _config = newValue } }
    }
    private var _config: Config
    private let configLock = NSLock()
    public private(set) var snapshot: Snapshot?
    public var onSnapshot: ((Snapshot) -> Void)?
    public var onEvent: ((WatchEvent) -> Void)?
    public let engine: RetryEngine

    private let queue = DispatchQueue(label: "claude-watch.monitor", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var profiles: [Profile] = []
    private var profilesAt: Date = .distantPast
    private var configMtime: Date?
    private let sessionIndex = SessionIndex()
    private let cliDirs: () -> [CLIConfigDir]
    private var terminalIndexes: [String: TerminalSessionIndex] = [:]   // config dir path -> index
    private let attribution = Attribution()
    private let scanner = TranscriptScanner()
    private var usageCache: [String: (mtime: Date, samples: [UsageSample])] = [:]
    /// Plan usage straight from each CLI config dir (usage API, statusline cache fallback).
    public let liveUsage: LiveUsageStore
    /// Live readings seen per config dir, oldest first (8 days), so pace can be learned from them.
    private var liveHistory: [String: [UsageSample]] = [:]
    private var lastStates: [String: AccountState] = [:]
    private var pendingFree: [String: Date] = [:]
    private var capWarned: [String: Date] = [:]   // "profile/kind" -> window reset it was warned for
    private var firstPoll = true
    public let moves = MoveStore()
    /// Desktop-chat renames / archives / deletes waiting for their window to close.
    public let edits = ChatEditStore()
    /// Closed chats that ended on a usage limit and have a newer copy.
    static func superseded(_ chats: [SessionInfo], origin: (String) -> String, open: Set<String>, limited: (String) -> Bool) -> [String] {
        Dictionary(grouping: chats) { origin($0.id) }.values.flatMap { copies -> [String] in
            guard let newest = copies.map(\.lastActivityAt).max() else { return [] }
            return copies.filter { $0.lastActivityAt < newest && !open.contains($0.id) && limited($0.id) }.map(\.id)
        }
    }

    public let terminalArchive = TerminalArchive()
    /// Models picked on the phone, per chat.
    public let chatModels = ChatModelStore()
    private var locations: [ChatLocation] = []
    /// Chats whose CLI process is running: session id -> pid (updated every poll). Terminal chats
    /// count while their `claude` process runs.
    public private(set) var liveRunners: [String: Int32] = [:]

    // Event-driven polling (Config.eventDriven): file events, process exits and Claude Code hooks ask for a poll;
    // the coalescer merges bursts; a one-shot timer fires when a time-based rule can next flip; the periodic timer
    // stays as a backstop.
    private var watcher: ChangeWatcher?
    private var coalescer = PollCoalescer()
    private var pendingPoll: DispatchWorkItem?
    private var deadlineTimer: DispatchSourceTimer?
    /// The latest lifecycle hook event per CLI session id (monitor queue only).
    private var hookSignals: [String: HookSignal] = [:]
    /// Files that changed (transcripts among them), on the monitor queue: the bridge reads the open chats' feeds now.
    public var onFilesChanged: (([String]) -> Void)?
    /// Polls run so far (all triggers), for diagnostics and tests.
    public private(set) var pollCount = 0
    /// The earliest time a time-based rule can change a chat's state, as computed by the last poll.
    public private(set) var nextDeadline: Date?
    /// The backstop timer's period while event-driven.
    public static let backstopSeconds: Double = 30

    /// `cliDirs` finds the `claude` CLI config dirs whose terminal chats to show (read every poll).
    public init(ownEngine: Bool = true, cliDirs: @escaping () -> [CLIConfigDir] = { CLIConfigDir.discover() },
                liveUsage: LiveUsageStore = LiveUsageStore()) {
        self.cliDirs = cliDirs
        self.liveUsage = liveUsage
        _config = Config.load()
        engine = RetryEngine(owner: ownEngine && EngineLock.acquire())
        engine.onEvent = { [weak self] item, msg in self?.onEvent?(.retry(item, msg)) }
    }

    public func start() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        let every = Self.interval(config)
        t.schedule(deadline: .now(), repeating: every, leeway: .seconds(2))
        t.setEventHandler { [weak self] in autoreleasepool { self?.poll() } }
        timer = t
        timerInterval = every
        t.resume()
    }

    private var timerInterval: Double = 0
    private static func interval(_ s: Double) -> Double { max(3, s.isFinite ? s : 15) }
    /// The periodic timer: every `pollSeconds`, or a 30 s backstop (at least) when polls follow changes.
    static func interval(_ c: Config) -> Double {
        c.eventDriven ? max(backstopSeconds, interval(c.pollSeconds)) : interval(c.pollSeconds)
    }

    /// Follows a changed `pollSeconds` (monitor queue only).
    private func rescheduleIfNeeded() {
        let want = Self.interval(config)
        guard let timer, want != timerInterval else { return }
        timerInterval = want
        timer.schedule(deadline: .now() + want, repeating: want, leeway: .seconds(2))
    }

    public enum ConfigError: Error, LocalizedError {
        case unreadable
        public var errorDescription: String? {
            "config.json couldn't be read, so it wasn't overwritten. Fix or delete it, then try again."
        }
    }

    /// Edits config.json: re-reads it (so edits made elsewhere survive), applies `change`, saves
    /// atomically and applies the result right away. `done` gets the saved config or the error,
    /// on the monitor queue.
    public func updateConfig(_ change: @escaping (inout Config) -> Void,
                             done: ((Result<Config, Error>) -> Void)? = nil) {
        queue.async { [self] in
            var cfg: Config
            if FileManager.default.fileExists(atPath: Paths.config.path) {
                guard let disk = Config.load(from: Paths.config) else { done?(.failure(ConfigError.unreadable)); return }
                cfg = disk
            } else {
                cfg = config
            }
            change(&cfg)
            do {
                try cfg.save()
            } catch {
                done?(.failure(error)); return
            }
            config = cfg
            configMtime = Self.mtime(Paths.config)
            profilesAt = .distantPast
            rescheduleIfNeeded()
            done?(.success(cfg))
            poll()
        }
    }

    /// Poll soon (within 50 ms; merged with other requests). Used after commands and hook events.
    public func refreshNow() { signal(urgent: true) }

    /// Something the Monitor reads may have changed: poll now, or soon if one just ran (bursts are merged into at
    /// most one poll per 250 ms; `urgent` waits at most 50 ms after the last poll).
    public func signal(urgent: Bool = false) { queue.async { [weak self] in self?.scheduleSignal(urgent: urgent) } }

    private func scheduleSignal(urgent: Bool) {
        switch coalescer.signal(now: Date(), urgent: urgent) {
        case .nothing: break
        case .pollNow: autoreleasepool { poll() }
        case .pollAt(let at):
            pendingPoll?.cancel()
            let item = DispatchWorkItem { [weak self] in autoreleasepool { self?.poll() } }
            pendingPoll = item
            queue.asyncAfter(deadline: .now() + max(0, at.timeIntervalSinceNow), execute: item)
        }
    }

    /// A Claude Code lifecycle hook fired (from the bridge's `/v1/hook`): remember it for the chat and poll now.
    public func hook(_ h: HookSignal) {
        queue.async { [weak self] in
            guard let self else { return }
            if h.kind != .other, h.kind != .notification, h.kind != .subagentStop { hookSignals[h.sessionId] = h }
            scheduleSignal(urgent: true)
        }
    }

    /// The latest hook event of a CLI session (monitor queue only; for tests through `sync`).
    public func hookSignal(cliSessionId: String) -> HookSignal? { hookSignals[cliSessionId] }

    private func changed(_ c: ChangeWatcher.Change) {
        if case .files(let paths) = c { onFilesChanged?(paths) }
        scheduleSignal(urgent: false)
    }

    /// Starts or stops the file/process watcher to follow the setting, and points it at what this poll read.
    private func updateWatcher(dirs: [CLIConfigDir]) {
        guard config.eventDriven else {
            watcher?.stop(); watcher = nil
            deadlineTimer?.cancel(); deadlineTimer = nil
            return
        }
        if watcher == nil { watcher = ChangeWatcher(queue: queue) { [weak self] c in self?.changed(c) } }
        let desktop = profiles.map { $0.dataDir.appendingPathComponent("claude-code-sessions").path }
        watcher?.watch(paths: dirs.map(\.projects.path) + dirs.map(\.registry.path) + desktop)
        watcher?.watch(pids: Set(liveRunners.values))
    }

    /// Arms a one-shot poll for the earliest moment a time-based rule (30 s of transcript quiet, the prompt
    /// detector's quiet spells, a limit reset) can change something.
    private func armDeadline(_ deadlines: [Date], now: Date) {
        nextDeadline = deadlines.filter { $0 > now }.min()
        guard config.eventDriven, let at = nextDeadline, at.timeIntervalSince(now) < Self.interval(config) else {
            deadlineTimer?.cancel(); deadlineTimer = nil
            return
        }
        if deadlineTimer == nil {
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.setEventHandler { [weak self] in self?.scheduleSignal(urgent: true) }
            t.resume()
            deadlineTimer = t
        }
        deadlineTimer?.schedule(deadline: .now() + max(0.01, at.timeIntervalSince(now)), leeway: .milliseconds(20))
    }

    public func perform(_ block: @escaping (Monitor) -> Void) { queue.async { [weak self] in if let self { block(self) } } }

    /// Runs `block` on the monitor queue and waits. Never call it from `perform` or the monitor queue.
    public func sync<T>(_ block: (Monitor) -> T) -> T { queue.sync { block(self) } }

    /// The transcript of a chat (monitor queue only: use from `perform` / `sync`).
    public func transcriptURL(cliSessionId: String) -> URL? { scanner.transcriptURL(cliSessionId: cliSessionId) }
    public func transcriptURLs(cliSessionId: String) -> [URL] { scanner.transcriptURLs(cliSessionId: cliSessionId) }

    /// A main transcript's live work from the scanner's full read, and how far it read (monitor queue only).
    public func workSeed(transcript url: URL) -> WorkSeed? { scanner.workSeed(for: url) }

    public func stop() {
        timer?.cancel()
        queue.sync { watcher?.stop(); watcher = nil; deadlineTimer?.cancel(); deadlineTimer = nil; pendingPoll?.cancel() }
        scanner.save(); engine.saveState()
    }

    /// The user clicked "Read Claude Code login" for this CLI dir: reads it once (macOS may ask for the password,
    /// naming Session Watch), fetches usage with it and polls. Never call it from a timer. `done` runs on a
    /// background queue.
    public func readClaudeLogin(dirProfileId: String, done: ((LiveUsageStore.Status?) -> Void)? = nil) {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            guard let d = cliDirs().first(where: { $0.profileId == dirProfileId }) else { done?(nil); return }
            let access = queue.sync { config.usageAccess(for: dirProfileId) }
            let s = liveUsage.readLogin(d, access: access)
            done?(s)
            refreshNow()
        }
    }

    /// Each CLI config dir with how its live usage is obtained (no I/O beyond finding the dirs; never the Keychain).
    /// `cfg`: the caller's copy of the config (the app's mirror), so the main thread never waits on the monitor queue.
    public func usageLogins(_ cfg: Config) -> [(dir: CLIConfigDir, access: UsageAccess, status: LiveUsageStore.Status)] {
        cliDirs().filter { $0.account != nil }.map { d in
            let a = cfg.usageAccess(for: d.profileId)
            return (d, a, liveUsage.peek(d, access: a))
        }
    }

    /// Runs one poll synchronously (for `claude-watch status`).
    public func pollOnce() -> Snapshot {
        let cfg = config
        liveUsage.prefetch(cliDirs().filter { $0.account != nil }, access: { cfg.usageAccess(for: $0.profileId) })
        return queue.sync { autoreleasepool { poll() }; scanner.save(); return snapshot! } }

    public func setRetryMode(_ mode: RetryMode, for profileId: String) {
        updateConfig { cfg in
            var pc = cfg.profiles[profileId] ?? ProfileConfig()
            pc.retryMode = mode
            cfg.profiles[profileId] = pc
        }
    }

    public func profile(id: String) -> Profile? {
        Profile.isTerminalId(id) ? CLIConfigDir.profile(id: id) : profiles.first { $0.id == id }
    }

    /// Queues a move; it runs once both windows are closed. Nil if the chat already has one pending.
    public func requestMove(sessionId: String, title: String, from: ChatLocation, to: ChatLocation) -> PendingMove? {
        let m = moves.add(sessionId: sessionId, title: title, from: from, to: to)
        refreshNow()
        return m
    }

    public func undoMove(_ id: String) -> PendingMove? {
        let m = moves.undo(moveId: id)
        refreshNow()
        return m
    }

    public func cancelMove(_ id: String) { moves.cancel(id: id); refreshNow() }

    /// Quits the windows of the confirmed moves (`only moveIds`), runs those moves, and reopens
    /// the windows that quit plus each destination. Other pending moves are left to `poll`.
    /// `waiting` lists confirmed moves still pending afterwards (a window didn't quit, or the
    /// chat's CLI process is still alive). Blocking; call it off the main thread and never from `perform`.
    public func restartAndRunMoves(only moveIds: Set<String>)
        -> (stuck: [Profile], finished: [PendingMove], waiting: [PendingMove]) {
        let (pending, profs) = queue.sync { (moves.pending.filter { moveIds.contains($0.id) }, profiles) }
        guard !pending.isEmpty else { return ([], [], []) }
        let ids = Set(pending.flatMap { [$0.from.profileId, $0.to.profileId] })
        let (quit, stuck) = WindowControl.quit(profs.filter { ids.contains($0.id) })
        let (finished, waiting) = queue.sync {
            (runDueMoves(instances: ClaudeProcesses.list(), runners: Runners.list(), now: Date(), only: moveIds),
             moves.pending.filter { moveIds.contains($0.id) })
        }
        WindowControl.relaunch(profs.filter { p in quit.contains(p) || pending.contains { $0.to.profileId == p.id } })
        refreshNow()
        return (stuck, finished, waiting)
    }

    /// The desktop profiles (windows) found on the Mac. Blocking; never call it from `perform`.
    public var desktopProfiles: [Profile] { queue.sync { profiles } }

    /// Queues a desktop-chat change for when its window closes, folded into what already waits for the chat.
    public func requestEdit(_ e: ChatEdit) -> ChatEditStore.AddResult {
        let r = edits.add(e)
        refreshNow()
        return r
    }

    @discardableResult
    public func cancelEdit(_ id: String) -> ChatEdit? {
        let e = edits.cancel(id: id)
        refreshNow()
        return e
    }

    /// Quits the windows of the waiting changes in `editIds`, runs every change waiting for those windows, and opens
    /// the windows again. `waiting`: the asked-for changes still pending afterwards (a window didn't quit).
    /// Blocking; call it off the main thread and never from `perform`.
    public func restartAndRunEdits(only editIds: Set<String>) -> (stuck: [Profile], finished: [ChatEdit], waiting: [ChatEdit]) {
        let (pending, profs) = queue.sync { (edits.pending.filter { editIds.contains($0.id) }, profiles) }
        guard !pending.isEmpty else { return ([], [], []) }
        let ids = Set(pending.map(\.profileId))
        let (quit, stuck) = WindowControl.quit(profs.filter { ids.contains($0.id) })
        let (finished, waiting) = queue.sync {
            (runDueEdits(instances: ClaudeProcesses.list(), now: Date()), edits.pending.filter { editIds.contains($0.id) })
        }
        WindowControl.relaunch(quit)
        refreshNow()
        return (stuck, finished, waiting)
    }

    private func runDueEdits(instances: [ClaudeProcesses.Instance], now: Date) -> [ChatEdit] {
        let waiting = edits.pending
        guard !waiting.isEmpty else { return [] }
        let running = Set(profiles.filter { p in waiting.contains { $0.profileId == p.id } && ClaudeProcesses.pid(for: p, in: instances) != nil }.map(\.id))
        let finished = edits.runDue(profiles: profiles, running: running, now: now)
        for e in finished { onEvent?(.edited(e)) }
        return finished
    }

    private func runDueMoves(instances: [ClaudeProcesses.Instance], runners: [Runner], now: Date,
                             only: Set<String>? = nil) -> [PendingMove] {
        guard !moves.pending.isEmpty else { return [] }
        let running = Set(profiles.filter { ClaudeProcesses.pid(for: $0, in: instances) != nil }.map(\.id))
        let finished = moves.runDue(profiles: profiles, running: running,
                                    liveSessions: Set(runners.map(\.sessionId)), only: only, now: now)
        for m in finished {
            if m.status == .done { attribution.record(m.sessionId, profileId: m.to.profileId) }
            onEvent?(.moved(m))
        }
        return finished
    }

    private static func mtime(_ url: URL) -> Date? { FileStat.mtime(url.path) }

    private func samples(for p: Profile) -> [UsageSample] {
        let url = p.dataDir.appendingPathComponent("plan-usage-history.json")
        let m = Self.mtime(url) ?? .distantPast
        if let c = usageCache[p.id], c.mtime == m { return c.samples }
        let s = UsageHistoryReader.read(profile: p)
        usageCache[p.id] = (m, s)
        return s
    }

    /// Desktop samples plus what the account's CLI dirs report live (monitor queue only).
    private func liveAccountUsage(desktop: [UsageSample], org: String?, dirs: [CLIConfigDir], now: Date) -> AccountUsage {
        let live = dirs.map { d in (dir: d, api: Optional(liveUsage.status(for: d, access: config.usageAccess(for: d.profileId), now: now)),
                                    statusline: StatuslineCache.read(d, now: now)) }
        let orgId = org ?? dirs.first?.account?.orgUuid ?? ""
        let history = dirs.flatMap { liveHistory[$0.dir.path] ?? [] }
        let usage = AccountUsage.combine(desktop: desktop, history: history, org: orgId, live: live, now: now)
        for l in live {
            var h = liveHistory[l.dir.dir.path] ?? []
            for r in [l.api?.reading, try? l.statusline.get()].compactMap({ $0 })
            where !h.contains(where: { abs($0.t.timeIntervalSince(r.at)) < 30 }) {
                h.append(r.sample(org: orgId))
            }
            liveHistory[l.dir.dir.path] = h.sorted { $0.t < $1.t }.filter { now.timeIntervalSince($0.t) < 8 * 86400 }
        }
        return usage
    }

    private func poll() {
        let now = Date()
        coalescer.polled(at: now)
        pendingPoll?.cancel(); pendingPoll = nil
        pollCount += 1
        var deadlines: [Date] = []
        hookSignals = hookSignals.filter { now.timeIntervalSince($0.value.at) < 86400 }
        if let m = Self.mtime(Paths.config), m != configMtime {
            configMtime = m
            config = Config.load()
            profilesAt = .distantPast
            rescheduleIfNeeded()
        }
        if now.timeIntervalSince(profilesAt) > 300 {
            profiles = ProfileDiscovery.discover(config: config)
            profilesAt = now
        }
        let instances = ClaudeProcesses.list()
        let runners = Runners.list()
        if engine.owner {
            _ = runDueMoves(instances: instances, runners: runners, now: now)
            _ = runDueEdits(instances: instances, now: now)
        }
        locations = SessionMover.locations(profiles: profiles, config: config)
        let std: (String) -> String = { URL(fileURLWithPath: $0).resolvingSymlinksInPath().standardizedFileURL.path }
        let profileByDir = Dictionary(profiles.map { (std($0.dataDir.path), $0) }, uniquingKeysWith: { a, _ in a })
        var profileAccount: [String: String] = [:]
        var live = Set<String>()
        for r in runners {
            guard let p = profileByDir[std(r.dataDir)] else { continue }
            attribution.record(r.sessionId, profileId: p.id)
            live.insert(r.sessionId)
            if let a = r.identity { profileAccount[p.id] = a }
        }
        liveRunners = Dictionary(runners.map { ($0.sessionId, $0.pid) }, uniquingKeysWith: { a, _ in a })
        var prompts: [PendingPrompt] = []
        var procs: [ProcessTree.Proc]?

        // Chats are mirrored across profiles; pick the profile that actually runs each one.
        var candidates: [String: [SessionInfo]] = [:]
        for p in profiles {
            let copies = sessionIndex.sessions(for: p)
            if profileAccount[p.id] == nil { profileAccount[p.id] = copies.first?.accountUuid }
            for c in copies { candidates[c.id, default: []].append(c) }
        }
        // Terminal chats: sessions of the `claude` CLI that no desktop record claims, from every CLI
        // config dir, each filed under the account that dir is signed into.
        let desktopIds = Set(candidates.values.flatMap { $0.flatMap { c in c.priorCliSessionIds + [c.cliSessionId].compactMap { $0 } } })
        let dirs = cliDirs()
        scanner.projectsDirs = dirs.map(\.projects)
        terminalIndexes = terminalIndexes.filter { k, _ in dirs.contains { $0.dir.path == k } }
        let perDir = dirs.map { d -> (profileId: String, sessions: [SessionInfo], live: [RegistryEntry]) in
            let index = terminalIndexes[d.dir.path] ?? TerminalSessionIndex(d)
            terminalIndexes[d.dir.path] = index
            let live = index.liveEntries()
            return (d.profileId, index.sessions(excluding: desktopIds, live: live, accountUuid: d.identity,
                                                profileId: d.profileId, now: now), live)
        }
        let (terminal, terminalLive) = CLIConfigDir.merge(perDir)
        // `/clear` in a terminal: its old chat is done with. It leaves the lists until it is used again.
        for id in terminalIndexes.values.flatMap({ $0.takeCleared() }) { try? terminalArchive.set(true, id, now: now) }
        // Every `claude` process in a CLI dir, including desktop chats resumed in a terminal.
        let cliLive = Set(perDir.flatMap { $0.live.map(\.sessionId) })
        let terminalIds = Set(terminal.map(\.id))
        // Commands the phone ran in a terminal window, listed with the default CLI dir's terminal chats.
        let commandDir = dirs.first { $0.isDefault } ?? dirs.first
        let commands = commandDir.map { d in
            CommandRuns.all(now: now).map { CommandRuns.info($0, accountUuid: d.identity, profileId: d.profileId) }
        } ?? []
        let terminalDirs = dirs.filter { d in terminal.contains { $0.profileId == d.profileId }
                                                || (d.profileId == commandDir?.profileId && !commands.isEmpty) }
        let tasksRoot = Dictionary(terminalDirs.map { ($0.profileId, $0.tasks) }, uniquingKeysWith: { a, _ in a })
        var terminalBusy = Set<String>(), terminalIdle = Set<String>()
        for e in terminalLive where terminalIds.contains(e.sessionId) {
            // Interactive processes win over a background `-p` run of the same chat.
            if liveRunners[e.sessionId] == nil || e.isInteractive { liveRunners[e.sessionId] = e.pid }
            live.insert(e.sessionId)
            if e.status == "busy" { terminalBusy.insert(e.sessionId) }
            if e.status == "idle", e.isInteractive { terminalIdle.insert(e.sessionId) }
        }
        for d in terminalDirs { profileAccount[d.profileId] = d.identity }

        scanner.scan(sessions: candidates.values.map { $0[0] } + terminal, now: now)
        let dirOf = Dictionary(profiles.map { ($0.id, std($0.dataDir.path) + "/") }, uniquingKeysWith: { a, _ in a })
        var all: [SessionInfo] = []
        var undecided: [[SessionInfo]] = []
        var resetOwner: [Date: String] = [:]   // limit reset time -> profile seen hitting it
        for (id, copies) in candidates {
            let remembered = attribution.profile(for: id)
            let known = copies.first { $0.profileId == remembered && (remembered != "default" || live.contains(id)) }
                ?? copies.first { c in dirOf[c.profileId].map { Self.realPath(c.cwd).hasPrefix($0) } ?? false }
            guard var chosen = known else { undecided.append(copies); continue }
            if let r = scanner.tail(forCli: chosen.cliSessionId).lastRateLimit?.resetsAt { resetOwner[r] = chosen.profileId }
            chosen.accountUuid = profileAccount[chosen.profileId] ?? chosen.accountUuid
            all.append(chosen)
        }
        for copies in undecided {
            // A chat that hit the same limit reset as a known chat ran on that account.
            let reset = scanner.tail(forCli: copies[0].cliSessionId).lastRateLimit?.resetsAt
            var chosen = reset.flatMap { r in resetOwner[r].flatMap { pid in copies.first { $0.profileId == pid } } }
                ?? copies.max { a, b in
                    // The default profile is only a fallback window; prefer the named launchers.
                    (a.profileId == "default" ? 0 : 1, a.recordModifiedAt) < (b.profileId == "default" ? 0 : 1, b.recordModifiedAt)
                }!
            chosen.accountUuid = profileAccount[chosen.profileId] ?? chosen.accountUuid
            all.append(chosen)
        }
        all += terminal + commands
        for i in all.indices where all[i].isCommand != true {
            all[i].lastActivityAt = Self.lastUsed(all[i], lastMessageAt: scanner.tail(forCli: all[i].cliSessionId).lastAt)
            if all[i].isTerminalChat { all[i].isArchived = terminalArchive.contains(all[i].id, lastUsed: all[i].lastActivityAt) }
        }
        // A chat that hit its limit and went on as a copy (another account): the copy is the chat now.
        let origins = Dictionary(all.compactMap { s in terminalIndexes.values.lazy.compactMap { $0.origin(s.id) }.first.map { (s.id, $0) } },
                                 uniquingKeysWith: { a, _ in a })
        for id in Self.superseded(all.filter { origins[$0.id] != nil }, origin: { origins[$0]! }, open: cliLive,
                                  limited: { scanner.tail(forCli: $0).last == .rateLimited }) {
            if let i = all.firstIndex(where: { $0.id == id }) { all[i].isArchived = true }
        }
        all.sort { $0.lastActivityAt > $1.lastActivityAt }
        // What the phone may do to each chat (by its agent), and any change waiting for its window to close.
        let waitingEdits = Dictionary(edits.pending.map { ($0.sessionId, $0) }, uniquingKeysWith: { _, b in b })
        for i in all.indices {
            all[i].actions = ChatActions.supported(all[i]).map(\.rawValue)
            all[i].pendingEdit = waitingEdits[all[i].id]?.phoneNote
            guard all[i].isCommand != true else { continue }
            all[i].recap = scanner.recap(forCli: all[i].cliSessionId)
            let used = scanner.model(forCli: all[i].cliSessionId)
            if let m = used.model { all[i].model = m; all[i].effort = used.effort }
            if let e = chatModels.current(all[i].id, changedAt: used.setAt) {
                all[i].modelChoice = e.choice
                all[i].modelWaiting = e.toType || (used.at ?? .distantPast) < e.at ? true : nil
            }
        }
        attribution.save()

        var byAccount: [String: [SessionInfo]] = [:]
        for s in all { byAccount[s.accountUuid, default: []].append(s) }

        // Profiles signed into the same account are shown as one account.
        let groups = Self.accountGroups(profiles + terminalDirs.map(\.profile), accounts: profileAccount)

        let moveList = moves.all()
        let arrivals = Self.arrivals(moveList)
        var accounts: [AccountStatus] = []
        var allStatuses: [SessionStatus] = []
        for g in groups {
            let p = g.members.first { !$0.isDefault && !$0.isTerminal } ?? g.members.first { !$0.isTerminal } ?? g.members[0]
            let windows = g.members.filter { !$0.isTerminal }
            let memberIds = Set(g.members.map(\.id))
            let accountUuid = g.key.hasPrefix("profile:") ? nil : g.key
            let accountSessions = accountUuid.flatMap { byAccount[$0] } ?? []
            let acct = AccountTokens(accountSessions.map { scanner.buckets(for: $0.id) })

            // A limit error only counts while nothing on the account has succeeded since.
            let tails = accountSessions.map { scanner.tail(for: $0) }
            let lastSuccess = tails.compactMap(\.lastSuccessAt).max() ?? .distantPast
            let allHits = zip(accountSessions, tails)
                .compactMap { s, t in Self.accountHit(t.lastRateLimit, sessionId: s.id, members: memberIds, arrivals: arrivals) }
                .filter { now.timeIntervalSince($0.at) < 8 * 86400 }
            let hits = allHits.filter { $0.at > lastSuccess }
            // Use whichever member window sampled usage most recently.
            let org = accountUuid?.split(separator: "/").last.map(String.init)
            let desktop = windows.map { m in samples(for: m).filter { org == nil || $0.org == org } }
                .max { ($0.last?.t ?? .distantPast) < ($1.last?.t ?? .distantPast) } ?? []
            let usage = liveAccountUsage(desktop: desktop, org: org,
                                         dirs: dirs.filter { d in memberIds.contains(d.profileId) },
                                         now: now)
            var five = Forecaster.forecast(samples: usage.samples, window: .fiveHour, rateLimits: allHits,
                                           knownReset: usage.resets[.fiveHour], tokens: acct.sum, now: now)
            var week = Forecaster.forecast(samples: usage.samples, window: .weekly, rateLimits: allHits,
                                           knownReset: usage.resets[.weekly], tokens: acct.sum, now: now)
            for i in 0..<2 {
                var f = i == 0 ? five : week
                f.source = usage.source
                f.error = f.percent == nil ? (usage.failures.isEmpty ? nil : usage.failures.joined(separator: " · ")) : nil
                if i == 0 { five = f } else { week = f }
            }

            var statuses: [SessionStatus] = []
            for s in accountSessions where !s.isArchived && memberIds.contains(s.profileId) {
                if s.isCommand == true {   // no transcript: working while it runs (a shell: while it prints)
                    statuses.append(SessionStatus(info: s, activity: CommandRuns.isWorking(s, now: now) ? .working : .idle,
                                                  tail: TranscriptTail(), tasks: [], tokens5h: 0, tokens7d: 0))
                    continue
                }
                let tail = scanner.tail(for: s)
                let mainMtime = s.cliSessionId.flatMap(scanner.transcriptURL).flatMap(Self.mtime)
                // A turn waiting on a foreground sub-agent: the sub-agent's transcript moves, the chat's doesn't.
                let agentWrite = scanner.agentWrite(for: s, now: now)
                let transcriptMtime = [mainMtime, agentWrite].compactMap { $0 }.max()
                var activity = Self.activity(session: s, tail: tail, transcriptMtime: transcriptMtime,
                                             agentWrite: agentWrite, now: now)
                activity = Self.liveActivity(activity, tail: tail, live: live.contains(s.id),
                                             registryIdle: terminalIdle.contains(s.id),
                                             registryBusy: terminalBusy.contains(s.id), now: now)
                // A Stop / UserPromptSubmit hook is the authoritative turn end / start (chats with the hooks).
                activity = HookSignal.activity(activity, hook: s.cliSessionId.flatMap { hookSignals[$0] }, tail: tail, now: now)
                deadlines += Self.deadlines(tail: tail, transcriptMtime: transcriptMtime, live: liveRunners[s.id] != nil, now: now)
                if let w = agentWrite, now.timeIntervalSince(w) < Self.agentQuiet { deadlines.append(w.addingTimeInterval(Self.agentQuiet + 0.05)) }
                // A running tool call with no result, a quiet transcript and no process for it: waiting on you.
                if let pid = liveRunners[s.id], tail.last == .assistantTool, activity != .failed,
                   let url = s.cliSessionId.flatMap(scanner.transcriptURL), let mtime = Self.mtime(url),
                   now.timeIntervalSince(mtime) >= 1, case let opens = PromptDetector.openToolUses(url: url), !opens.isEmpty {
                    if procs == nil { procs = ProcessTree.all() }
                    let kids = ProcessTree.childStarts(of: [pid], in: procs!)[pid] ?? []
                    // The chat's own call, or a prompt inside a foreground sub-agent (shown with its name).
                    if let w = PromptDetector.waiting(opens, transcript: url, transcriptMtime: mtime, childStarts: kids, now: now) {
                        var prompt = PromptDetector.prompt(for: s, tool: w.tool)
                        prompt.agent = w.agent?.label
                        prompt.viewOnly = PromptDetector.viewOnly(prompt, session: s)
                        prompt.viewOnlyReason = PromptDetector.viewOnlyReason(prompt, session: s)
                        // Row 2 isn't always "don't ask again" in a terminal: "always" only through the hook.
                        if s.isTerminalChat { prompt.canAllowAlways = false }
                        prompts.append(prompt)
                        activity = .waiting
                    }
                }
                // Listed for a day after its last use, or after it was last opened in a terminal.
                let seen = s.isTerminalChat ? max(s.lastActivityAt, s.recordModifiedAt) : s.lastActivityAt
                let recent = now.timeIntervalSince(seen) < 24 * 3600
                guard recent || activity != .idle else { continue }
                let b = scanner.buckets(for: s.id)
                statuses.append(SessionStatus(
                    info: s, activity: activity, tail: tail,
                    tasks: s.cliSessionId.map { TaskReader.tasks(cliSessionId: $0, root: tasksRoot[s.profileId] ?? Paths.tasks) } ?? [],
                    tokens5h: b.sum(from: now.addingTimeInterval(-5 * 3600)).weighted,
                    tokens7d: b.sum(from: now.addingTimeInterval(-7 * 86400)).weighted,
                    // Background work counts while the chat's process lives; otherwise only during a turn.
                    work: activity == .working || live.contains(s.id) ? scanner.work(for: s, now: now) : nil))
            }
            statuses.sort { a, b in
                let rank: (SessionStatus.Activity) -> Int = { [.working: 0, .waiting: 1, .failed: 2, .idle: 3][$0]! }
                return rank(a.activity) != rank(b.activity) ? rank(a.activity) < rank(b.activity)
                                                              : a.info.lastActivityAt > b.info.lastActivityAt
            }
            allStatuses += statuses

            let pid = windows.isEmpty ? nil : ClaudeProcesses.pid(for: p, in: instances)
                ?? windows.lazy.compactMap { ClaudeProcesses.pid(for: $0, in: instances) }.first
            // Its desktop window, or any `claude` process running one of its chats (desktop window closed or not).
            let running = pid != nil || accountSessions.contains { s in
                (s.isTerminalChat && live.contains(s.id)) || (s.priorCliSessionIds + [s.cliSessionId].compactMap { $0 }).contains(where: cliLive.contains)
            }
            let activeHit = hits.filter { ($0.resetsAt ?? .distantPast) > now }.max { ($0.resetsAt ?? now) < ($1.resetsAt ?? now) }
            var limitedUntil = activeHit?.resetsAt
            var kind = activeHit?.kind
            let fresh: (LimitForecast) -> Bool = { f in (f.sampleAt.map { now.timeIntervalSince($0) < 1800 } ?? false) }
            // At 100% the account stays limited until the window's reset, however old the sample.
            let capped: (LimitForecast) -> Bool = { f in
                (f.percent ?? 0) >= 100 && (f.resetsAt.map { $0 > now } ?? fresh(f))
            }
            if limitedUntil == nil, capped(week) {
                limitedUntil = week.resetsAt; kind = .weekly
            } else if limitedUntil == nil, capped(five) {
                limitedUntil = five.resetsAt; kind = .fiveHour
            }
            let isLimited = activeHit != nil || kind != nil
            let working = statuses.contains { $0.activity == .working }
            let state: AccountState = isLimited ? .limited : working ? .working : (running ? .free : .offline)

            accounts.append(AccountStatus(
                profile: p, memberProfileIds: g.members.map(\.id),
                alsoOpenIn: windows.filter { $0.id != p.id }.map(\.name),
                accountUuid: accountUuid, running: running, pid: pid, state: state,
                limitedUntil: limitedUntil, limitKind: isLimited ? kind : nil,
                fiveHour: five, weekly: week,
                tokens5h: acct.sum(now.addingTimeInterval(-5 * 3600), now),
                tokens7d: acct.sum(now.addingTimeInterval(-7 * 86400), now),
                tokensPerHourNow: acct.sum(now.addingTimeInterval(-1800), now) * 2,
                sessions: Array(statuses.prefix(10)),
                retryMode: config.retryMode(for: p.id),
                lastActiveAt: accountSessions.map(\.lastActivityAt).max()))
        }

        // Hidden accounts keep their data; they just leave every list, counter, prompt and notification.
        let hiddenKeys = Set(config.hiddenAccounts)
        let hiddenProfiles = Snapshot.hiddenProfileIds(accounts, keys: hiddenKeys)
        let visible = accounts.filter { !hiddenKeys.contains($0.hideKey) }
        allStatuses.removeAll { hiddenProfiles.contains($0.info.profileId) }

        // Terminal chats are never retried: there's no window to type into, and the terminal may be open.
        engine.update(statuses: allStatuses.filter { !$0.info.isTerminalChat }, accounts: accounts, profiles: profiles,
                      config: config, scanner: scanner, now: now)
        for a in accounts where hiddenKeys.contains(a.hideKey) { lastStates[a.id] = nil }   // showing it again shouldn't notify about the gap
        emitTransitions(visible, now: now)
        firstPoll = false

        deadlines += accounts.compactMap { $0.limitedUntil.map { $0.addingTimeInterval(1) } }
        updateWatcher(dirs: dirs)
        armDeadline(deadlines, now: now)

        let snap = Snapshot(at: now, accounts: accounts, queue: engine.items,
                            engineOwner: engine.owner, scanning: false,
                            moves: moveList, locations: locations, profiles: profiles, prompts: prompts)
            .hiding(hiddenKeys).ordered(now: now)
        snapshot = snap
        onSnapshot?(snap)
    }

    /// Profiles signed into the same account ("account/org") form one account. The Terminal pseudo
    /// profile joins the account the `claude` CLI is signed into, or stands alone.
    static func accountGroups(_ profiles: [Profile], accounts: [String: String]) -> [(key: String, members: [Profile])] {
        var groups: [(key: String, members: [Profile])] = []
        for p in profiles {
            let key = accounts[p.id] ?? "profile:" + p.id
            if let i = groups.firstIndex(where: { $0.key == key }) { groups[i].members.append(p) }
            else { groups.append((key, [p])) }
        }
        return groups
    }

    /// When each chat last landed in another account: the latest finished move per chat whose
    /// source and destination are different accounts (or orgs). An undo only reverses a move,
    /// so it isn't an arrival: the chat's hits from before the undone move stay where they were.
    static func arrivals(_ moves: [PendingMove]) -> [String: (profileId: String, at: Date)] {
        var out: [String: (profileId: String, at: Date)] = [:]
        for m in moves where m.status == .done && m.undoOf == nil {
            guard let at = m.finishedAt,
                  m.from.accountUuid != m.to.accountUuid || m.from.orgUuid != m.to.orgUuid else { continue }
            if let prev = out[m.sessionId], prev.at >= at { continue }
            out[m.sessionId] = (m.to.profileId, at)
        }
        return out
    }

    /// A chat's last limit hit as it counts for the account made of `members`: a hit from before
    /// the chat was moved into this account belongs to the old account and is dropped.
    static func accountHit(_ hit: RateLimitHit?, sessionId: String, members: Set<String>,
                           arrivals: [String: (profileId: String, at: Date)]) -> RateLimitHit? {
        guard let hit else { return nil }
        if let a = arrivals[sessionId], members.contains(a.profileId), hit.at < a.at { return nil }
        return hit
    }

    /// Resolves compatibility symlinks (e.g. ~/Claude-Profiles/account-1 -> claude-3-…).
    static func realPath(_ path: String) -> String {
        var url = URL(fileURLWithPath: path)
        var tail: [String] = []
        while !FileManager.default.fileExists(atPath: url.path), url.pathComponents.count > 1 {
            tail.insert(url.lastPathComponent, at: 0)
            url.deleteLastPathComponent()
        }
        return tail.reduce(url.resolvingSymlinksInPath()) { $0.appendingPathComponent($1) }.path
    }

    /// How long a foreground sub-agent's quiet transcript still counts as working (it may sit on a long tool).
    static let agentQuiet: TimeInterval = 600

    /// When the chat was last used. A terminal chat's file also changes when Claude Code only opens it (it adds its own
    /// notes), so its newest message counts, not the file's date. A desktop record can miss turns run from the phone.
    static func lastUsed(_ s: SessionInfo, lastMessageAt: Date?) -> Date {
        guard let at = lastMessageAt else { return s.lastActivityAt }
        return s.isTerminalChat ? at : max(at, s.lastActivityAt)
    }

    static func activity(session s: SessionInfo, tail: TranscriptTail, transcriptMtime: Date?, agentWrite: Date? = nil,
                         now: Date) -> SessionStatus.Activity {
        if tail.last == .rateLimited { return .failed }
        if s.hasPendingPermission { return .waiting }
        if let m = transcriptMtime, now.timeIntervalSince(m) < 30 { return .working }
        // The turn waits on a foreground sub-agent that wrote lately: still working, however old the turn is.
        if let w = agentWrite, now.timeIntervalSince(w) < agentQuiet { return .working }
        switch tail.last {
        case .userPrompt, .toolResult, .assistantTool:
            if let at = tail.lastAt, now.timeIntervalSince(at) < 600 { return .working }
        default: break
        }
        return .idle
    }

    /// When the time-based rules can next change a chat: the 30 s and 10 min transcript rules of `activity`, and
    /// the prompt detector's quiet spells (1 s before it looks, `PromptDetector.quiet`, the slow-tool waits).
    static func deadlines(tail: TranscriptTail, transcriptMtime: Date?, live: Bool, now: Date) -> [Date] {
        var out: [Date] = []
        if let m = transcriptMtime, now.timeIntervalSince(m) < 30 { out.append(m.addingTimeInterval(30.05)) }
        if let at = tail.lastAt, [.userPrompt, .toolResult, .assistantTool].contains(tail.last), now.timeIntervalSince(at) < 600 {
            out.append(at.addingTimeInterval(600.05))
        }
        if live, tail.last == .assistantTool, let m = transcriptMtime {
            out += [1.05, PromptDetector.quiet + 0.05].map { m.addingTimeInterval($0) }
            if let at = tail.lastAt { out += [20.05, 25.05].map { at.addingTimeInterval($0) } }
        }
        return out
    }

    /// The chat's process on top of its transcript: a live process whose turn went quiet, or a terminal
    /// registry that says busy, keeps an idle-looking chat working. Neither outlasts a turn the transcript
    /// says is over: Claude Code keeps its registry "busy" while background agents and shells started by the
    /// turn still run, and those show as the chat's `work`, not as working.
    static func liveActivity(_ activity: SessionStatus.Activity, tail: TranscriptTail, live: Bool,
                             registryIdle: Bool, registryBusy: Bool, now: Date) -> SessionStatus.Activity {
        guard activity == .idle, ![.assistantDone, .apiError, .rateLimited].contains(tail.last) else { return activity }
        // (Not when a terminal's registry says it's idle.)
        if live, !registryIdle, let at = tail.lastAt, now.timeIntervalSince(at) < 1800 { return .working }
        // The terminal registry says the turn is running (it can be quiet for a while).
        if registryBusy { return .working }
        return activity
    }

    private func emitTransitions(_ accounts: [AccountStatus], now: Date) {
        for a in accounts {
            let prev = lastStates[a.id]
            lastStates[a.id] = a.state
            if a.state != .free { pendingFree[a.id] = nil }
            if !firstPoll, let prev, prev != a.state {
                switch (prev, a.state) {
                case (.limited, _): onEvent?(.limitReset(a.profile))
                case (_, .limited): onEvent?(.limited(a.profile, a.limitKind, a.limitedUntil))
                case (.working, .free): pendingFree[a.id] = now
                default: break
                }
            }
            // Only announce "free" once it has stayed idle for a minute (tool calls flap).
            if let since = pendingFree[a.id], now.timeIntervalSince(since) >= 60 {
                pendingFree[a.id] = nil
                onEvent?(.accountFree(a.profile))
            }
            checkCapSoon(a, now: now)
        }
    }

    private func checkCapSoon(_ a: AccountStatus, now: Date) {
        guard a.state != .limited else { return }
        for (kind, f) in [(LimitKind.fiveHour, a.fiveHour), (.weekly, a.weekly)] {
            guard let hits = f.hitsAt, !f.resetsFirst,
                  hits.timeIntervalSince(now) < config.warnBeforeCapMinutes * 60 else { continue }
            let key = a.id + "/" + kind.rawValue
            let windowKey = f.resetsAt ?? hits
            if let w = capWarned[key], abs(w.timeIntervalSince(windowKey)) < 1800 { continue }
            capWarned[key] = windowKey
            onEvent?(.capSoon(a.profile, kind, hits))
        }
    }
}
