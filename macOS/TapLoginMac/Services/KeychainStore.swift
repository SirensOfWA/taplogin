import Foundation
import Security
import TapLoginCore

/// Minimal generic-password Keychain wrapper. Items are readable only on
/// this Mac after first unlock and never sync to iCloud.
enum KeychainStore {
    private static let service = "com.taplogin.mac"

    static func read(_ account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    @discardableResult
    static func write(_ data: Data, account: String) -> Bool {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(base as CFDictionary)
        var attributes = base
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        attributes[kSecAttrSynchronizable as String] = false
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    static func delete(_ account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }

    /// Returns stored bytes, creating and storing `make()` on first use.
    static func readOrCreate(_ account: String, make: () -> Data) -> Data {
        if let existing = read(account) { return existing }
        let fresh = make()
        write(fresh, account: account)
        return fresh
    }
}

/// The Mac's long-term identity key. 2019 Intel iMacs have no Secure
/// Enclave (no T2 chip), so the key is a software P-256 key protected by the
/// login keychain. On Macs with a Secure Enclave this is where a
/// `SecureEnclave.P256.Signing.PrivateKey` would go instead.
enum MacIdentity {
    static func load() -> SoftwareSigner {
        let raw = KeychainStore.readOrCreate("identity-key-v1") { SoftwareSigner().rawRepresentation }
        if let signer = try? SoftwareSigner(rawRepresentation: raw) { return signer }
        // Corrupt item: replace it. Every paired phone will need to pair again.
        let fresh = SoftwareSigner()
        KeychainStore.write(fresh.rawRepresentation, account: "identity-key-v1")
        return fresh
    }

    /// Generates a new identity. All phones paired with the old one stop
    /// trusting this Mac and must pair again.
    static func rotate() -> SoftwareSigner {
        let fresh = SoftwareSigner()
        KeychainStore.write(fresh.rawRepresentation, account: "identity-key-v1")
        return fresh
    }

    /// Key used to MAC the device registry file so that tampering with it on
    /// disk is detected.
    static func registryKey() -> Data {
        KeychainStore.readOrCreate("registry-mac-key-v1") { SecureRandom.bytes(32) }
    }
}
