import AppKit
import Foundation

/// Samples the Mac's resources every 5 s, keeps 30 minutes of history, and says when to alert or auto-act.
public final class SystemWatch: @unchecked Sendable {
    public static let interval: TimeInterval = 5
    public static let historyLength = 360

    /// Called on the watch's queue after every reading.
    public var onSample: ((SystemHealth) -> Void)?
    public var onAlert: ((HealthLevel, SystemHealth) -> Void)?
    public var onAutoAct: ((SystemHealth) -> Void)?

    private let config: () -> SystemConfig
    private let profiles: () -> [Profile]
    private let queue = DispatchQueue(label: "claude-watch.system", qos: .utility)
    private let measureQueue = DispatchQueue(label: "claude-watch.system-measure", qos: .background)
    private let scan = ProcessScan()
    private var alerter = HealthAlerter()
    private var history: [HealthPoint] = []
    private var claudeNames: [Int32: String] = [:]
    private var claudeNamesAt = Date.distantPast
    private var appInfo: [Int32: (path: String?, name: String?)] = [:]
    private var timer: DispatchSourceTimer?
    private let lock = NSLock()
    private var _latest: SystemHealth?
    private var _cleanable: [CleanTarget] = []
    private var measuring = false
    private var measuredAt = Date.distantPast
    /// Free disk space asks CacheDelete for purgeable space (IOKit and XPC round trips): far costlier
    /// than the other readings and slow to change, so it's read once a minute (and after a clean).
    private var disk = Throttled<(free: Int64, total: Int64)>(every: 60)

    public init(config: @escaping () -> SystemConfig, profiles: @escaping () -> [Profile]) {
        self.config = config
        self.profiles = profiles
    }

    /// The newest reading, with the full history.
    public var latest: SystemHealth? { lock.withLock { _latest } }

    public func start() {
        queue.async { [self] in
            guard timer == nil else { return }
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: Self.interval, leeway: .milliseconds(500))
            t.setEventHandler { [weak self] in self?.tick() }
            timer = t
            t.resume()
        }
    }

    public func stop() {
        queue.sync { timer?.cancel(); timer = nil }
    }

    /// Sizing the clean-up targets walks DerivedData, the npm and Homebrew caches and runs `simctl`:
    /// seconds of CPU. Nobody sees the sizes until they open the System panel or the phone's system
    /// view, which call `wantCleanable`; in between they are refreshed hourly.
    public static let measureEvery: TimeInterval = 3600
    public static let measureWhenLooking: TimeInterval = 600

    /// Someone is looking at the clean-up sizes: re-measure them if they are over 10 minutes old.
    public func wantCleanable() { measureCleanable(ifOlderThan: Self.measureWhenLooking, now: Date()) }

    private func measureCleanable(ifOlderThan age: TimeInterval, now: Date) {
        let start = lock.withLock { () -> Bool in
            guard !measuring, now.timeIntervalSince(measuredAt) > age else { return false }
            measuring = true
            return true
        }
        guard start else { return }
        measureQueue.async { [self] in
            let t = DiskCleaner().measure()
            lock.withLock { _cleanable = t; measuredAt = Date(); measuring = false }
        }
    }

    /// Re-measures the disk targets now (after a clean).
    public func refreshCleanable() {
        queue.async { [self] in disk.invalidate() }
        measureQueue.async { [self] in
            let t = DiskCleaner().measure()
            lock.withLock { _cleanable = t; measuredAt = Date() }
        }
    }

    private func tick() {
        let now = Date()
        let cfg = config()
        let mem = SystemProbe.memory(), swap = SystemProbe.swap(), load = SystemProbe.load()
        let disk = self.disk.get(now: now) { SystemProbe.disk() }
        let pressure = SystemProbe.pressure()
        let thermal = ProcessInfo.processInfo.thermalState
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let (level, reasons) = HealthRules.evaluate(
            HealthInputs(pressure: pressure, swapUsed: swap.used, swapTotal: swap.total, diskFree: disk.free,
                         load5: load.five, cores: cores, thermal: thermal), cfg)

        if now.timeIntervalSince(claudeNamesAt) > 30 {
            let instances = ClaudeProcesses.list()
            claudeNames = Dictionary(profiles().compactMap { p in ClaudeProcesses.pid(for: p, in: instances).map { ($0, p.name) } },
                                     uniquingKeysWith: { a, _ in a })
            claudeNamesAt = now
        }
        var appPids: [String: Int32] = [:], appNames: [String: String] = [:]
        // `bundleURL` asks LaunchServices over XPC each time; an app's bundle and name don't change
        // while it runs, so each pid is asked once.
        let running = NSWorkspace.shared.runningApplications
        for app in running {
            let pid = app.processIdentifier
            let known = appInfo[pid] ?? {
                let info = (path: app.bundleURL?.standardizedFileURL.path, name: app.localizedName)
                appInfo[pid] = info
                return info
            }()
            guard let path = known.path else { continue }
            appPids[path] = appPids[path] ?? pid
            if let n = known.name { appNames[path] = n }
        }
        if appInfo.count > running.count {
            let live = Set(running.map(\.processIdentifier))
            appInfo = appInfo.filter { live.contains($0.key) }
        }
        let myUid = getuid(), me = getpid()
        let apps = AppGrouper.group(scan.sample(), appPid: { appPids[$0] }, appName: { appNames[$0] },
                                    claudeNames: claudeNames,
                                    guardFn: { KillGuard.allows(pid: $0.pid, name: $0.name, ownerUid: myUid, myUid: myUid, selfPid: me) })

        history.append(HealthPoint(at: now, memUsed: mem.used, swapUsed: swap.used, diskFree: disk.free, load1: load.one))
        if history.count > Self.historyLength { history.removeFirst(history.count - Self.historyLength) }

        measureCleanable(ifOlderThan: Self.measureEvery, now: now)
        let cleanable = lock.withLock { _cleanable }

        let h = SystemHealth(at: now, level: level, reasons: reasons, pressure: pressure, memTotal: mem.total, memUsed: mem.used,
                             memCompressed: mem.compressed, swapUsed: swap.used, swapTotal: swap.total, diskFree: disk.free,
                             diskTotal: disk.total, load1: load.one, load5: load.five, cores: cores,
                             thermal: HealthRules.thermalName(thermal), apps: apps, cleanable: cleanable, history: history,
                             auto: cfg.auto.summary)
        lock.withLock { _latest = h }
        let decision = alerter.feed(level, at: now, autoEnabled: cfg.auto.enabled, autoAfter: TimeInterval(cfg.auto.afterSeconds))
        onSample?(h)
        if let l = decision.alert { onAlert?(l, h) }
        if decision.autoAct { onAutoAct?(h) }
    }
}
