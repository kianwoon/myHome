// Where provider API keys live: the Keychain in the app, an in-memory double
// in tests. Keys never touch UserDefaults, logs, errors or Codable data. The
// Keychain service name is the host's (an init parameter), not a constant here.
import Foundation
import Security

public protocol AgentKeyStore: AnyObject {
    func key(account: String) -> String?
    @discardableResult func save(_ key: String, account: String) -> Bool
    func delete(account: String)
}

/// Generic-password Keychain items, readable after first unlock, never synced.
public final class KeychainKeyStore: AgentKeyStore {
    private let service: String

    public init(service: String) {
        self.service = service
    }

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    public func key(account: String) -> String? {
        var request = query(account)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    public func save(_ key: String, account: String) -> Bool {
        let data = Data(key.utf8)
        let status = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var add = query(account)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    public func delete(account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }
}
