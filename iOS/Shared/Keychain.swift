import Foundation
import Security
import WatchProtocol

/// What pairing leaves on the phone: where the Mac is and the bearer token it handed out.
struct Credentials: Codable, Equatable, Sendable {
    /// Candidate base URLs in the order they should be tried (the last one that worked first).
    var baseURLs: [URL]
    var token: String
    var deviceId: String
    var macName: String
    /// The Mac's relay room and key, when it was paired with the relay on (QR v2).
    var relay: RelayInfo?
    /// How to reach the Mac; nil = `ConnectVia.preferred` (the relay).
    var via: ConnectVia?
    /// The Mac's stable id (`BridgeStatus.macId`), learned when pairing or on the first connection (older Macs: nil).
    var macId: String?
    /// What the user renamed this Mac to on the phone; nil shows the Mac's own name.
    var nickname: String?

    /// Identifies the pairing on this phone: the device id this Mac gave it (unique per pairing). Ids from every Mac
    /// but the first are tagged with it (`MacScope`), and pushes name it (`PushKey.device`).
    var key: String { deviceId }
    var displayName: String { nickname.flatMap { $0.isEmpty ? nil : $0 } ?? macName }
    var identity: MacRoute.Identity { MacRoute.Identity(deviceId: deviceId, macId: macId, relayRoom: relay?.macId) }
}

/// Direct = Tailscale / local network to the Mac's bridge; relay = through relay.swatch.lajward.dev.
enum ConnectVia: String, Codable, CaseIterable, Sendable {
    case relay, auto, direct

    /// The relay unless the user picked otherwise; Tailscale is opt-in.
    static let preferred: ConnectVia = .relay
}

/// The pairings, stored as JSON in one generic-password item (a list: one per Mac, the first is the "first Mac" of
/// `MacScope`). Readable after the first unlock so notification actions work while the phone is locked; never synced
/// or backed up to other devices. The items live in the app's own access group (`<team>.dev.lajward.SessionWatch`);
/// the widget extension lists that group in its entitlements too, so Lock Screen buttons answer prompts with the
/// same pairings.
///
/// Builds before several Macs kept one pairing under the account "pairing". The list is read from there the first
/// time (nothing to pair again), and the first Mac keeps being written there too, so going back to an older build
/// still finds its Mac.
enum Keychain {
    private static let service = "dev.lajward.SessionWatch"
    private static let legacyAccount = "pairing"
    private static let listAccount = "pairings"

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    private static func read(_ account: String) -> Data? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    @discardableResult
    private static func write(_ data: Data, _ account: String) -> Bool {
        let attrs: [String: Any] = [kSecValueData as String: data,
                                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(query(account) as CFDictionary, attrs as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var add = query(account)
        add.merge(attrs) { $1 }
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    /// Every pairing, first Mac first; an older build's single pairing reads as a list of one.
    static func loadAll() -> [Credentials] {
        if let data = read(listAccount), let list = try? JSONDecoder().decode([Credentials].self, from: data) {
            return list
        }
        guard let data = read(legacyAccount), let one = try? JSONDecoder().decode(Credentials.self, from: data) else { return [] }
        return [one]
    }

    /// Writes an older build's single pairing as the list, once. Only the app calls it: an extension writing would
    /// land the item in its own default access group.
    static func migrate() {
        guard read(listAccount) == nil, let data = read(legacyAccount),
              let one = try? JSONDecoder().decode(Credentials.self, from: data) else { return }
        saveAll([one])
    }

    /// The first Mac's pairing.
    static func load() -> Credentials? { loadAll().first }

    /// The pairing with this key (`Credentials.key`); nil (an older push, Live Activity) is the first Mac.
    static func load(key: String?) -> Credentials? {
        let all = loadAll()
        guard let key else { return all.first }
        return all.first { $0.key == key }
    }

    @discardableResult
    static func saveAll(_ list: [Credentials]) -> Bool {
        guard let data = try? JSONEncoder().encode(list) else { return false }
        let ok = write(data, listAccount)
        if let first = list.first, let one = try? JSONEncoder().encode(first) {
            write(one, legacyAccount)
        } else {
            SecItemDelete(query(legacyAccount) as CFDictionary)
        }
        return ok
    }

    /// Stores what changed in one pairing (found by key). One that was removed meanwhile stays removed.
    @discardableResult
    static func save(_ c: Credentials) -> Bool {
        var all = loadAll()
        guard let i = all.firstIndex(where: { $0.key == c.key }) else { return false }
        all[i] = c
        return saveAll(all)
    }

    static func delete() {
        SecItemDelete(query(listAccount) as CFDictionary)
        SecItemDelete(query(legacyAccount) as CFDictionary)
    }
}
