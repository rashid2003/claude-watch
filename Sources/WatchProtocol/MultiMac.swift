import Foundation

// One iPhone, several Macs. Every Mac speaks the same protocol with its own ids ("default", "account-1",
// "terminal:claude-1" exist on every Mac), so the phone tags the ids of all but its first Mac with that Mac's
// pairing key before merging their snapshots, and strips the tag again when a command goes back to the Mac.
// The first Mac's ids stay as they are: a phone with one Mac sees exactly what it saw before, and anything
// that arrives without a Mac (older push payloads, older Live Activities) belongs to the first Mac.

/// Tags an id with the Mac it belongs to: `\u{1F}<key>\u{1E}<raw id>`. The markers are control characters that
/// never occur in an id, so a tag survives being glued into a longer id (`"profile:" + id`, a retry item's
/// `sessionId@time`, a chat location's `profile/account/org`) and is still found and removed there.
public enum MacScope {
    static let open: Character = "\u{1F}"
    static let close: Character = "\u{1E}"

    /// `raw` tagged with `key`; nil `key` (the first Mac) leaves it as it is. An id already tagged is left alone.
    public static func scope(_ raw: String, _ key: String?) -> String {
        guard let key, !key.isEmpty, !raw.contains(open) else { return raw }
        return String(open) + key + String(close) + raw
    }

    public static func scope(_ raw: String?, _ key: String?) -> String? { raw.map { scope($0, key) } }

    /// The Mac an id was tagged with; nil for the first Mac's (untagged) ids.
    public static func mac(_ id: String) -> String? {
        guard let start = id.firstIndex(of: open) else { return nil }
        let rest = id[id.index(after: start)...]
        guard let end = rest.firstIndex(of: close) else { return nil }
        let key = String(rest[..<end])
        return key.isEmpty ? nil : key
    }

    /// The id as the Mac knows it: every tag removed.
    public static func raw(_ id: String) -> String {
        guard id.contains(open) else { return id }
        var out = ""
        var inTag = false
        for ch in id {
            if ch == open { inTag = true; continue }
            if inTag { if ch == close { inTag = false }; continue }
            out.append(ch)
        }
        return out
    }
}

/// Keys a Mac adds to every push's `userInfo` (and a Live Activity's attributes), so the phone acts on the
/// right Mac: the device id that Mac gave this phone, and the Mac's own id. Older Macs send neither; the phone
/// then uses its first Mac.
public enum PushKey {
    public static let device = "deviceId"
    public static let mac = "macId"
}

/// Which paired Mac something belongs to. `keys` are the pairings' keys (the device id each Mac gave this
/// phone), in the phone's order; the first one is the Mac whose ids aren't tagged.
public enum MacRoute {
    /// The pairing key that owns `id`: its tag, or the first Mac's for an untagged id.
    public static func key(for id: String, keys: [String]) -> String? {
        MacScope.mac(id) ?? keys.first
    }

    /// The tag to put on ids from the Mac with `key`: nil for the first Mac.
    public static func tag(for key: String, keys: [String]) -> String? {
        keys.first == key ? nil : key
    }

    /// A raw id that came with a pairing key (a push from a Mac, a Live Activity's), tagged for the phone's lists.
    /// No key, or the first Mac's, leaves it untagged.
    public static func scope(_ raw: String, device: String?, keys: [String]) -> String {
        guard let device, !device.isEmpty else { return raw }
        return MacScope.scope(raw, tag(for: device, keys: keys))
    }

    /// Whether a notification is about this chat (`chat` as the phone's lists know it, tagged for its Mac).
    public static func notification(_ info: [AnyHashable: Any], isAbout chat: String, keys: [String]) -> Bool {
        guard let raw = info["chatId"] as? String else { return false }
        if info["scoped"] as? Bool == true { return raw == chat }   // the app's own notes carry the id tagged already
        return scope(raw, device: info[PushKey.device] as? String, keys: keys) == chat
    }

    /// One of the relay's plain "A chat needs you" notes, which couldn't be opened: it doesn't say which chat.
    public static func isPlain(notification info: [AnyHashable: Any]) -> Bool {
        info["chatId"] == nil && info["profileId"] == nil && info[PushKey.device] == nil
    }

    /// What identifies a pairing when deciding whether a new one replaces an old one.
    public struct Identity: Equatable, Sendable {
        public var deviceId: String
        /// The Mac's stable id (`BridgeStatus.macId`), nil until the Mac said it.
        public var macId: String?
        /// The relay room, which is also stable per Mac.
        public var relayRoom: String?
        public init(deviceId: String, macId: String?, relayRoom: String?) {
            self.deviceId = deviceId; self.macId = macId; self.relayRoom = relayRoom
        }
    }

    /// The pairing a new one replaces: the same Mac paired again (same Mac id or relay room), or the same device id.
    public static func replaced(by new: Identity, in list: [Identity]) -> Int? {
        if let i = list.firstIndex(where: { $0.deviceId == new.deviceId }) { return i }
        if let m = new.macId, let i = list.firstIndex(where: { $0.macId == m }) { return i }
        if let r = new.relayRoom, let i = list.firstIndex(where: { $0.relayRoom == r }) { return i }
        return nil
    }
}

extension Snapshot {
    /// Every id tagged with `key` (nil: unchanged). Names, titles and folders stay as they are.
    public func scoped(_ key: String?) -> Snapshot {
        guard let key, !key.isEmpty else { return self }
        func s(_ id: String) -> String { MacScope.scope(id, key) }
        func s(_ id: String?) -> String? { MacScope.scope(id, key) }
        func loc(_ l: ChatLocation) -> ChatLocation {
            var l = l
            l.profileId = s(l.profileId)
            l.accountUuid = s(l.accountUuid)
            return l
        }
        func session(_ x: SessionStatus) -> SessionStatus {
            var x = x
            x.info.id = s(x.info.id)
            x.info.cliSessionId = s(x.info.cliSessionId)
            x.info.priorCliSessionIds = x.info.priorCliSessionIds.map(s)
            x.info.profileId = s(x.info.profileId)
            x.info.accountUuid = s(x.info.accountUuid)
            return x
        }
        var out = self
        out.accounts = accounts.map { a in
            var a = a
            a.profile.id = s(a.profile.id)
            a.memberProfileIds = a.memberProfileIds.map(s)
            a.accountUuid = s(a.accountUuid)
            a.sessions = a.sessions.map(session)
            return a
        }
        out.queue = queue.map { q in
            var q = q
            q.sessionId = s(q.sessionId)
            q.cliSessionId = s(q.cliSessionId)
            q.profileId = s(q.profileId)
            return q
        }
        out.moves = moves.map { m in
            var m = m
            m.id = s(m.id)
            m.sessionId = s(m.sessionId)
            m.from = loc(m.from)
            m.to = loc(m.to)
            m.undoOf = s(m.undoOf)
            return m
        }
        out.locations = locations.map(loc)
        out.profiles = profiles.map { p in
            var p = p
            p.id = s(p.id)
            return p
        }
        out.prompts = prompts.map { p in
            var p = p
            p.id = s(p.id)
            p.chatId = s(p.chatId)
            p.profileId = s(p.profileId)
            return p
        }
        out.replies = replies.map { r in
            var r = r
            r.id = s(r.id)
            r.chatId = s(r.chatId)
            return r
        }
        out.drafts = Dictionary(drafts.map { (s($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
        out.hiddenAccounts = hiddenAccounts.map { h in
            var h = h
            h.id = s(h.id)
            return h
        }
        out.scheduled = scheduled.map { c in
            var c = c
            c.chatId = s(c.chatId)
            c.profileId = s(c.profileId)
            return c
        }
        if var n = newChat {
            n.cliDirs = n.cliDirs.map { d in
                var d = d
                d.id = s(d.id)
                d.accountUuid = s(d.accountUuid)
                return d
            }
            out.newChat = n
        }
        return out
    }

    /// Several Macs' snapshots (already `scoped`) as one: every list joined, accounts in `ProfileOrder` across
    /// Macs, chats by recency (`sessions` sorts them), prompts oldest first. Nil for no snapshots; one is returned
    /// as it is (apart from `ordered`).
    public static func merged(_ parts: [Snapshot]) -> Snapshot? {
        guard var out = parts.first else { return nil }
        guard parts.count > 1 else { return out.ordered() }
        for p in parts.dropFirst() {
            out.at = max(out.at, p.at)
            out.accounts += p.accounts
            out.queue += p.queue
            out.moves += p.moves
            out.locations += p.locations
            out.profiles += p.profiles
            out.prompts += p.prompts
            out.replies += p.replies
            out.drafts.merge(p.drafts) { a, _ in a }
            out.hiddenAccounts += p.hiddenAccounts
            out.scheduled += p.scheduled
            out.engineOwner = out.engineOwner && p.engineOwner
            out.scanning = out.scanning || p.scanning
            if let l = p.systemLevel { out.systemLevel = max(out.systemLevel ?? l, l) }
            switch (out.newChat, p.newChat) {
            case (nil, let n?): out.newChat = n
            case (var a?, let b?):
                // One new-chat sheet for every Mac: any Mac's CLI dirs. Run-command and the terminal app are per
                // Mac (each Mac's own screen reads its own snapshot).
                a.cliFound = a.cliFound || b.cliFound
                a.cliDirs += b.cliDirs
                out.newChat = a
            default: break
            }
        }
        out.prompts.sort { $0.at < $1.at }
        return out.ordered()
    }
}

extension Job {
    /// The job with its ids tagged like the snapshot of the Mac it came from.
    public func scoped(_ key: String?) -> Job {
        guard key != nil else { return self }
        var j = self
        j.id = MacScope.scope(id, key)
        j.target = MacScope.scope(target, key)
        return j
    }
}
