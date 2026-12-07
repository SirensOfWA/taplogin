import Foundation
import CryptoKit

// MARK: - Transcript hashing

/// Builds an unambiguous SHA-256 hash over a list of fields. Each field is
/// written as a 4-byte big-endian length followed by its bytes, after a
/// domain-separation label, so no two different field lists can collide by
/// concatenation.
public struct Transcript {
    private var hasher = SHA256()

    public init(label: String) {
        append(Data(label.utf8))
    }

    public mutating func append(_ data: Data) {
        var length = UInt32(data.count).bigEndian
        withUnsafeBytes(of: &length) { hasher.update(bufferPointer: $0) }
        hasher.update(data: data)
    }

    public mutating func append(_ string: String) {
        append(Data(string.utf8))
    }

    public mutating func append(_ value: Int64) {
        var big = value.bigEndian
        append(withUnsafeBytes(of: &big) { Data($0) })
    }

    public func finalize() -> Data {
        Data(hasher.finalize())
    }
}

// MARK: - Signing

/// Anything that can produce a P-256 ECDSA signature: a Secure Enclave key
/// on the iPhone, a Keychain-stored software key on an Intel iMac, or an
/// in-memory key in tests.
public protocol TapLoginSigner {
    /// Uncompressed X9.63 public key (65 bytes).
    var publicKeyX963: Data { get }
    /// Returns a DER-encoded ECDSA P-256 / SHA-256 signature over `data`.
    func sign(_ data: Data) throws -> Data
}

/// A software P-256 signing key. Used by the Mac companion (Intel iMacs
/// without a T2 chip have no Secure Enclave), by the iOS Simulator and by tests.
public struct SoftwareSigner: TapLoginSigner {
    public let privateKey: P256.Signing.PrivateKey

    public init(privateKey: P256.Signing.PrivateKey = P256.Signing.PrivateKey()) {
        self.privateKey = privateKey
    }

    public init(rawRepresentation: Data) throws {
        self.privateKey = try P256.Signing.PrivateKey(rawRepresentation: rawRepresentation)
    }

    public var rawRepresentation: Data { privateKey.rawRepresentation }

    public var publicKeyX963: Data { privateKey.publicKey.x963Representation }

    public func sign(_ data: Data) throws -> Data {
        try privateKey.signature(for: data).derRepresentation
    }
}

public enum Signatures {
    /// Verifies a DER-encoded ECDSA P-256 / SHA-256 signature. Returns false
    /// for any malformed key or signature instead of throwing.
    public static func verify(signature der: Data, data: Data, publicKeyX963: Data) -> Bool {
        guard let key = try? P256.Signing.PublicKey(x963Representation: publicKeyX963),
              let signature = try? P256.Signing.ECDSASignature(derRepresentation: der) else {
            return false
        }
        return key.isValidSignature(signature, for: data)
    }

    /// True when `x963` is a valid uncompressed P-256 public key.
    public static func isValidPublicKey(_ x963: Data) -> Bool {
        (try? P256.Signing.PublicKey(x963Representation: x963)) != nil
    }

    /// Short, human-comparable fingerprint of a public key, e.g. "3F9A-12CE-…".
    public static func fingerprint(_ x963: Data) -> String {
        let digest = Array(SHA256.hash(data: x963).prefix(8))
        return stride(from: 0, to: digest.count, by: 2)
            .map { String(format: "%02X%02X", digest[$0], digest[$0 + 1]) }
            .joined(separator: "-")
    }
}

// MARK: - Encrypted channel

/// One direction-pair of ChaCha20-Poly1305 keys with implicit, strictly
/// increasing counter nonces. A message can be opened only once, in order,
/// and only by the intended direction, which gives replay protection inside
/// a connection on top of the per-challenge protection.
public struct SecureChannel {
    private let sendKey: SymmetricKey
    private let receiveKey: SymmetricKey
    private var sendCounter: UInt64 = 0
    private var receiveCounter: UInt64 = 0

    public init(sendKey: SymmetricKey, receiveKey: SymmetricKey) {
        self.sendKey = sendKey
        self.receiveKey = receiveKey
    }

    /// Channel for the authentication session, keyed by an ephemeral ECDH
    /// exchange and bound to the signed transcript hash.
    public static func session(sharedSecret: SharedSecret, transcriptHash: Data, isClient: Bool) -> SecureChannel {
        let c2s = sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: transcriptHash,
            sharedInfo: Data(TapLogin.Label.sessionClientToServer.utf8), outputByteCount: 32)
        let s2c = sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: transcriptHash,
            sharedInfo: Data(TapLogin.Label.sessionServerToClient.utf8), outputByteCount: 32)
        return isClient ? SecureChannel(sendKey: c2s, receiveKey: s2c)
                        : SecureChannel(sendKey: s2c, receiveKey: c2s)
    }

    /// Channel for pairing, keyed by the one-time secret in the QR code.
    public static func pairing(secret: Data, pairingID: String, isClient: Bool) -> SecureChannel {
        let ikm = SymmetricKey(data: secret)
        let salt = Data(pairingID.utf8)
        let c2s = HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: salt,
                                         info: Data(TapLogin.Label.pairClientToServer.utf8), outputByteCount: 32)
        let s2c = HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: salt,
                                         info: Data(TapLogin.Label.pairServerToClient.utf8), outputByteCount: 32)
        return isClient ? SecureChannel(sendKey: c2s, receiveKey: s2c)
                        : SecureChannel(sendKey: s2c, receiveKey: c2s)
    }

    public mutating func seal(_ plaintext: Data, associatedData: Data) throws -> Data {
        let nonce = try ChaChaPoly.Nonce(data: Self.nonceBytes(sendCounter))
        sendCounter += 1
        let box = try ChaChaPoly.seal(plaintext, using: sendKey, nonce: nonce, authenticating: associatedData)
        // Rebase to index 0: SealedBox.ciphertext is a slice of nonce‖ciphertext‖tag.
        return Data(box.ciphertext) + Data(box.tag)
    }

    public mutating func open(_ sealed: Data, associatedData: Data) throws -> Data {
        guard sealed.count >= 16 else { throw TapLoginError.decryptionFailed }
        let nonce = try ChaChaPoly.Nonce(data: Self.nonceBytes(receiveCounter))
        let ciphertext = sealed.prefix(sealed.count - 16)
        let tag = sealed.suffix(16)
        do {
            let box = try ChaChaPoly.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
            let plaintext = try ChaChaPoly.open(box, using: receiveKey, authenticating: associatedData)
            receiveCounter += 1
            return plaintext
        } catch {
            throw TapLoginError.decryptionFailed
        }
    }

    private static func nonceBytes(_ counter: UInt64) -> Data {
        var big = counter.bigEndian
        return Data(repeating: 0, count: 4) + withUnsafeBytes(of: &big) { Data($0) }
    }
}

// MARK: - Pairing confirmation code

public enum PairingCode {
    /// Six-digit code both screens show during pairing. It is derived from
    /// the pairing transcript and the QR secret, so a man in the middle that
    /// altered any field would show a different code.
    public static func code(transcriptHash: Data, secret: Data) -> String {
        let mac = HMAC<SHA256>.authenticationCode(
            for: Data(TapLogin.Label.pairCode.utf8) + transcriptHash,
            using: SymmetricKey(data: secret))
        let bytes = Array(mac.prefix(4))
        let value = (UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3])) % 1_000_000
        return String(format: "%06u", value)
    }
}
