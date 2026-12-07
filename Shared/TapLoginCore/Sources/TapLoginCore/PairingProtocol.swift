import Foundation

// MARK: - Mac side

/// One open pairing window on the Mac: the invitation shown as a QR code.
/// It accepts exactly one valid request, then closes.
public final class PairingWindow {
    public let invitation: PairingInvitation
    private var consumed = false
    private let lock = NSLock()

    public init(invitation: PairingInvitation) {
        self.invitation = invitation
    }

    /// Creates a fresh invitation valid for `TapLogin.pairingWindow` seconds.
    public static func open(computerID: String, computerName: String, identity: TapLoginSigner,
                            now: Date = Date()) -> PairingWindow {
        let invitation = PairingInvitation(
            computerID: computerID, computerName: computerName,
            computerPublicKey: identity.publicKeyX963,
            pairingID: TapLoginID.random(), secret: SecureRandom.bytes(32),
            expiresAt: Int64(now.addingTimeInterval(TapLogin.pairingWindow).timeIntervalSince1970))
        return PairingWindow(invitation: invitation)
    }

    public func isUsable(now: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return !consumed && Int64(now.timeIntervalSince1970) <= invitation.expiresAt
    }

    /// Marks the window used. Returns false if it was already used or expired.
    func consume(now: Date) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !consumed, Int64(now.timeIntervalSince1970) <= invitation.expiresAt else { return false }
        consumed = true
        return true
    }
}

/// A validated pairing request waiting for the person at the Mac to approve it.
public struct PendingPairing: Equatable {
    public let device: RegisteredDevice
    /// Six digits shown on both screens; the person checks they match.
    public let confirmationCode: String
    public let transcriptHash: Data
}

/// Mac half of pairing. Receives the sealed request, validates it, and
/// after local approval returns a signed, sealed response.
public final class PairingServerSession {
    private let window: PairingWindow
    private let identity: TapLoginSigner
    private let account: String
    private let clock: () -> Date
    private var channel: SecureChannel
    private var pending: PendingPairing?

    public init(window: PairingWindow, identity: TapLoginSigner, account: String,
                clock: @escaping () -> Date = { Date() }) {
        self.window = window
        self.identity = identity
        self.account = account
        self.clock = clock
        self.channel = SecureChannel.pairing(secret: window.invitation.secret,
                                             pairingID: window.invitation.pairingID, isClient: false)
    }

    public func handleRequest(_ envelope: Envelope) throws -> PendingPairing {
        let invitation = window.invitation
        // Decrypting proves the sender holds the QR secret.
        let request = try envelope.decodeSealed(PairRequest.self, expecting: .pairRequest, channel: &channel)
        guard request.pairingID == invitation.pairingID,
              TapLoginID.isValid(request.deviceID),
              request.phoneNonce.count == 32,
              !request.deviceName.isEmpty, request.deviceName.count <= 64,
              Signatures.isValidPublicKey(request.devicePublicKey) else {
            throw TapLoginError.malformedMessage
        }
        let hash = Transcripts.pairing(invitation: invitation, deviceID: request.deviceID,
                                       deviceName: request.deviceName,
                                       devicePublicKey: request.devicePublicKey, phoneNonce: request.phoneNonce)
        guard Signatures.verify(signature: request.signature, data: hash, publicKeyX963: request.devicePublicKey) else {
            throw TapLoginError.badSignature
        }
        // Single use: a second request with the same QR code is refused.
        guard window.consume(now: clock()) else { throw TapLoginError.pairingClosed }

        let device = RegisteredDevice(id: request.deviceID, name: request.deviceName,
                                      publicKey: request.devicePublicKey, account: account, pairedAt: clock())
        let pending = PendingPairing(device: device,
                                     confirmationCode: PairingCode.code(transcriptHash: hash, secret: invitation.secret),
                                     transcriptHash: hash)
        self.pending = pending
        return pending
    }

    /// Builds the reply once the person at the Mac has approved or rejected.
    public func makeResponse(accepted: Bool) throws -> Envelope {
        guard let pending else { throw TapLoginError.malformedMessage }
        var signature = Data()
        if accepted {
            signature = try identity.sign(Transcripts.pairAcceptInput(transcriptHash: pending.transcriptHash, account: account))
        }
        let response = PairResponse(accepted: accepted,
                                    reason: accepted ? nil : "Pairing was rejected on the computer.",
                                    computerName: window.invitation.computerName,
                                    account: account, signature: signature)
        return try Envelope.sealed(.pairResponse, response, channel: &channel)
    }
}

// MARK: - Phone side

/// Phone half of pairing.
public final class PairingClientSession {
    public let invitation: PairingInvitation
    private let deviceID: String
    private let deviceName: String
    private let devicePublicKey: Data
    private let phoneNonce = SecureRandom.bytes(32)
    private var channel: SecureChannel
    private var transcriptHash: Data?

    public init(invitation: PairingInvitation, deviceID: String, deviceName: String, devicePublicKey: Data) {
        self.invitation = invitation
        self.deviceID = deviceID
        self.deviceName = String(deviceName.prefix(64))
        self.devicePublicKey = devicePublicKey
        self.channel = SecureChannel.pairing(secret: invitation.secret, pairingID: invitation.pairingID, isClient: true)
    }

    /// The bytes the device key signs to prove possession.
    public func transcript() -> Data {
        let hash = Transcripts.pairing(invitation: invitation, deviceID: deviceID, deviceName: deviceName,
                                       devicePublicKey: devicePublicKey, phoneNonce: phoneNonce)
        transcriptHash = hash
        return hash
    }

    /// Six-digit code to show; must match the one on the Mac.
    public func confirmationCode() -> String {
        PairingCode.code(transcriptHash: transcriptHash ?? transcript(), secret: invitation.secret)
    }

    public func makeRequest(signature: Data) throws -> Envelope {
        _ = transcriptHash ?? transcript()
        let request = PairRequest(pairingID: invitation.pairingID, deviceID: deviceID, deviceName: deviceName,
                                  devicePublicKey: devicePublicKey, phoneNonce: phoneNonce, signature: signature)
        return try Envelope.sealed(.pairRequest, request, channel: &channel)
    }

    /// Verifies the Mac's acceptance signature with the key from the QR code.
    public func handleResponse(_ envelope: Envelope, now: Date = Date()) throws -> PairedComputer {
        guard let transcriptHash else { throw TapLoginError.malformedMessage }
        let response = try envelope.decodeSealed(PairResponse.self, expecting: .pairResponse, channel: &channel)
        guard response.accepted else { throw TapLoginError.pairingRejected }
        let input = Transcripts.pairAcceptInput(transcriptHash: transcriptHash, account: response.account)
        guard Signatures.verify(signature: response.signature, data: input,
                                publicKeyX963: invitation.computerPublicKey) else {
            throw TapLoginError.badSignature
        }
        return PairedComputer(id: invitation.computerID, name: response.computerName,
                              publicKey: invitation.computerPublicKey, account: response.account,
                              deviceID: deviceID, pairedAt: now)
    }
}
