import CryptoKit
import Foundation
#if os(iOS)
import Security
#endif

/// Seals what a push says, so our relay and Apple pass it on without being able to read it.
///
/// The iPhone makes the key and gives it to its Macs over the encrypted connection (`DeviceRegistration.pushKey`).
/// Sealed: base64 of `0x01 ‖ nonce ‖ ciphertext ‖ tag`, ChaCha20-Poly1305 over the zlib-compressed content.
public enum PushSeal {
    /// Where the sealed part sits, in an alert's payload and in a Live Activity's content state.
    public static let field = "sealed"

    /// Bound to the ciphertext, so one kind of push can't be passed off as another.
    public enum Purpose: String, Sendable {
        case note, activity
        var aad: Data { Data(("session-watch push v1 " + rawValue).utf8) }
    }

    static let version: UInt8 = 1

    public static func newKey() -> String { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }.base64EncodedString() }

    static func symmetric(_ key: String) -> SymmetricKey? {
        guard let d = Data(base64Encoded: key), d.count == 32 else { return nil }
        return SymmetricKey(data: d)
    }

    public static func isKey(_ key: String) -> Bool { symmetric(key) != nil }

    private static func pack(_ d: Data) -> Data { (try? (d as NSData).compressed(using: .zlib) as Data) ?? d }

    public static func seal(_ plain: Data, key: String, _ purpose: Purpose) -> String? {
        guard let k = symmetric(key),
              let box = try? ChaChaPoly.seal(pack(plain), using: k, authenticating: purpose.aad) else { return nil }
        return (Data([version]) + box.combined).base64EncodedString()
    }

    public static func open(_ sealed: String, key: String, _ purpose: Purpose) -> Data? {
        guard let k = symmetric(key), let d = Data(base64Encoded: sealed), d.first == version,
              let box = try? ChaChaPoly.SealedBox(combined: d.dropFirst()),
              let packed = try? ChaChaPoly.open(box, using: k, authenticating: purpose.aad) else { return nil }
        return try? (packed as NSData).decompressed(using: .zlib) as Data
    }

    /// How many characters `plain` takes once sealed.
    public static func sealedLength(_ plain: Data) -> Int { (pack(plain).count + 29 + 2) / 3 * 4 }

    /// A collapse id that groups pushes without naming the chat to the relay or Apple.
    public static func blind(_ id: String, key: String) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data(id.utf8), using: SymmetricKey(data: Data(key.utf8)))
        return mac.prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

extension LiveLimits {
    /// What goes in a pushed Live Activity: only the time, and everything else sealed.
    public func sealed(key: String, macName: String) -> LiveLimits? {
        var full = self
        full.mac = String(macName.prefix(60))
        full.sealed = nil
        guard let d = try? JSONEncoder().encode(full), let s = PushSeal.seal(d, key: key, .activity) else { return nil }
        var shell = LiveLimits(accounts: [], updated: updated)
        shell.sealed = s
        return shell
    }

    /// The content of a pushed state; one that isn't sealed (the app's own update) as it is. When it can't be
    /// opened it stays sealed (`sealed` not nil) and the widget says to open the app.
    public func opened(key: String?) -> LiveLimits {
        guard let sealed, let key, let d = PushSeal.open(sealed, key: key, .activity),
              let full = try? JSONDecoder().decode(LiveLimits.self, from: d) else { return self }
        return full
    }
}

#if os(iOS)
/// This iPhone's push key, in the Keychain group the app shares with its widgets and notification service.
public enum PhonePushKey {
    private static let lock = NSLock()
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "dev.lajward.SessionWatch.push",
         kSecAttrAccount as String: "key",
         kSecAttrAccessGroup as String: "6W5NJUTUCV.dev.lajward.SessionWatch.shared"]
    }

    public static func load() -> String? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        let key = String(decoding: d, as: UTF8.self)
        return PushSeal.isKey(key) ? key : nil
    }

    /// The key, made the first time. Nil when the Keychain won't have it (before the first unlock): never a key that
    /// isn't stored, which the notification service couldn't use. Only the app calls it.
    public static func loadOrCreate() -> String? {
        lock.withLock {
            if let k = load() { return k }
            var add = query
            add[kSecValueData as String] = Data(PushSeal.newKey().utf8)
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
            return load()
        }
    }
}

extension LiveLimits {
    public var opened: LiveLimits { sealed == nil ? self : opened(key: PhonePushKey.load()) }
}
#endif
