import Foundation
import Security

/// Owner-only secret storage. The protocol keeps view models testable.
protocol SecretStore: AnyObject {
    func read(_ key: String) -> Data?
    @discardableResult func write(_ data: Data, for key: String) -> Bool
    func remove(_ key: String)
}

/// Keychain-backed generic-password store, scoped to this app's bundle id and
/// readable only after first unlock, never synced or backed up off-device.
final class KeychainStore: SecretStore {
    private let service: String

    init(service: String = Bundle.main.bundleIdentifier ?? "") {
        self.service = service
    }

    private func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key]
    }

    func read(_ key: String) -> Data? {
        var request = query(key)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    @discardableResult
    func write(_ data: Data, for key: String) -> Bool {
        let update = [kSecValueData as String: data]
        let status = SecItemUpdate(query(key) as CFDictionary, update as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var add = query(key)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    func remove(_ key: String) {
        SecItemDelete(query(key) as CFDictionary)
    }
}
