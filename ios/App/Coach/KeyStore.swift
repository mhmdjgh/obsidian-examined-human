import Foundation
import Security

/// Coach API keys in the iOS keychain: one item per https origin, readable only while this iPhone is unlocked
/// and never synced or restored to another device. The page never sees them.
enum KeyStore {
    static let service = "org.examinedhuman.coach"

    private static func query(_ origin: String? = nil) -> [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        if let origin { query[kSecAttrAccount as String] = origin }
        return query
    }

    static func save(_ key: String, origin: String) throws {
        SecItemDelete(query(origin) as CFDictionary)
        var item = query(origin)
        item[kSecValueData as String] = Data(key.utf8)
        // The last four characters, so the person can tell keys apart in Settings.
        item[kSecAttrComment as String] = String(key.suffix(4))
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw HostError("Could not save the key. Unlock this iPhone and retry.") }
    }

    static func read(_ origin: String) -> String? {
        var item = query(origin)
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Origin → hint, for every saved key.
    static func hints() -> [String: String] {
        var item = query()
        item[kSecReturnAttributes as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess, let list = result as? [[String: Any]] else { return [:] }
        var out: [String: String] = [:]
        for attributes in list {
            if let origin = attributes[kSecAttrAccount as String] as? String { out[origin] = attributes[kSecAttrComment as String] as? String ?? "" }
        }
        return out
    }

    /// One origin's key, or every key when `origin` is nil.
    static func remove(_ origin: String?) {
        SecItemDelete(query(origin) as CFDictionary)
    }
}
