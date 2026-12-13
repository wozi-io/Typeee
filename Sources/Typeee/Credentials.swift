import Foundation
import Security

protocol CredentialStore {
    func read(_ identity: String) throws -> String
    func save(_ key: String, for identity: String) throws
    /// Where a key has been saved before. Never the keys themselves.
    func identities() -> [String]
}

extension CredentialStore {
    func identities() -> [String] { [] }
}

enum CredentialError: LocalizedError {
    case unavailable
    var errorDescription: String? { "Couldn’t access your key in Keychain." }
}

struct Keychain: CredentialStore {
    private var service: String {
        (Bundle.main.bundleIdentifier ?? "io.wozi.typeee-mac.local") + ".v2.provider"
    }

    private func query(_ identity: String) throws -> [String: Any] {
        guard !identity.isEmpty else { throw CredentialError.unavailable }
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: identity,
            kSecAttrSynchronizable as String: false
        ]
    }

    func read(_ identity: String) throws -> String {
        var lookup = try query(identity)
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let result = SecItemCopyMatching(lookup as CFDictionary, &item)
        if result == errSecItemNotFound { return "" }
        guard result == errSecSuccess, let data = item as? Data,
              let key = String(data: data, encoding: .utf8)
        else { throw CredentialError.unavailable }
        return key
    }

    func identities() -> [String] {
        let lookup: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: false,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]
        var items: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &items) == errSecSuccess,
              let entries = items as? [[String: Any]] else { return [] }
        return entries.compactMap { $0[kSecAttrAccount as String] as? String }
    }

    func save(_ key: String, for identity: String) throws {
        let lookup = try query(identity)
        if key.isEmpty {
            let result = SecItemDelete(lookup as CFDictionary)
            guard result == errSecSuccess || result == errSecItemNotFound else { throw CredentialError.unavailable }
            return
        }
        let values: [String: Any] = [
            kSecValueData as String: Data(key.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let update = SecItemUpdate(lookup as CFDictionary, values as CFDictionary)
        if update == errSecItemNotFound {
            let entry = lookup.merging(values) { _, value in value }
            guard SecItemAdd(entry as CFDictionary, nil) == errSecSuccess else { throw CredentialError.unavailable }
        } else if update != errSecSuccess {
            throw CredentialError.unavailable
        }
    }
}

