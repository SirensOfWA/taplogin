import Foundation

/// Protocol-wide constants. Changing any value here is a protocol version bump.
public enum TapLogin {
    /// Wire protocol version carried in every message.
    public static let protocolVersion: Int = 1

    /// Bonjour service type advertised by the Mac companion.
    public static let bonjourServiceType = "_taplogin._tcp"

    /// Prefix of the Bonjour instance name. The full name is `TapLogin-<computerID>`.
    public static let bonjourNamePrefix = "TapLogin-"

    /// How long a challenge stays valid after the Mac issues it.
    public static let challengeLifetime: TimeInterval = 20

    /// How long a pairing QR code stays valid.
    public static let pairingWindow: TimeInterval = 120

    /// Largest frame either side will accept (bytes). Messages are tiny; this
    /// bounds memory use from a hostile peer.
    public static let maxFrameSize: Int = 16 * 1024

    /// Overall deadline for one network exchange (connect, read or write).
    public static let networkTimeout: TimeInterval = 8

    /// Domain-separation labels. Every signature, MAC and derived key uses a
    /// distinct label so a value produced for one purpose can never be
    /// accepted for another.
    public enum Label {
        public static let authTranscript = "TapLogin-auth-transcript-v1"
        public static let assertion = "TapLogin-assertion-v1"
        public static let pairTranscript = "TapLogin-pair-transcript-v1"
        public static let pairAccept = "TapLogin-pair-accept-v1"
        public static let pairChannel = "TapLogin-pair-channel-v1"
        public static let pairCode = "TapLogin-pair-code-v1"
        public static let sessionClientToServer = "TapLogin-session-c2s-v1"
        public static let sessionServerToClient = "TapLogin-session-s2c-v1"
        public static let pairClientToServer = "TapLogin-pair-c2s-v1"
        public static let pairServerToClient = "TapLogin-pair-s2c-v1"
    }
}

/// Random identifiers and URL-safe Base64 helpers.
public enum TapLoginID {
    /// 16 random bytes encoded as unpadded base64url (22 characters).
    public static func random() -> String {
        Base64URL.encode(SecureRandom.bytes(16))
    }

    /// True when `id` decodes to exactly 16 bytes.
    public static func isValid(_ id: String) -> Bool {
        guard id.count == 22, let data = Base64URL.decode(id) else { return false }
        return data.count == 16
    }
}

public enum Base64URL {
    public static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func decode(_ string: String) -> Data? {
        // Reject anything outside the base64url alphabet before decoding.
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        guard string.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        var base64 = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder == 1 { return nil }
        if remainder > 0 { base64 += String(repeating: "=", count: 4 - remainder) }
        return Data(base64Encoded: base64)
    }
}

public enum SecureRandom {
    /// Cryptographically secure random bytes from the system generator.
    public static func bytes(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }
}

public enum TapLoginError: Error, Equatable, CustomStringConvertible {
    case malformedMessage
    case unsupportedVersion
    case frameTooLarge
    case connectionClosed
    case timeout
    case badSignature
    case decryptionFailed
    case unknownComputer
    case unknownDevice
    case challengeExpired
    case challengeReused
    case pairingClosed
    case pairingRejected
    case rateLimited
    case revoked
    case notEnrolled
    case biometryFailed
    case remote(String)

    public var description: String {
        switch self {
        case .malformedMessage: return "The message was malformed."
        case .unsupportedVersion: return "The other side runs an incompatible TapLogin version."
        case .frameTooLarge: return "The message was too large."
        case .connectionClosed: return "The connection closed."
        case .timeout: return "The computer did not answer in time."
        case .badSignature: return "A signature did not verify."
        case .decryptionFailed: return "A message failed its integrity check."
        case .unknownComputer: return "This computer is not paired with this phone."
        case .unknownDevice: return "This phone is not registered on that computer."
        case .challengeExpired: return "The request expired. Tap again."
        case .challengeReused: return "That request was already used."
        case .pairingClosed: return "Pairing is not open on the computer."
        case .pairingRejected: return "Pairing was rejected on the computer."
        case .rateLimited: return "Too many attempts. Wait a minute and try again."
        case .revoked: return "This phone has been revoked on that computer."
        case .notEnrolled: return "Your account is not enrolled on that computer."
        case .biometryFailed: return "Face ID or Touch ID did not succeed."
        case .remote(let text): return text
        }
    }
}
