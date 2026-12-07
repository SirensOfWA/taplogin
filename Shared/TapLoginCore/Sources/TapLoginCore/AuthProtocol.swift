import Foundation
import CryptoKit

// MARK: - Shared records

/// A phone registered on a Mac. Only public material is stored.
public struct RegisteredDevice: Codable, Equatable, Identifiable {
    public var id: String              // deviceID chosen by the phone
    public var name: String
    public var publicKey: Data         // device signing key (X9.63)
    public var account: String         // macOS short user name it may authenticate as
    public var pairedAt: Date
    public var revoked: Bool
    public var lastUsedAt: Date?

    public init(id: String, name: String, publicKey: Data, account: String,
                pairedAt: Date = Date(), revoked: Bool = false, lastUsedAt: Date? = nil) {
        self.id = id
        self.name = name
        self.publicKey = publicKey
        self.account = account
        self.pairedAt = pairedAt
        self.revoked = revoked
        self.lastUsedAt = lastUsedAt
    }

    public var fingerprint: String { Signatures.fingerprint(publicKey) }
}

/// A Mac paired on a phone. The phone pins `publicKey`; a computer that
/// can't sign with the matching private key is treated as an impostor.
public struct PairedComputer: Codable, Equatable, Identifiable {
    public var id: String              // computerID
    public var name: String
    public var publicKey: Data         // Mac identity key (X9.63)
    public var account: String
    public var deviceID: String        // the ID this phone registered under
    public var pairedAt: Date
    public var lastUnlockAt: Date?

    public init(id: String, name: String, publicKey: Data, account: String, deviceID: String,
                pairedAt: Date = Date(), lastUnlockAt: Date? = nil) {
        self.id = id
        self.name = name
        self.publicKey = publicKey
        self.account = account
        self.deviceID = deviceID
        self.pairedAt = pairedAt
        self.lastUnlockAt = lastUnlockAt
    }

    public var bonjourName: String { TapLogin.bonjourNamePrefix + id }
    public var fingerprint: String { Signatures.fingerprint(publicKey) }
}

// MARK: - Mac side

/// Everything the Mac needs to answer authentication requests. Shared by all
/// connections; the challenge store and rate limiter live here.
public final class AuthServerContext {
    public let identity: TapLoginSigner
    public let computerID: String
    private let nameLock = NSLock()
    private var _computerName: String
    /// Display name sent to phones. Safe to change from any thread.
    public var computerName: String {
        get { nameLock.lock(); defer { nameLock.unlock() }; return _computerName }
        set { nameLock.lock(); _computerName = newValue; nameLock.unlock() }
    }
    /// Short user name of the macOS account this companion runs in.
    public let currentAccount: () -> String
    public let lookupDevice: (String) -> RegisteredDevice?
    public let allowedActions: Set<AuthAction>
    public let clock: () -> Date
    public let challenges = ChallengeStore<AuthServerSession.Pending>()
    public let limiter: RateLimiter

    public init(identity: TapLoginSigner, computerID: String, computerName: String,
                currentAccount: @escaping () -> String,
                lookupDevice: @escaping (String) -> RegisteredDevice?,
                allowedActions: Set<AuthAction> = [.verify],
                limiter: RateLimiter = RateLimiter(),
                clock: @escaping () -> Date = { Date() }) {
        self.identity = identity
        self.computerID = computerID
        self._computerName = computerName
        self.currentAccount = currentAccount
        self.lookupDevice = lookupDevice
        self.allowedActions = allowedActions
        self.limiter = limiter
        self.clock = clock
    }
}

public enum AuthOutcome: Equatable {
    case success(device: RegisteredDevice, action: AuthAction)
    case failure(deviceID: String?, reason: String)
}

/// One connection's worth of the Mac side of the protocol:
/// `AuthHello` → `AuthChallenge`, then `AuthAssertion` → `AuthResult`.
public final class AuthServerSession {
    public struct Pending {
        let transcriptHash: Data
        let channel: SecureChannel
        let device: RegisteredDevice
        let action: AuthAction
    }

    private let context: AuthServerContext
    private let remoteKey: String
    private var issuedChallengeID: String?
    private var deviceID: String?

    /// `remoteKey` identifies the peer for rate limiting (e.g. its IP address).
    public init(context: AuthServerContext, remoteKey: String) {
        self.context = context
        self.remoteKey = remoteKey
    }

    /// Step 1. Returns the envelope to send back (a challenge or a generic failure)
    /// and an outcome to log when the request was refused.
    public func handleHello(_ envelope: Envelope) -> (reply: Envelope, refused: AuthOutcome?) {
        let now = context.clock()
        let hello: AuthHello
        do {
            hello = try envelope.decodePlain(AuthHello.self, expecting: .authHello)
        } catch {
            context.limiter.record(remoteKey, now: now)
            return (Self.failure(.unsupported, "Unsupported request."), .failure(deviceID: nil, reason: "malformed hello"))
        }
        deviceID = hello.deviceID

        guard context.limiter.allows(remoteKey, now: now), context.limiter.allows(hello.deviceID, now: now) else {
            return (Self.failure(.rateLimited, TapLoginError.rateLimited.description),
                    .failure(deviceID: hello.deviceID, reason: "rate limited"))
        }
        // Every hello counts against the limits, successful or not.
        context.limiter.record(remoteKey, now: now)
        context.limiter.record(hello.deviceID, now: now)

        let account = context.currentAccount()
        guard hello.computerID == context.computerID,
              hello.clientNonce.count == 32,
              let device = context.lookupDevice(hello.deviceID) else {
            return (Self.failure(.denied, "Not authorized."), .failure(deviceID: hello.deviceID, reason: "unknown device or computer"))
        }
        guard !device.revoked else {
            return (Self.failure(.denied, "Not authorized."), .failure(deviceID: device.id, reason: "revoked device"))
        }
        guard device.account == account else {
            return (Self.failure(.denied, "Not authorized."), .failure(deviceID: device.id, reason: "account \(device.account) not active on this Mac"))
        }
        guard context.allowedActions.contains(hello.action) else {
            return (Self.failure(.unsupported, "This computer does not support that action."),
                    .failure(deviceID: device.id, reason: "action \(hello.action.rawValue) not enabled"))
        }

        do {
            let clientEphemeral = try P256.KeyAgreement.PublicKey(x963Representation: hello.clientEphemeral)
            let serverEphemeral = P256.KeyAgreement.PrivateKey()
            let serverNonce = SecureRandom.bytes(32)
            let challengeID = TapLoginID.random()
            let issuedAt = Int64(now.timeIntervalSince1970 * 1000)
            let expiresDate = now.addingTimeInterval(TapLogin.challengeLifetime)
            let expiresAt = Int64(expiresDate.timeIntervalSince1970 * 1000)

            let transcriptHash = Transcripts.auth(
                computerID: context.computerID, computerPublicKey: context.identity.publicKeyX963,
                hello: hello, challengeID: challengeID,
                serverEphemeral: serverEphemeral.publicKey.x963Representation,
                serverNonce: serverNonce, issuedAt: issuedAt, expiresAt: expiresAt, account: account)
            let signature = try context.identity.sign(transcriptHash)
            let shared = try serverEphemeral.sharedSecretFromKeyAgreement(with: clientEphemeral)
            let channel = SecureChannel.session(sharedSecret: shared, transcriptHash: transcriptHash, isClient: false)

            context.challenges.insert(
                challengeID: challengeID, deviceID: device.id, expiresAt: expiresDate,
                pending: Pending(transcriptHash: transcriptHash, channel: channel, device: device, action: hello.action),
                now: now)
            issuedChallengeID = challengeID

            let challenge = AuthChallenge(
                challengeID: challengeID,
                serverEphemeral: serverEphemeral.publicKey.x963Representation,
                serverNonce: serverNonce, issuedAt: issuedAt, expiresAt: expiresAt,
                account: account, computerName: context.computerName, signature: signature)
            return (try Envelope.plain(.authChallenge, challenge), nil)
        } catch {
            return (Self.failure(.denied, "Not authorized."), .failure(deviceID: device.id, reason: "bad ephemeral key"))
        }
    }

    /// Step 2. Verifies the phone's signed assertion. Returns the sealed (or,
    /// when no session exists, plaintext failure) reply and the outcome.
    public func handleAssertion(_ envelope: Envelope) -> (reply: Envelope, outcome: AuthOutcome) {
        let now = context.clock()
        guard let challengeID = issuedChallengeID, let deviceID else {
            return (Self.failure(.denied, "Not authorized."), .failure(deviceID: nil, reason: "assertion without challenge"))
        }
        issuedChallengeID = nil

        let pending: Pending
        do {
            pending = try context.challenges.redeem(challengeID: challengeID, deviceID: deviceID, now: now)
        } catch TapLoginError.challengeExpired {
            context.limiter.record(deviceID, now: now)
            return (Self.failure(.expired, TapLoginError.challengeExpired.description),
                    .failure(deviceID: deviceID, reason: "challenge expired"))
        } catch {
            context.limiter.record(deviceID, now: now)
            return (Self.failure(.denied, "Not authorized."), .failure(deviceID: deviceID, reason: "challenge reused"))
        }

        var channel = pending.channel
        do {
            let assertion = try envelope.decodeSealed(AuthAssertion.self, expecting: .authAssertion, channel: &channel)
            guard assertion.challengeID == challengeID else { throw TapLoginError.challengeReused }

            // Re-read the device so a revocation made while the user was
            // looking at Face ID still takes effect.
            guard let current = context.lookupDevice(pending.device.id), !current.revoked,
                  current.publicKey == pending.device.publicKey else {
                throw TapLoginError.revoked
            }
            let input = Transcripts.assertionInput(transcriptHash: pending.transcriptHash)
            guard Signatures.verify(signature: assertion.signature, data: input, publicKeyX963: current.publicKey) else {
                throw TapLoginError.badSignature
            }

            // A successful verification clears this phone's and this address's counters.
            context.limiter.reset(deviceID)
            context.limiter.reset(remoteKey)
            let result = AuthResult(ok: true, message: "Verified on \(context.computerName).",
                                    account: current.account, computerName: context.computerName)
            return (try Envelope.sealed(.authResult, result, channel: &channel),
                    .success(device: current, action: pending.action))
        } catch {
            context.limiter.record(deviceID, now: now)
            let reason = (error as? TapLoginError)?.description ?? "invalid assertion"
            return (Self.failure(.denied, "Not authorized."), .failure(deviceID: deviceID, reason: reason))
        }
    }

    static func failure(_ code: Failure.Code, _ message: String) -> Envelope {
        // Encoding a two-field struct cannot fail.
        (try? Envelope.plain(.failure, Failure(code, message))) ?? Envelope(kind: .failure, body: Data())
    }
}

// MARK: - Phone side

public struct ChallengeInfo: Equatable, Sendable {
    public let account: String
    public let computerName: String
    public let expiresInSeconds: Double
}

/// The phone's half of one authentication exchange.
public final class AuthClientSession {
    private let computer: PairedComputer
    private let action: AuthAction
    private let ephemeral = P256.KeyAgreement.PrivateKey()
    private let clientNonce = SecureRandom.bytes(32)
    private var hello: AuthHello?
    private var transcriptHash: Data?
    private var challengeID: String?
    private var channel: SecureChannel?

    public init(computer: PairedComputer, action: AuthAction = .verify) {
        self.computer = computer
        self.action = action
    }

    public func makeHello() throws -> Envelope {
        let hello = AuthHello(computerID: computer.id, deviceID: computer.deviceID,
                              clientEphemeral: ephemeral.publicKey.x963Representation,
                              clientNonce: clientNonce, action: action)
        self.hello = hello
        return try Envelope.plain(.authHello, hello)
    }

    /// Verifies that the challenge really comes from the pinned Mac and
    /// prepares the encrypted session. Throws on any impersonation attempt.
    public func handleChallenge(_ envelope: Envelope) throws -> ChallengeInfo {
        guard let hello else { throw TapLoginError.malformedMessage }
        let challenge = try envelope.decodePlain(AuthChallenge.self, expecting: .authChallenge)

        // Lifetime sanity check that doesn't depend on the two clocks agreeing.
        let lifetimeMs = challenge.expiresAt - challenge.issuedAt
        guard lifetimeMs > 0, lifetimeMs <= Int64(TapLogin.challengeLifetime * 1000) + 1000,
              challenge.serverNonce.count == 32, TapLoginID.isValid(challenge.challengeID) else {
            throw TapLoginError.malformedMessage
        }

        let hash = Transcripts.auth(
            computerID: computer.id, computerPublicKey: computer.publicKey, hello: hello,
            challengeID: challenge.challengeID, serverEphemeral: challenge.serverEphemeral,
            serverNonce: challenge.serverNonce, issuedAt: challenge.issuedAt,
            expiresAt: challenge.expiresAt, account: challenge.account)
        guard Signatures.verify(signature: challenge.signature, data: hash, publicKeyX963: computer.publicKey) else {
            throw TapLoginError.badSignature
        }

        let serverEphemeral = try P256.KeyAgreement.PublicKey(x963Representation: challenge.serverEphemeral)
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: serverEphemeral)
        channel = SecureChannel.session(sharedSecret: shared, transcriptHash: hash, isClient: true)
        transcriptHash = hash
        challengeID = challenge.challengeID
        return ChallengeInfo(account: challenge.account, computerName: challenge.computerName,
                             expiresInSeconds: Double(lifetimeMs) / 1000)
    }

    /// The bytes the device key must sign (call this, run biometrics, sign).
    public func assertionInput() throws -> Data {
        guard let transcriptHash else { throw TapLoginError.malformedMessage }
        return Transcripts.assertionInput(transcriptHash: transcriptHash)
    }

    public func makeAssertion(signature: Data) throws -> Envelope {
        guard let challengeID, var channel else { throw TapLoginError.malformedMessage }
        let envelope = try Envelope.sealed(.authAssertion, AuthAssertion(challengeID: challengeID, signature: signature),
                                           channel: &channel)
        self.channel = channel
        return envelope
    }

    public func handleResult(_ envelope: Envelope) throws -> AuthResult {
        guard var channel else { throw TapLoginError.malformedMessage }
        let result = try envelope.decodeSealed(AuthResult.self, expecting: .authResult, channel: &channel)
        self.channel = channel
        return result
    }
}
