import Foundation
import QuartzCore
import WatchProtocol

/// Demo-only speed check for the chat screen (`-demo -demoLong 1500 -demoOpen chat:<id> -demoPerf 1`): streams a
/// reply into the open chat, then scrolls the whole transcript, and prints frame times ("PERF …" on stdout).
/// Frame times come from a display link, so they count everything the main thread did between frames.
@MainActor
enum DevPerf {
    static let scrollTo = Notification.Name("DevPerf.scrollTo")

    /// To stderr, unbuffered, so `simctl launch --console` shows it at once.
    nonisolated static func log(_ s: String) {
        FileHandle.standardError.write(Data((s + "\n").utf8))
    }

    /// `-demoPerf huge`: scrolls to the longest reply loaded and stays there (for a screenshot); anything else runs
    /// the timing.
    static func run(_ store: RemoteStore, mode: String) async {
        try? await Task.sleep(for: .seconds(4))   // the chat is open and settled
        if mode == "older" {   // to the top: "load earlier" fires; the rows on screen should stay put
            let before = store.messages.count
            NotificationCenter.default.post(name: scrollTo, object: "top")
            DevPerf.log("PERF older top messages=\(before)")
            while store.messages.count == before { try? await Task.sleep(for: .milliseconds(100)) }
            DevPerf.log("PERF older loaded messages=\(store.messages.count)")
            try? await Task.sleep(for: .seconds(3))
            NotificationCenter.default.post(name: scrollTo, object: "end")   // back to the end: the window shrinks again
            try? await Task.sleep(for: .seconds(1.5))
            DevPerf.log("PERF older end messages=\(store.messages.count)")
            return
        }
        if mode == "huge" {
            if let m = store.messages.max(by: { $0.text.utf16.count < $1.text.utf16.count }) {
                DevPerf.log("PERF huge id=\(m.id) chars=\(m.text.utf16.count)")
                NotificationCenter.default.post(name: scrollTo, object: m.id)
                try? await Task.sleep(for: .seconds(1))
                NotificationCenter.default.post(name: scrollTo, object: m.id)   // again, once the rows above are measured
            }
            return
        }
        let rows = store.messages.count
        DevPerf.log("PERF start messages=\(rows)")

        // 1. A reply streaming in: 150 updates, ~30 a second, each a little longer.
        let stream = await FrameProbe.measure {
            var text = ""
            for step in 0..<150 {
                text += step % 20 == 19 ? "\n\n" : "Streaming word \(step) of the reply with `code` and **bold**. "
                store.demoAppend(ChatMessage(id: "perf-stream", kind: .assistant, at: Date(), text: text))
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
        DevPerf.log("PERF stream " + stream.summary)

        // 2. Scrolling: from the end to the top of what's loaded and back, a few rows a frame.
        let ids = store.messages.filter { $0.kind == .user }.map(\.id)
        let sweep = await FrameProbe.measure {
            for id in ids.reversed() + ids {
                NotificationCenter.default.post(name: scrollTo, object: id)
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
        DevPerf.log("PERF sweep targets=\(ids.count * 2) " + sweep.summary)
        NotificationCenter.default.post(name: scrollTo, object: "bottom")
        DevPerf.log("PERF done")
    }
}

/// Frame intervals from a display link while `work` runs.
@MainActor
final class FrameProbe: NSObject {
    struct Report {
        var frames: Int, seconds: Double, avg: Double, p95: Double, worst: Double, hitches: Int, hitchMs: Double
        /// Share of the time the main thread was busy (not waiting in its run loop).
        var busy: Double = 0
        var summary: String {
            String(format: "frames=%d secs=%.2f fps=%.1f avg=%.1fms p95=%.1fms worst=%.1fms hitches(>25ms)=%d hitchTime=%.0fms mainBusy=%.0f%%",
                   frames, seconds, Double(frames) / max(seconds, 0.001), avg, p95, worst, hitches, hitchMs, busy * 100)
        }
    }

    private var stamps: [CFTimeInterval] = []

    @objc private func tick(_ link: CADisplayLink) { stamps.append(link.timestamp) }

    static func measure(_ work: () async -> Void) async -> Report {
        let probe = FrameProbe()
        let link = CADisplayLink(target: probe, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        // Busy time: from waking up to going back to sleep, each run-loop pass.
        nonisolated(unsafe) var awake = CACurrentMediaTime(), busy = 0.0
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue,
                                                          true, 0) { _, activity in
            let now = CACurrentMediaTime()
            if activity == .afterWaiting { awake = now } else { busy += now - awake }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        let t0 = CACurrentMediaTime()
        await work()
        try? await Task.sleep(for: .milliseconds(300))   // let the last frames land
        link.invalidate()
        CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
        let secs = CACurrentMediaTime() - t0
        let dts = zip(probe.stamps.dropFirst(), probe.stamps).map { ($0 - $1) * 1000 }.sorted()
        guard !dts.isEmpty else { return Report(frames: 0, seconds: secs, avg: 0, p95: 0, worst: 0, hitches: 0, hitchMs: 0) }
        let avg = dts.reduce(0, +) / Double(dts.count)
        let p95 = dts[min(dts.count - 1, Int(Double(dts.count) * 0.95))]
        let hitchy = dts.filter { $0 > 25 }
        return Report(frames: dts.count, seconds: secs, avg: avg, p95: p95, worst: dts.last ?? 0,
                      hitches: hitchy.count, hitchMs: hitchy.reduce(0) { $0 + ($1 - 16.7) }, busy: busy / secs)
    }
}
