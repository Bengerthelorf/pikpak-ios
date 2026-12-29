#if os(iOS)
import Foundation
import Security

/// Keychain items are always local to this installation's device. The base
/// app is the sole holder of refresh credentials. Optional Files access uses
/// its own short-lived grant in a separate keychain access group.
enum Keychain {
    static let domain = Bundle.main.bundleIdentifier ?? "com.snaix.pikpak.ios"
    private static func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: domain,
         kSecAttrAccount as String: key]
    }
    static func read<T: Decodable>(_ type: T.Type, key: String) throws -> T? {
        var request = query(key)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        guard status != errSecItemNotFound else { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw keychainError(status) }
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func contains(_ key: String) -> Bool {
        SecItemCopyMatching(query(key) as CFDictionary, nil) == errSecSuccess
    }

    static func write<T: Encodable>(_ value: T, key: String, whenUnlocked: Bool = false) throws {
        let query = query(key)
        let data = try JSONEncoder().encode(value)
        let accessibility = whenUnlocked ? kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                                         : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let fields = [kSecValueData as String: data as Any,
                      kSecAttrAccessible as String: accessibility as Any]
        var result = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        if result == errSecItemNotFound {
            result = SecItemAdd(query.merging(fields) { _, new in new } as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw keychainError(result) }
    }
    static func delete(_ key: String) throws {
        let result = SecItemDelete(query(key) as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw keychainError(result) }
    }
    private static func keychainError(_ status: OSStatus) -> NSError {
        NSError(domain: NSOSStatusErrorDomain, code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: SecCopyErrorMessageString(status, nil) as String? ?? L("无法访问钥匙串。")])
    }
}

extension Session {
    var credentialKey: String { "session." + namespace }
    var serviceKey: String { "providers." + namespace }
    var vaultKey: String { "vault." + namespace }
}
#endif
