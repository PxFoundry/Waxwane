import CryptoKit
import Foundation
import Security

/// Accesses Codex's direct macOS Keychain entries and Waxwane's private recovery record.
protocol CodexKeychain: Sendable {
    func read(service: String, account: String) throws -> Data?
    func add(service: String, account: String, data: Data) throws
    func update(service: String, account: String, data: Data) throws
    func delete(service: String, account: String) throws
}

struct SystemCodexKeychain: CodexKeychain {
    private func query(service: String, account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    func read(service: String, account: String) throws -> Data? {
        var request = query(service: service, account: account)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data else { throw KeychainError(status) }
        return data
    }

    func add(service: String, account: String, data: Data) throws {
        var request = query(service: service, account: account)
        request[kSecValueData as String] = data
        let status = SecItemAdd(request as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status) }
    }

    func update(service: String, account: String, data: Data) throws {
        let status = SecItemUpdate(query(service: service, account: account) as CFDictionary,
                                   [kSecValueData as String: data] as CFDictionary)
        guard status == errSecSuccess else { throw KeychainError(status) }
    }

    func delete(service: String, account: String) throws {
        let status = SecItemDelete(query(service: service, account: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status) }
    }

    struct KeychainError: LocalizedError {
        let status: OSStatus
        init(_ status: OSStatus) { self.status = status }
        var errorDescription: String? {
            "Couldn't access Codex credentials in Keychain (\(status)). Allow access or unlock the Keychain and try again."
        }
    }
}

enum CodexKeychainAddress {
    static let service = "Codex Auth"
    static let journalService = "Waxwane Codex Switch Recovery"

    static func account(for home: URL) -> String {
        // Matches Codex's canonicalize-or-original path, SHA-256 and 16 hexadecimal digits.
        let path = home.resolvingSymlinksInPath().standardizedFileURL.path
        let hash = SHA256.hash(data: Data(path.utf8))
        return "cli|" + hash.prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}
