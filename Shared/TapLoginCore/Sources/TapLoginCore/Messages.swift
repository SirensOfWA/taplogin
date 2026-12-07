import Foundation

/// Every frame on the wire is one JSON-encoded `Envelope`. Plaintext message
/// bodies are JSON; sealed bodies are ChaCha20-Poly1305 output whose
/// associated data is the envelope's version and type, so a sealed body
/// cannot be moved to another message type.
public struct Envelope: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case pairRequest      // sealed with the pairing channel
        case pairResponse     // sealed with the pairing channel
        case authHello        // plaintext
        case authChallenge    // plaintext, signed by the Mac
        case authAssertion    // sealed with the session channel
        case authResult       // sealed with the session channel
        case failure          // plaintext, deliberately generic
    }

    public var v: Int
    public var kind: Kind
    public var body: Data

    public init(kind: Kind, body: Data) {
        self.v = TapLogin.protocolVersion
        self.kind = kind
        self.body = body
    }

    /// Associated data bound into every sealed body.
    public var associatedData: Data { Data("TapLogin/\(v)/\(kind.rawValue)".utf8) }

    public static func plain<T: Encodable>(_ kind: Kind, _ value: T) throws -> Envelope {
        Envelope(kind: kind, body: try WireCoding.encode(value))
    }

    public static func sealed<T: Encodable>(_ kind: Kind, _ value: T, channel: inout SecureChannel) throws -> Envelope {
        var envelope = Envelope(kind: kind, body: Data())
        envelope.body = try channel.seal(try WireCoding.encode(value), associatedData: envelope.associatedData)
        return envelope
    }

    public func decodePlain<T: Decodable>(_ type: T.Type, expecting expected: Kind) throws -> T {
        try checkHeader(expected)
        return try WireCoding.decode(type, from: body)
    }

    public func decodeSealed<T: Decodable>(_ type: T.Type, expecting expected: Kind, channel: inout SecureChannel) throws -> T {
        try checkHeader(expected)
        let plaintext = try channel.open(body, associatedData: associatedData)
        return try WireCoding.decode(type, from: plaintext)
    }

    private func checkHeader(_ expected: Kind) throws {
        guard v == TapLogin.protocolVersion else { throw TapLoginError.unsupportedVersion }
        if kind == .failure, let failure = try? WireCoding.decode(Failure.self, from: body) {
            throw failure.asError
        }
        guard kind == expected else { throw TapLoginError.malformedMessage }
    }
}

public enum WireCoding {
    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw TapLoginError.malformedMessage
        }
    }
}

// MARK: - Pairing

/// Contents of the pairing QR code shown by the Mac. Holds only public data
/// plus a one-time secret that expires with the pairing window.
public struct PairingInvitation: Codable, Equatable {
    public var v: Int
    public var computerID: String
    public var computerName: String
    /// The Mac's long-term identity public key (X9.63). The phone pins it.
    public var computerPublicKey: Data
    public var pairingID: String
    /// 32 random bytes, single use.
    public var secret: Data
    /// Unix time (seconds) after which the Mac refuses this invitation.
    public var expiresAt: Int64

    public static let uriPrefix = "taplogin-pair:"

    public init(computerID: String, computerName: String, computerPublicKey: Data,
                pairingID: String, secret: Data, expiresAt: Int64) {
        self.v = TapLogin.protocolVersion
        self.computerID = computerID
        self.computerName = computerName
        self.computerPublicKey = computerPublicKey
        self.pairingID = pairingID
        self.secret = secret
        self.expiresAt = expiresAt
    }

    /// String encoded into the QR code.
    public func uri() throws -> String {
        Self.uriPrefix + Base64URL.encode(try WireCoding.encode(self))
    }

    public static func parse(_ uri: String) throws -> PairingInvitation {
        guard uri.hasPrefix(uriPrefix),
              let data = Base64URL.decode(String(uri.dropFirst(uriPrefix.count))) else {
            throw TapLoginError.malformedMessage
        }
        let invitation = try WireCoding.decode(PairingInvitation.self, from: data)
        guard invitation.v == TapLogin.protocolVersion else { throw TapLoginError.unsupportedVersion }
        guard TapLoginID.isValid(invitation.computerID), TapLoginID.isValid(invitation.pairingID),
              invitation.secret.count == 32,
              Signatures.isValidPublicKey(invitation.computerPublicKey) else {
            throw TapLoginError.malformedMessage
        }
        return invitation
    }

    public var bonjourName: String { TapLogin.bonjourNamePrefix + computerID }
}

public struct PairRequest: Codable, Equatable {
    public var pairingID: String
    public var deviceID: String
    public var deviceName: String
    public var devicePublicKey: Data
    public var phoneNonce: Data
    /// Device key's signature over the pairing transcript (proof of possession).
    public var signature: Data
}

public struct PairResponse: Codable, Equatable {
    public var accepted: Bool
    public var reason: String?
    public var computerName: String
    /// macOS short user name this phone is enrolled for.
    public var account: String
    /// Mac identity signature over (pairAccept label, transcript, account).
    public var signature: Data
}

// MARK: - Authentication

public enum AuthAction: String, Codable {
    /// Phase 1/2: prove presence and identity to the companion. Never unlocks macOS.
    case verify
    /// Reserved for Phase 3 integrations. Rejected by the Phase 1 companion.
    case unlock
}

public struct AuthHello: Codable, Equatable {
    public var computerID: String
    public var deviceID: String
    public var clientEphemeral: Data
    public var clientNonce: Data
    public var action: AuthAction
}

public struct AuthChallenge: Codable, Equatable {
    public var challengeID: String
    public var serverEphemeral: Data
    public var serverNonce: Data
    /// Milliseconds since 1970.
    public var issuedAt: Int64
    public var expiresAt: Int64
    public var account: String
    public var computerName: String
    /// Mac identity signature over the transcript hash.
    public var signature: Data
}

public struct AuthAssertion: Codable, Equatable {
    public var challengeID: String
    /// Device key's signature over (assertion label, transcript hash).
    public var signature: Data
}

public struct AuthResult: Codable, Equatable {
    public var ok: Bool
    public var message: String
    public var account: String
    public var computerName: String
}

/// Deliberately coarse failure codes so an attacker learns little.
public struct Failure: Codable, Equatable {
    public enum Code: String, Codable {
        case denied, rateLimited, expired, pairingClosed, unsupported
    }
    public var code: Code
    public var message: String

    public init(_ code: Code, _ message: String) {
        self.code = code
        self.message = message
    }

    public var asError: TapLoginError {
        switch code {
        case .rateLimited: return .rateLimited
        case .expired: return .challengeExpired
        case .pairingClosed: return .pairingClosed
        case .unsupported: return .unsupportedVersion
        case .denied: return .remote(message)
        }
    }
}

/// Transcript construction shared by both sides so they always hash the
/// same fields in the same order.
public enum Transcripts {
    public static func auth(computerID: String, computerPublicKey: Data, hello: AuthHello,
                            challengeID: String, serverEphemeral: Data, serverNonce: Data,
                            issuedAt: Int64, expiresAt: Int64, account: String) -> Data {
        var t = Transcript(label: TapLogin.Label.authTranscript)
        t.append(computerID)
        t.append(computerPublicKey)
        t.append(hello.deviceID)
        t.append(hello.action.rawValue)
        t.append(hello.clientEphemeral)
        t.append(hello.clientNonce)
        t.append(challengeID)
        t.append(serverEphemeral)
        t.append(serverNonce)
        t.append(issuedAt)
        t.append(expiresAt)
        t.append(account)
        return t.finalize()
    }

    public static func assertionInput(transcriptHash: Data) -> Data {
        Data(TapLogin.Label.assertion.utf8) + transcriptHash
    }

    public static func pairing(invitation: PairingInvitation, deviceID: String, deviceName: String,
                               devicePublicKey: Data, phoneNonce: Data) -> Data {
        var t = Transcript(label: TapLogin.Label.pairTranscript)
        t.append(invitation.computerID)
        t.append(invitation.computerPublicKey)
        t.append(invitation.pairingID)
        t.append(deviceID)
        t.append(deviceName)
        t.append(devicePublicKey)
        t.append(phoneNonce)
        return t.finalize()
    }

    public static func pairAcceptInput(transcriptHash: Data, account: String) -> Data {
        var t = Transcript(label: TapLogin.Label.pairAccept)
        t.append(transcriptHash)
        t.append(account)
        return t.finalize()
    }
}
