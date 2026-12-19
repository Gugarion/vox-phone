import Foundation
import Security

/// The pairing (the PC's address, the key and the device name) as one Keychain item, readable after the first unlock,
/// this device only. Compiled into the app and the notification extension.
///
/// Both targets have the Keychain access group `<team>.<bundle id>.shared` first in their `keychain-access-groups`, and
/// an item added without a group goes to the first one, so the extension reads what the app writes (vox record 0010).
/// Builds before that kept the key in the app's own group and the address and name in the app's settings: the app
/// moves them over once (`load(migrate: true)`), so nobody pairs again.
enum PairingKeychain {
    private static let service = "voxlink.router"
    private static let account = "pairing"

    // Where builds before the shared item kept the pairing.
    private static let oldAccount = "device-key"
    private static let oldBaseKey = "pairing.base"
    private static let oldDeviceKey = "pairing.device"

    private struct Stored: Codable {
        var base: String
        var key: String
        var device: String
    }

    /// The pairing, or nil. Only the app passes `migrate`: the extension can't see the old item anyway.
    static func load(migrate: Bool = false) -> Pairing? {
        if let data = read(account), let s = try? JSONDecoder().decode(Stored.self, from: data),
           let base = URL(string: s.base) {
            return Pairing(base: base, key: s.key, device: s.device)
        }
        guard migrate, let old = loadOld() else { return nil }
        // The old item is deleted only once the new one is written; until then it is read again next launch.
        if save(old) { clearOld() }
        return old
    }

    /// Replaces the stored pairing; if the Keychain refuses, the old one stays as it was.
    @discardableResult
    static func save(_ p: Pairing) -> Bool {
        guard let data = try? JSONEncoder().encode(Stored(base: p.base.absoluteString, key: p.key, device: p.device))
        else { return false }
        let match = query(account)
        let change: [String: Any] = [kSecValueData as String: data,
                                     kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(match as CFDictionary, change as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(match.merging(change) { $1 } as CFDictionary, nil)
        }
        return status == errSecSuccess
    }

    static func clear() {
        SecItemDelete(query(account) as CFDictionary)
        clearOld()
    }

    // MARK: Private

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    private static func read(_ account: String) -> Data? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    private static func loadOld() -> Pairing? {
        let d = UserDefaults.standard
        guard let baseText = d.string(forKey: oldBaseKey), let base = URL(string: baseText),
              let device = d.string(forKey: oldDeviceKey), let data = read(oldAccount),
              let key = String(data: data, encoding: .utf8) else { return nil }
        return Pairing(base: base, key: key, device: device)
    }

    private static func clearOld() {
        SecItemDelete(query(oldAccount) as CFDictionary)
        UserDefaults.standard.removeObject(forKey: oldBaseKey)
        UserDefaults.standard.removeObject(forKey: oldDeviceKey)
    }
}
