import CryptoKit
import Foundation
import WatchProtocol

/// `userInfo` keys of a prompt push from a Mac on wire protocol 5 (all strings).
public enum PushLiveKey {
    public static let prompt = "livePrompt"
    public static let epoch = "liveEpoch"
    public static let seq = "liveSeq"
}

public struct PushNote: Sendable {
    public var category: String       // a PushCategory
    public var title: String
    public var body: String
    public var threadId: String?
    public var collapseId: String?
    public var userInfo: [String: String]
    /// Lets the phone's notification service rework it before it shows (option buttons for a question).
    public var mutableContent: Bool
    /// Arrives without a sound (`NotifyOption.sound` off).
    public var silent = false

    public init(category: String, title: String, body: String, threadId: String? = nil, collapseId: String? = nil,
                userInfo: [String: String] = [:], mutableContent: Bool = false) {
        self.category = category; self.title = String(title.prefix(120)); self.body = String(body.prefix(240))
        self.threadId = threadId; self.collapseId = collapseId.map { String($0.prefix(64)) }; self.userInfo = userInfo
        self.mutableContent = mutableContent
    }

    /// A pending prompt. Carries `chatId` and `promptId` so the phone can answer from the notification; a
    /// single-choice question also carries its text (`question`) and options (`option0`…`option3`), from which
    /// the phone's notification service makes one button per option. One collapse id per chat, so a chat's
    /// next prompt replaces its last one on the Lock Screen.
    ///
    /// `live` (wire protocol 5): the hub's epoch and the seq of the change that added the prompt. The note then
    /// also carries the prompt itself (`livePrompt`, its JSON, `detail` cut so the payload fits APNs' 4 KB also once sealed),
    /// `liveEpoch` and `liveSeq`, so the phone shows it before its socket is back and drops it once caught up.
    public static func prompt(_ p: PendingPrompt, account: String, live: (epoch: String, seq: UInt64)? = nil) -> PushNote {
        let category = PushCategory.of(p)
        var body: String
        if p.kind == .permission {
            body = "\(p.toolName): \(p.summary)" + (p.viewOnly == true ? " · answer in the terminal" : "")
        } else if p.isPlan {
            body = p.isAnswerable ? "Plan ready. Approve it or keep planning." : "Plan ready. Review it on the Mac."
        } else {
            body = p.summary
        }
        // Asked from inside a sub-agent: say which one ("Explore: Map the parser asks · Bash: …").
        if let agent = p.agent { body = agent + " asks · " + body }
        var info = ["chatId": p.chatId, "promptId": p.id, "profileId": p.profileId]
        if category == PushCategory.choice, let c = p.singleChoice {
            info["question"] = c.question
            for (i, label) in c.options.enumerated() { info["option\(i)"] = label }
        }
        var note = PushNote(category: category, title: account + " · " + p.chatTitle, body: body,
                            threadId: p.chatId, collapseId: Self.promptCollapseId(chat: p.chatId), userInfo: info,
                            mutableContent: category == PushCategory.choice)
        if let live {
            note.userInfo[PushLiveKey.epoch] = live.epoch
            note.userInfo[PushLiveKey.seq] = String(live.seq)
            if let json = note.fittingPromptJSON(p) { note.userInfo[PushLiveKey.prompt] = json }
        }
        return note
    }

    /// Longest sealed part an alert has room for under APNs' limit, next to the relay's own words.
    static let sealedLimit = 3800

    /// APNs refuses alert payloads over 4096 bytes; room is kept for the device and Mac ids added at send time.
    static let payloadLimit = 4096
    static let sendTimeRoom = 160

    /// The prompt's JSON, its `detail` shortened (then dropped) until the whole payload fits; nil if even that doesn't.
    func fittingPromptJSON(_ p: PendingPrompt) -> String? {
        let budget = Self.payloadLimit - Self.sendTimeRoom
        func fits(_ q: PendingPrompt) -> String? {
            guard let d = try? WireCoder.encoder.encode(q) else { return nil }
            let json = String(decoding: d, as: UTF8.self)
            var n = self
            n.userInfo[PushLiveKey.prompt] = json
            let whole = n.payload()
            return whole.count <= budget && PushSeal.sealedLength(whole) <= Self.sealedLimit - Self.sendTimeRoom * 2 ? json : nil
        }
        if let j = fits(p) { return j }
        var q = p
        var keep = (p.detail ?? "").count
        while keep > 0 {
            keep = keep * 2 / 3
            q.detail = keep > 0 ? String(p.detail!.prefix(keep)) + "…" : nil
            if let j = fits(q) { return j }
        }
        return nil
    }

    public static func promptCollapseId(chat: String) -> String { "prompt-" + chat }

    /// What gets sealed: the notification as the phone should show it (`NotificationService` puts it together).
    /// `extra` goes into `userInfo` next to the note's own keys (the device and Mac ids, `PushKey`).
    func payload(extra: [String: String] = [:]) -> Data {
        var aps: [String: Any] = ["alert": ["title": title, "body": body], "category": category]
        if !silent { aps["sound"] = "default" }
        if let threadId { aps["thread-id"] = threadId }
        if mutableContent { aps["mutable-content"] = 1 }
        var obj: [String: Any] = ["aps": aps]
        for (k, v) in userInfo.merging(extra, uniquingKeysWith: { a, _ in a }) { obj[k] = v }
        return (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data()
    }

    /// A silent push telling the phone these prompts were answered (or went away), so it removes their
    /// notifications: `{"aps":{"content-available":1},"clearPrompts":"id1,id2"}`.
    static func clearPayload(_ promptIds: [String]) -> Data {
        let obj: [String: Any] = ["aps": ["content-available": 1], "clearPrompts": promptIds.joined(separator: ",")]
        return (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data()
    }
}

/// Which prompts to push and which pushed ones to clear, from one snapshot to the next.
///
/// A prompt is pushed once, the first time it is seen, even if it drops out of a snapshot and comes back; ids are
/// remembered for a day. A prompt that was pending and no longer is gets cleared from the phone.
public struct PromptPushLedger: Sendable {
    public static let memory: TimeInterval = 24 * 3600

    private var seen: [String: Date] = [:]
    private var pending: Set<String> = []

    public init() {}

    public mutating func update(_ prompts: [PendingPrompt], now: Date = Date()) -> (push: [PendingPrompt], cleared: [String]) {
        seen = seen.filter { now.timeIntervalSince($0.value) < Self.memory }
        var push: [PendingPrompt] = []
        for p in prompts where seen[p.id] == nil {
            seen[p.id] = now
            push.append(p)
        }
        let ids = Set(prompts.map(\.id))
        let cleared = pending.subtracting(ids).sorted()
        pending = ids
        return (push, cleared)
    }
}

extension PushNote {
    /// Which of the relay's fixed texts Apple gets to see (`relay/src/push.ts`).
    var kind: String {
        if category.hasPrefix(PushCategory.prompt) { return "prompt" }
        if category == PushCategory.chat { return "chat" }
        if category == "TEST" { return "test" }
        return category == PushCategory.system ? "system" : "account"
    }

    /// The whole note sealed for this device. A prompt too long to seal goes without its live copy.
    func sealed(key: String, extra: [String: String]) -> String? {
        var n = self
        if PushSeal.sealedLength(n.payload(extra: extra)) > Self.sealedLimit { n.userInfo[PushLiveKey.prompt] = nil }
        return PushSeal.seal(n.payload(extra: extra), key: key, .note)
    }
}

/// Sends pushes through our relay, which holds Apple's push key: a Mac needs none, and no developer account.
///
/// What a push says is sealed with the iPhone's own key (`PushSeal`), so the relay and Apple see only that there is
/// one. An iPhone whose app is too old to have sent its key gets the relay's plain "A chat needs you".
public final class Pusher: @unchecked Sendable {
    /// Where to send: this Mac's room on the relay and the secret that proves it is this Mac.
    public struct Endpoint: Sendable, Equatable {
        public var url: URL
        var secret: String

        /// `relay`: the relay's address as in the config (`wss://…`).
        public init?(relay: String, identity: RelayIdentity) {
            guard var c = URLComponents(string: relay), let scheme = c.scheme, c.host != nil else { return nil }
            c.scheme = ["wss": "https", "ws": "http"][scheme] ?? scheme
            c.path = "/v1/push/" + identity.macId
            guard let url = c.url else { return nil }
            self.url = url; secret = identity.macSecret
        }
    }

    /// What became of a push.
    struct Outcome: Equatable {
        /// Apple's status, or 0 when Apple wasn't asked (no relay, no network, refused there).
        var status: Int
        var problem: String?
        /// Apple no longer knows the device token.
        var gone = false
        /// Leave Live Activity and silent pushes alone for this long.
        var pause: TimeInterval = 0
    }

    private let session: URLSession
    private let lock = NSLock()
    private var _endpoint: Endpoint?
    private var pausedUntil = Date.distantPast
    /// A device's token is no longer valid (410 Unregistered / BadDeviceToken).
    public var onInvalidToken: ((String) -> Void)?
    /// This Mac's stable id, added to every alert's `userInfo` with the device id (`PushKey`).
    public var macId: String?
    public internal(set) var lastError: String? {
        didSet { if let lastError, lastError != oldValue { onError?(lastError) } }
    }
    public var onError: ((String) -> Void)?
    /// When Apple last took a push.
    public private(set) var lastDeliveredAt: Date?

    public init(endpoint: Endpoint? = nil, session: URLSession = .shared) { _endpoint = endpoint; self.session = session }

    public var endpoint: Endpoint? {
        get { lock.withLock { _endpoint } }
        set { lock.withLock { if _endpoint != newValue { _endpoint = newValue; pausedUntil = .distantPast } } }
    }

    public var isConfigured: Bool { endpoint != nil }

    // MARK: Requests

    private func request(token: String?, environment: String?, _ fields: [String: Any?]) -> URLRequest? {
        guard let e = endpoint, let token, !token.isEmpty else { return nil }
        var body = fields.compactMapValues { $0 }
        body["token"] = token
        body["env"] = environment == "sandbox" ? "sandbox" : "production"
        var r = URLRequest(url: e.url, timeoutInterval: 20)
        r.httpMethod = "POST"
        r.setValue("Bearer " + e.secret, forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return r
    }

    func request(_ note: PushNote, to device: Device) -> URLRequest? {
        var note = note
        if !device.option(.sound) { note.silent = true }
        var extra = [PushKey.device: device.id]
        if let macId { extra[PushKey.mac] = macId }
        return request(token: device.apnsToken, environment: device.apnsEnvironment, [
            "type": "alert", "kind": note.kind,
            "sealed": device.pushKey.flatMap { note.sealed(key: $0, extra: extra) },
            "collapse": note.collapseId.map { PushSeal.blind($0, key: device.pushKey ?? device.id) },
        ])
    }

    /// Nil for an iPhone that can't open it yet.
    func clearRequest(_ promptIds: [String], to device: Device) -> URLRequest? {
        guard !promptIds.isEmpty, let key = device.pushKey,
              let sealed = PushSeal.seal(PushNote.clearPayload(promptIds), key: key, .note) else { return nil }
        return request(token: device.apnsToken, environment: device.apnsEnvironment, ["type": "background", "sealed": sealed])
    }

    /// Nil for an iPhone that can't open it yet: its limits never go out readable.
    func request(_ push: ActivityPush, token: String, to device: Device) -> URLRequest? {
        guard let key = device.pushKey, let aps = push.aps(key: key) else { return nil }
        return request(token: token, environment: device.apnsEnvironment,
                       ["type": "liveactivity", "priority": push.priority, "aps": aps])
    }

    // MARK: Sending

    public func send(_ note: PushNote, to device: Device) {
        guard let r = request(note, to: device) else { return }
        deliver(r) { [weak self] in if $0.gone { self?.onInvalidToken?(device.id) } }
    }

    /// Removes these prompts' notifications from the phone (a background push: best effort, iOS may hold it back).
    public func sendClear(promptIds: [String], to device: Device) {
        guard !isPaused, let r = clearRequest(promptIds, to: device) else { return }
        deliver(r) { [weak self] in if $0.gone { self?.onInvalidToken?(device.id) } }
    }

    /// Sends a Live Activity push. `gone` runs when Apple says the token is no longer valid. `done` runs once with
    /// Apple's status, or 0 when the push didn't get to Apple.
    public func send(_ push: ActivityPush, token: String, to device: Device, gone: @escaping @Sendable () -> Void,
                     done: (@Sendable (Int) -> Void)? = nil) {
        guard !isPaused, let r = request(push, token: token, to: device) else { done?(0); return }
        deliver(r) { o in
            if o.gone { gone() }
            done?(o.status)
        }
    }

    private var isPaused: Bool { lock.withLock { Date() < pausedUntil } }

    private func deliver(_ r: URLRequest, _ then: @escaping @Sendable (Outcome) -> Void) {
        session.dataTask(with: r) { [weak self] data, resp, err in
            let o = Self.outcome(http: (resp as? HTTPURLResponse)?.statusCode, body: data, error: err)
            if let self {
                if o.pause > 0 { lock.withLock { self.pausedUntil = Date().addingTimeInterval(o.pause) } }
                if o.status == 200 { lastDeliveredAt = Date(); lastError = nil } else { lastError = o.problem }
            }
            then(o)
        }.resume()
    }

    static func outcome(http: Int?, body: Data?, error: Error?) -> Outcome {
        guard let http else { return Outcome(status: 0, problem: "Push didn't reach the relay: \(error?.localizedDescription ?? "no answer")") }
        let obj = body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        let reason = obj?["reason"] as? String
        switch http {
        case 200:
            guard let status = obj?["status"] as? Int else { return Outcome(status: 0, problem: "Push: the relay's answer can't be read") }
            if status == 200 { return Outcome(status: 200) }
            let gone = status == 410 || reason == "BadDeviceToken" || reason == "Unregistered"
            return Outcome(status: status, problem: "Apple refused a push: \(reason ?? "HTTP \(status)")", gone: gone,
                           pause: status == 429 || status >= 500 ? 30 : 0)
        case 404, 503: return Outcome(status: 0, problem: "The relay can't send notifications yet", pause: 300)
        case 401: return Outcome(status: 0, problem: "The relay doesn't recognize this Mac", pause: 300)
        case 429: return Outcome(status: 0, problem: "Too many notifications in a minute; the relay held some back", pause: 30)
        default: return Outcome(status: 0, problem: "Push failed: \(reason ?? "HTTP \(http)")", pause: 30)
        }
    }
}
