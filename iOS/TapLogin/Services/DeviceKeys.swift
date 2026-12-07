import CryptoKit
import Foundation
import LocalAuthentication
import Security
import TapLoginCore

/// Hardware-backed device keys, one per paired computer.
///
/// On a real iPhone each key is a Secure Enclave P-256 key created with
/// `.biometryCurrentSet`: it never leaves the Secure Enclave, it can sign
/// only after Face ID / Touch ID succeeds, and it is destroyed if the
/// enrolled faces or fingers change (the phone must then pair again).
/// What we persist is the Secure Enclave's encrypted key blob, which is
/// useless on any other device.
enum DeviceKeys {
    enum KeyError: Error, LocalizedError {
        case noSecureEnclave, missingKey, accessControl
        var errorDescription: String? {
            switch self {
            case .noSecureEnclave: return "This iPhone has no Secure Enclave."
            case .missingKey: return "The key for this computer is missing. Pair again."
            case .accessControl: return "Could not create the key's access policy."
            }
        }
    }

    /// Creates (replacing any existing) the key for `computerID`. Returns its public key.
    static func create(for computerID: String) throws -> Data {
        #if targetEnvironment(simulator)
        let signer = SoftwareSigner()   // Simulator only: no Secure Enclave.
        KeychainItem.write(signer.rawRepresentation, account: account(computerID))
        return signer.publicKeyX963
        #else
        guard SecureEnclave.isAvailable else { throw KeyError.noSecureEnclave }
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            [.privateKeyUsage, .biometryCurrentSet], &error) else {
            throw KeyError.accessControl
        }
        let key = try SecureEnclave.P256.Signing.PrivateKey(compactRepresentable: false, accessControl: access)
        KeychainItem.write(key.dataRepresentation, account: account(computerID))
        return key.publicKey.x963Representation
        #endif
    }

    static func delete(for computerID: String) {
        KeychainItem.delete(account(computerID))
    }

    static func exists(for computerID: String) -> Bool {
        KeychainItem.read(account(computerID)) != nil
    }

    /// Runs Face ID / Touch ID once and returns an authenticated context.
    /// Passing it to `signer(for:context:)` signs without a second prompt.
    static func authenticate(reason: String) async throws -> LAContext {
        let context = LAContext()
        context.localizedFallbackTitle = ""   // biometrics only, matching the key's policy
        do {
            _ = try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)
        } catch {
            throw TapLoginError.biometryFailed
        }
        return context
    }

    static func signer(for computerID: String, context: LAContext) throws -> TapLoginSigner {
        guard let blob = KeychainItem.read(account(computerID)) else { throw KeyError.missingKey }
        #if targetEnvironment(simulator)
        return try SoftwareSigner(rawRepresentation: blob)
        #else
        let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob, authenticationContext: context)
        return EnclaveSigner(key: key)
        #endif
    }

    static var biometryName: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch context.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        default: return "Biometrics"
        }
    }

    static var biometryAvailable: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    }

    private static func account(_ computerID: String) -> String { "device-key-\(computerID)" }
}

#if !targetEnvironment(simulator)
struct EnclaveSigner: TapLoginSigner {
    let key: SecureEnclave.P256.Signing.PrivateKey
    var publicKeyX963: Data { key.publicKey.x963Representation }
    func sign(_ data: Data) throws -> Data { try key.signature(for: data).derRepresentation }
}
#endif

/// Generic-password Keychain items, this device only, no iCloud sync.
enum KeychainItem {
    private static let service = "com.taplogin.ios"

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

    static func write(_ data: Data, account: String) {
        delete(account)
        let attributes: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        SecItemAdd(attributes as CFDictionary, nil)
    }

    static func delete(_ account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}
