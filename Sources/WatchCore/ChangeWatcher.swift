import CoreServices
import Foundation

/// Tells the Monitor when something it reads has changed, so it polls now instead of waiting for its timer
/// (design doc 2026-12-06-live-sync.md, section 3):
/// - FSEvents on folders (recursively): every CLI config dir's `projects` (transcripts) and `sessions` (the
///   terminal registry), and every desktop profile's `claude-code-sessions` (chat records). File-level events,
///   30 ms latency, no deferral: the first change of a burst is reported at once.
/// - A process-exit source per `claude` pid: a closed terminal is seen at once.
///
/// Callbacks run on the queue given at init (the Monitor's). Not thread-safe otherwise: call it on that queue.
public final class ChangeWatcher {
    public enum Change: Equatable, Sendable {
        /// Paths that changed (files, or folders when FSEvents coalesced).
        case files([String])
        case processExit(Int32)
    }

    private let queue: DispatchQueue
    private let latency: CFTimeInterval
    private let onChange: (Change) -> Void
    private var stream: FSEventStreamRef?
    private var box: Unmanaged<Box>?
    public private(set) var paths: [String] = []
    private var procs: [Int32: DispatchSourceProcess] = [:]

    /// The FSEvents callback holds this, not the watcher (no retain cycle; cleared on stop).
    private final class Box {
        weak var owner: ChangeWatcher?
        init(_ o: ChangeWatcher) { owner = o }
    }

    public init(queue: DispatchQueue, latency: CFTimeInterval = 0.03, onChange: @escaping (Change) -> Void) {
        self.queue = queue; self.latency = latency; self.onChange = onChange
    }

    deinit {
        stopStream()
        procs.values.forEach { $0.cancel() }
    }

    /// Watches exactly these folders (the ones that exist); restarts the stream only when the set changed.
    public func watch(paths wanted: [String]) {
        let fm = FileManager.default
        var seen = Set<String>()
        let list = wanted.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
            .filter { fm.fileExists(atPath: $0) && seen.insert($0).inserted }
            .sorted()
        guard list != paths else { return }
        stopStream()
        paths = list
        guard !list.isEmpty else { return }
        let b = Unmanaged.passRetained(Box(self))
        var ctx = FSEventStreamContext(version: 0, info: b.toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer
                                             | kFSEventStreamCreateFlagUseCFTypes)
        let callback: FSEventStreamCallback = { _, info, count, rawPaths, _, _ in
            guard let info else { return }
            let box = Unmanaged<Box>.fromOpaque(info).takeUnretainedValue()
            let arr = unsafeBitCast(rawPaths, to: NSArray.self)
            var out: [String] = []
            out.reserveCapacity(count)
            for case let p as String in arr { out.append(p) }
            box.owner?.delivered(out)
        }
        guard let s = FSEventStreamCreate(nil, callback, &ctx, list as CFArray,
                                          FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags) else {
            b.release()
            return
        }
        FSEventStreamSetDispatchQueue(s, queue)
        guard FSEventStreamStart(s) else {
            FSEventStreamInvalidate(s); FSEventStreamRelease(s); b.release()
            return
        }
        stream = s
        box = b
    }

    /// Watches these processes for exit (sources for pids no longer listed are dropped).
    public func watch(pids: Set<Int32>) {
        for (pid, src) in procs where !pids.contains(pid) { src.cancel(); procs[pid] = nil }
        for pid in pids where procs[pid] == nil && pid > 0 {
            let src = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
            src.setEventHandler { [weak self, weak src] in
                src?.cancel()
                self?.procs[pid] = nil
                self?.onChange(.processExit(pid))
            }
            procs[pid] = src
            src.resume()
        }
    }

    public var watchedPids: Set<Int32> { Set(procs.keys) }

    public func stop() {
        stopStream()
        paths = []
        procs.values.forEach { $0.cancel() }
        procs = [:]
    }

    private func delivered(_ changed: [String]) {
        guard !changed.isEmpty else { return }
        onChange(.files(changed))
    }

    private func stopStream() {
        if let s = stream {
            FSEventStreamStop(s)
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
        }
        stream = nil
        box?.release()
        box = nil
    }
}

/// When to poll after change signals (pure, for tests): the first signal after a quiet spell polls at once
/// (leading edge); signals during a burst are merged into at most one poll per `burst` (250 ms) while Claude
/// streams. Urgent signals (a hook saying a turn ended or started, a command's refresh) wait at most `urgent`.
public struct PollCoalescer: Sendable {
    public var burst: TimeInterval = 0.25
    public var urgent: TimeInterval = 0.05
    /// When the last poll started.
    public private(set) var lastPoll: Date = .distantPast
    /// When the next poll is already scheduled for, if one is.
    public private(set) var scheduled: Date?

    public init(burst: TimeInterval = 0.25, urgent: TimeInterval = 0.05) { self.burst = burst; self.urgent = urgent }

    public enum Decision: Equatable, Sendable {
        case pollNow
        /// Schedule a poll at this time.
        case pollAt(Date)
        /// A poll is already coming soon enough.
        case nothing
    }

    /// A change was seen at `now`.
    public mutating func signal(now: Date, urgent isUrgent: Bool = false) -> Decision {
        let at = max(now, lastPoll.addingTimeInterval(isUrgent ? urgent : burst))
        if let s = scheduled, s <= at { return .nothing }
        if at <= now { return .pollNow }
        scheduled = at
        return .pollAt(at)
    }

    /// A poll starts (whatever started it).
    public mutating func polled(at now: Date) {
        lastPoll = now
        scheduled = nil
    }
}
