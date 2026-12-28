import Foundation
import WatchProtocol

/// One Live Activity push: start, update or end, with `LiveLimits` as the content state.
public struct ActivityPush: Sendable, Equatable {
    public enum Event: String, Sendable { case start, update, end }
    /// Must match the iPhone's `ActivityAttributes` type name; push-to-start looks it up by name.
    public static let attributesType = "LimitsActivityAttributes"

    public var event: Event
    public var state: LiveLimits
    public var macName: String
    public var important: Bool
    public var now: Date
    /// The device the push is for, put in a start's attributes so the phone's Lock Screen buttons answer through
    /// the pairing with this Mac (`PushKey.device`).
    public var device: String?

    public init(event: Event, state: LiveLimits, macName: String, important: Bool, now: Date) {
        self.event = event; self.state = state; self.macName = macName; self.important = important; self.now = now
    }

    /// The activity shows as disconnected if nothing arrives for this long (the Mac asleep, quit or offline).
    public static let staleAfter: TimeInterval = LiveLimits.staleAfter

    /// The Mac's goodbye before it sleeps or quits: the latest numbers marked offline, sent at once.
    public static func offline(_ state: LiveLimits, reason: String, macName: String, now: Date) -> ActivityPush {
        ActivityPush(event: .update, state: state.goingOffline(reason), macName: macName, important: true, now: now)
    }

    /// The Mac said it is going away (sleep or quit).
    public var isOffline: Bool { state.offline != nil }

    /// When the phone should treat this content as out of date; nil for an end. A goodbye is stale at once, so even
    /// widget builds that don't know `LiveLimits.offline` show the Mac as offline straight away.
    public var staleDate: Date? {
        if event == .end { return nil }
        return isOffline ? now : now.addingTimeInterval(Self.staleAfter)
    }

    /// The push's `aps`, its state sealed for the phone with this key (`PushSeal`). A start's alert is the relay's.
    func aps(key: String) -> [String: Any]? {
        guard let sealed = state.sealed(key: key, macName: macName), let d = try? JSONEncoder().encode(sealed),
              let content = try? JSONSerialization.jsonObject(with: d) else { return nil }
        let t = Int(now.timeIntervalSince1970)
        var aps: [String: Any] = ["timestamp": t, "event": event.rawValue, "content-state": content]
        switch event {
        case .start:
            aps["attributes-type"] = Self.attributesType
            aps["input-push-token"] = 1   // iOS 18+: give the new activity a token for updates
            var attributes = ["macName": "Mac"]   // the real name is in the sealed state
            if let device { attributes[PushKey.device] = device }
            aps["attributes"] = attributes
        case .update:
            break
        case .end:
            aps["dismissal-date"] = t
        }
        if let staleDate { aps["stale-date"] = Int(staleDate.timeIntervalSince1970) }
        return aps
    }

    /// 10 sends now and counts against a budget; 5 is delivered when convenient and is free.
    public var priority: Int { important || event != .update ? 10 : 5 }
}

/// Decides when to start, update, restart and end each phone's Live Activity from the Mac's snapshots.
///
/// Updates are rationed: a change in an account's state or in the prompts waiting goes out at once; a percent that
/// crept up waits until `minorInterval` since the last send; and a quiet activity still gets a heartbeat, so it only
/// goes stale (and shows the Mac as offline) when the Mac stops sending. Heartbeats are priority 5, which Apple
/// doesn't count against the push budget; one every 5 minutes is 12 an hour. Activities live 8 hours, so one near
/// its end is replaced with a fresh one.
///
/// When the Mac sleeps or quits it sends each activity a last update marked offline (`goingOffline`) and then
/// holds back until `resume`, so a snapshot taken on the way down can't undo it. After waking, the next snapshot
/// goes out at once.
public final class LiveActivityDriver: @unchecked Sendable {
    public static let minorInterval: TimeInterval = 60
    /// Chats starting or finishing go out at high priority (a locked phone gets those at once), at most this often.
    public static let workInterval: TimeInterval = 30
    /// How long an activity lives at most.
    public static let lifetime: TimeInterval = 8 * 3600
    /// Well inside `ActivityPush.staleAfter`, so one late or dropped low-priority push doesn't show the Mac as offline.
    public static let heartbeat: TimeInterval = 5 * 60
    public static let rollover: TimeInterval = 7 * 3600 + 45 * 60
    public static let startRetry: TimeInterval = 10 * 60
    public static let appOpenWindow: TimeInterval = 90

    struct Sent { var state: LiveLimits; var at: Date }

    private let lock = NSLock()
    private var sent: [String: Sent] = [:]          // device id → last update sent to its current token
    private var startTried: [String: Date] = [:]
    private var suspended = false

    public init() {}

    /// The Mac is going to sleep or quitting: stops planning updates and returns the offline update for each running
    /// activity. Devices without a running activity, or that switched it off, get nothing.
    public func goingOffline(_ devices: [Device], _ limits: LiveLimits, reason: String, macName: String,
                             now: Date = Date()) -> [(deviceId: String, token: String, push: ActivityPush)] {
        lock.withLock {
            suspended = true
            return devices.compactMap { d in
                guard d.liveActivity == true, let token = d.activityToken else { return nil }
                let push = ActivityPush.offline(limits, reason: reason, macName: macName, now: now)
                sent[d.id] = Sent(state: push.state, at: now)
                return (d.id, token, push)
            }
        }
    }

    /// The Mac woke up: plan again, and send every activity the latest numbers on the next snapshot.
    public func resume() {
        lock.withLock {
            suspended = false
            sent = [:]
        }
    }

    public var isSuspended: Bool { lock.withLock { suspended } }

    /// What to send to this device now, if anything. Call with every snapshot.
    public func plan(for d: Device, _ limits: LiveLimits, macName: String, now: Date = Date()) -> [(token: String, push: ActivityPush)] {
        lock.withLock {
            guard !suspended else { return [] }
            guard d.liveActivity == true else {
                sent[d.id] = nil
                return d.activityToken.map { [($0, ActivityPush(event: .end, state: limits, macName: macName, important: true, now: now))] } ?? []
            }
            var out: [(String, ActivityPush)] = []
            var token = d.activityToken
            // Near the 8-hour cap: end this one and start a fresh one, when the phone gave us a way to.
            if let t = token, let started = d.activityStartedAt, now.timeIntervalSince(started) > Self.rollover,
               d.activityStartToken != nil, startTried[d.id].map({ now.timeIntervalSince($0) > Self.startRetry }) ?? true {
                out.append((t, ActivityPush(event: .end, state: limits, macName: macName, important: true, now: now)))
                token = nil
            }
            guard let token else {
                // While the app is open it starts its own; a remote start then would make a second one.
                let appOpen = d.lastSeenAt.map { now.timeIntervalSince($0) < Self.appOpenWindow } ?? false
                // One start is enough: its activity may be up without the app having run to say so, and another push
                // would put a second one next to it.
                let startPending = d.activityStartSentAt.map { now.timeIntervalSince($0) < Self.lifetime } ?? false
                guard !appOpen, !startPending, let start = d.activityStartToken,
                      startTried[d.id].map({ now.timeIntervalSince($0) > Self.startRetry }) ?? true else { return out }
                startTried[d.id] = now
                sent[d.id] = nil
                var push = ActivityPush(event: .start, state: limits, macName: macName, important: true, now: now)
                push.device = d.id
                out.append((start, push))
                return out
            }
            let last = sent[d.id]
            let age = last.map { now.timeIntervalSince($0.at) } ?? .infinity
            let important = last.map {
                Self.isImportant(from: $0.state, to: limits) || ($0.state.working != limits.working && age >= Self.workInterval)
            } ?? true
            let changed = last.map { $0.state.comparable != limits.comparable } ?? true
            guard important || (changed && age >= Self.minorInterval) || age >= Self.heartbeat else { return out }
            sent[d.id] = Sent(state: limits, at: now)
            out.append((token, ActivityPush(event: .update, state: limits, macName: macName, important: important, now: now)))
            return out
        }
    }

    /// The token was rejected or replaced: start over with the next one.
    public func forget(_ deviceId: String) {
        lock.withLock { sent[deviceId] = nil }
    }

    /// A state change, a prompt appearing, going or changing, an account joining or leaving, or a window crossing 90% or resetting.
    static func isImportant(from a: LiveLimits, to b: LiveLimits) -> Bool {
        guard a.prompts == b.prompts, a.asks == b.asks, a.accounts.map(\.id) == b.accounts.map(\.id) else { return true }
        for (x, y) in zip(a.accounts, b.accounts) {
            if x.state != y.state || x.limitedUntil != y.limitedUntil { return true }
            for (p, q) in [(x.five, y.five), (x.week, y.week)] {
                let p = p ?? 0, q = q ?? 0
                if (p < 90) != (q < 90) || q + 10 < p { return true }   // crossed 90%, or dropped (a reset)
            }
        }
        return false
    }
}
