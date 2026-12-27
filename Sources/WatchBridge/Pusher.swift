import CryptoKit
import Foundation
import Security
import WatchProtocol

/// An APNs auth key (.p8) plus its ids, kept in the Keychain.
public struct APNsKey: Codable, Sendable, Equatable {
    public var keyId: String
    public var teamId: String
    public var pem: String
    public var topic: String          // the iPhone app's bundle id

    public init(keyId: String, teamId: String, pem: String, topic: String) {
        self.keyId = keyId; self.teamId = teamId; self.pem = pem; self.topic = topic
    }

    static let service = "claude-watch-apns"

    /// The key, or why there is none: never added, or macOS wouldn't hand it over.
    public static func load() -> (key: APNsKey?, problem: String?) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: "key", kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return (nil, "no push key added") }
        guard status == errSecSuccess, let d = out as? Data else {
            let why = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
            return (nil, "macOS didn't let Session Watch read its push key (\(why))")
        }
        guard let key = try? JSONDecoder().decode(APNsKey.self, from: d) else { return (nil, "the saved push key can't be read") }
        return (key, nil)
    }

    /// `access`: who may read the item without a prompt (the CLI writes it, the app reads it at launch).
    @discardableResult
    public func save(access: SecAccess? = nil) -> Bool {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service,
                                   kSecAttrAccount as String: "key"]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = try? JSONEncoder().encode(self)
        add[kSecAttrLabel as String] = "claude-watch APNs key \(keyId)"
        if let access { add[kSecAttrAccess as String] = access }
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    public func signingKey() throws -> P256.Signing.PrivateKey { try P256.Signing.PrivateKey(pemRepresentation: pem) }
}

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
    /// also carries the prompt itself (`livePrompt`, its JSON, `detail` cut so the payload fits APNs' 4 KB),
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
            return n.payload().count <= budget ? json : nil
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

    /// `extra` goes into `userInfo` next to the note's own keys (the device and Mac ids, `PushKey`).
    func payload(extra: [String: String] = [:]) -> Data {
        var aps: [String: Any] = ["alert": ["title": title, "body": body], "sound": "default", "category": category]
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

/// Sends alerts straight to Apple's push service with token auth. No server of ours involved.
public final class Pusher: @unchecked Sendable {
    public var key: APNsKey?
    let session: URLSession
    private let lock = NSLock()
    private var cachedJWT: (token: String, at: Date)?
    /// A device's token is no longer valid (410 Unregistered / BadDeviceToken).
    public var onInvalidToken: ((String) -> Void)?
    /// This Mac's stable id, added to every alert's `userInfo` with the device id (`PushKey`).
    public var macId: String?
    public internal(set) var lastError: String? {
        didSet { if let lastError, lastError != oldValue { onError?(lastError) } }
    }
    public var onError: ((String) -> Void)?
    /// Why there is no key.
    public private(set) var keyProblem: String?

    public func loadKey() { (key, keyProblem) = APNsKey.load() }

    /// Starts using a key that was just added.
    public func use(_ k: APNsKey) {
        lock.withLock { cachedJWT = nil }
        key = k; keyProblem = nil; lastError = nil
    }
    /// When Apple last took a push.
    public private(set) var lastDeliveredAt: Date?

    func delivered() { lastDeliveredAt = Date(); lastError = nil }

    /// Signs anew next time when Apple refused the provider token.
    func dropRejectedJWT(_ reason: String?) {
        if reason == "ExpiredProviderToken" || reason == "InvalidProviderToken" { lock.withLock { cachedJWT = nil } }
    }

    public init(key: APNsKey?, session: URLSession = .shared) { self.key = key; self.session = session }

    public var isConfigured: Bool { key != nil }

    static func b64url(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Provider token, reused for 50 minutes (Apple rejects tokens older than an hour).
    public func jwt(now: Date = Date()) throws -> String {
        try lock.withLock {
            if let c = cachedJWT, now.timeIntervalSince(c.at) < 3000 { return c.token }
            guard let key else { throw WireError("No APNs key") }
            let header = try JSONSerialization.data(withJSONObject: ["alg": "ES256", "kid": key.keyId], options: [.sortedKeys])
            let claims = try JSONSerialization.data(withJSONObject: ["iss": key.teamId, "iat": Int(now.timeIntervalSince1970)],
                                                    options: [.sortedKeys])
            let input = Self.b64url(header) + "." + Self.b64url(claims)
            let sig = try key.signingKey().signature(for: Data(input.utf8))
            let token = input + "." + Self.b64url(sig.rawRepresentation)
            cachedJWT = (token, now)
            return token
        }
    }

    public func send(_ note: PushNote, to device: Device) {
        guard let key, let token = device.apnsToken, !token.isEmpty else { return }
        let host = device.apnsEnvironment == "sandbox" ? "api.sandbox.push.apple.com" : "api.push.apple.com"
        guard let url = URL(string: "https://\(host)/3/device/\(token)"), let jwt = try? jwt() else {
            lastError = "Couldn't sign the push token; check the APNs key"
            return
        }
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.setValue("bearer \(jwt)", forHTTPHeaderField: "authorization")
        r.setValue(key.topic, forHTTPHeaderField: "apns-topic")
        r.setValue("alert", forHTTPHeaderField: "apns-push-type")
        r.setValue("10", forHTTPHeaderField: "apns-priority")
        if let c = note.collapseId { r.setValue(c, forHTTPHeaderField: "apns-collapse-id") }
        var extra = [PushKey.device: device.id]
        if let macId { extra[PushKey.mac] = macId }
        r.httpBody = note.payload(extra: extra)
        deliver(r, device: device)
    }

    /// Removes these prompts' notifications from the phone (a background push: best effort, iOS may hold it back).
    public func sendClear(promptIds: [String], to device: Device) {
        guard !promptIds.isEmpty, let r = clearRequest(promptIds, token: device.apnsToken ?? "",
                                                       environment: device.apnsEnvironment) else { return }
        deliver(r, device: device)
    }

    func clearRequest(_ promptIds: [String], token: String, environment: String?) -> URLRequest? {
        guard let key, !token.isEmpty else { return nil }
        let host = environment == "sandbox" ? "api.sandbox.push.apple.com" : "api.push.apple.com"
        guard let url = URL(string: "https://\(host)/3/device/\(token)"), let jwt = try? jwt() else { return nil }
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.setValue("bearer \(jwt)", forHTTPHeaderField: "authorization")
        r.setValue(key.topic, forHTTPHeaderField: "apns-topic")
        r.setValue("background", forHTTPHeaderField: "apns-push-type")
        r.setValue("5", forHTTPHeaderField: "apns-priority")
        r.httpBody = PushNote.clearPayload(promptIds)
        return r
    }

    private func deliver(_ r: URLRequest, device: Device) {
        session.dataTask(with: r) { [weak self] data, resp, err in
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200 { self?.delivered(); return }
            let reason = data.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }?["reason"] as? String
            self?.lastError = "Push failed: \(reason ?? err?.localizedDescription ?? "HTTP \(status)")"
            if status == 410 || reason == "BadDeviceToken" || reason == "Unregistered" { self?.onInvalidToken?(device.id) }
            self?.dropRejectedJWT(reason)
        }.resume()
    }
}
