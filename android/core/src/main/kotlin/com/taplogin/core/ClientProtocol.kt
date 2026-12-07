package com.taplogin.core

import kotlinx.serialization.Serializable
import java.security.KeyPair

/**
 * A Mac paired on this phone. The phone pins [publicKey]: a computer that
 * can't sign with the matching private key is treated as an impostor.
 * Only public material is stored; the device's private key stays in the
 * Android Keystore.
 */
@Serializable
data class PairedComputer(
    val id: String,
    val name: String,
    val publicKey: Bytes,
    val account: String,
    /** The ID this phone registered under on that Mac. */
    val deviceID: String,
    val pairedAtMillis: Long,
    val lastVerifiedAtMillis: Long? = null,
    /** Last address the Mac answered on, tried first to save a discovery round. */
    val lastHost: String? = null,
    val lastPort: Int? = null,
) {
    val bonjourName: String get() = TapLogin.BONJOUR_NAME_PREFIX + id
    val fingerprint: String get() = Signatures.fingerprint(publicKey)

    override fun equals(other: Any?): Boolean =
        other is PairedComputer && other.id == id && other.deviceID == deviceID && other.name == name &&
            other.account == account && other.publicKey.contentEquals(publicKey) &&
            other.pairedAtMillis == pairedAtMillis && other.lastVerifiedAtMillis == lastVerifiedAtMillis &&
            other.lastHost == lastHost && other.lastPort == lastPort

    override fun hashCode(): Int = id.hashCode() * 31 + deviceID.hashCode()
}

data class ChallengeInfo(val account: String, val computerName: String, val expiresInSeconds: Double)

/** The phone's half of one authentication exchange (same steps as the Swift `AuthClientSession`). */
class AuthClientSession(private val computer: PairedComputer, private val action: AuthAction = AuthAction.VERIFY) {
    private val ephemeral: KeyPair = P256.generateKeyPair()
    private val clientNonce = SecureRandomBytes.bytes(32)
    private var hello: AuthHello? = null
    private var transcriptHash: ByteArray? = null
    private var challengeID: String? = null
    private var channel: SecureChannel? = null

    fun makeHello(): Envelope {
        val hello = AuthHello(
            computerID = computer.id,
            deviceID = computer.deviceID,
            clientEphemeral = P256.encodeX963(ephemeral.public),
            clientNonce = clientNonce,
            action = action,
        )
        this.hello = hello
        return Envelope.plain(Kind.AUTH_HELLO, hello)
    }

    /** Verifies that the challenge really comes from the pinned Mac. Throws on any impersonation attempt. */
    fun handleChallenge(envelope: Envelope): ChallengeInfo {
        val hello = hello ?: throw TapLoginException.MalformedMessage()
        val challenge = envelope.decodePlain<AuthChallenge>(Kind.AUTH_CHALLENGE)

        // Lifetime sanity check that doesn't depend on the two clocks agreeing.
        val lifetimeMs = challenge.expiresAt - challenge.issuedAt
        if (lifetimeMs <= 0 || lifetimeMs > TapLogin.CHALLENGE_LIFETIME_SECONDS * 1000 + 1000 ||
            challenge.serverNonce.size != 32 || !TapLoginId.isValid(challenge.challengeID)
        ) {
            throw TapLoginException.MalformedMessage()
        }

        val hash = Transcripts.auth(
            computerID = computer.id,
            computerPublicKey = computer.publicKey,
            hello = hello,
            challengeID = challenge.challengeID,
            serverEphemeral = challenge.serverEphemeral,
            serverNonce = challenge.serverNonce,
            issuedAt = challenge.issuedAt,
            expiresAt = challenge.expiresAt,
            account = challenge.account,
        )
        if (!Signatures.verify(challenge.signature, hash, computer.publicKey)) throw TapLoginException.BadSignature()

        val shared = P256.sharedSecret(ephemeral.private, challenge.serverEphemeral)
        channel = SecureChannel.session(shared, hash, isClient = true)
        transcriptHash = hash
        challengeID = challenge.challengeID
        return ChallengeInfo(challenge.account, challenge.computerName, lifetimeMs / 1000.0)
    }

    /** The bytes the device key must sign. */
    fun assertionInput(): ByteArray =
        Transcripts.assertionInput(transcriptHash ?: throw TapLoginException.MalformedMessage())

    fun makeAssertion(signature: ByteArray): Envelope {
        val id = challengeID ?: throw TapLoginException.MalformedMessage()
        val channel = channel ?: throw TapLoginException.MalformedMessage()
        return Envelope.sealed(Kind.AUTH_ASSERTION, AuthAssertion(id, signature), channel)
    }

    fun handleResult(envelope: Envelope): AuthResult {
        val channel = channel ?: throw TapLoginException.MalformedMessage()
        return envelope.decodeSealed(Kind.AUTH_RESULT, channel)
    }
}

/** The phone's half of pairing (same steps as the Swift `PairingClientSession`). */
class PairingClientSession(
    val invitation: PairingInvitation,
    val deviceID: String,
    deviceName: String,
    private val devicePublicKey: ByteArray,
) {
    private val deviceName: String = deviceName.truncateCodePoints(64)
    private val phoneNonce = SecureRandomBytes.bytes(32)
    private val channel = SecureChannel.pairing(invitation.secret, invitation.pairingID, isClient = true)

    /** The bytes the device key signs to prove possession. */
    val transcriptHash: ByteArray = Transcripts.pairing(
        invitation = invitation,
        deviceID = deviceID,
        deviceName = this.deviceName,
        devicePublicKey = devicePublicKey,
        phoneNonce = phoneNonce,
    )

    /** Six-digit code to show; it must match the one on the Mac. */
    val confirmationCode: String = PairingCode.code(transcriptHash, invitation.secret)

    fun makeRequest(signature: ByteArray): Envelope = Envelope.sealed(
        Kind.PAIR_REQUEST,
        PairRequest(
            pairingID = invitation.pairingID,
            deviceID = deviceID,
            deviceName = deviceName,
            devicePublicKey = devicePublicKey,
            phoneNonce = phoneNonce,
            signature = signature,
        ),
        channel,
    )

    /** Verifies the Mac's acceptance signature with the key from the QR code. */
    fun handleResponse(envelope: Envelope, nowMillis: Long = System.currentTimeMillis()): PairedComputer {
        val response = envelope.decodeSealed<PairResponse>(Kind.PAIR_RESPONSE, channel)
        if (!response.accepted) throw TapLoginException.PairingRejected()
        val input = Transcripts.pairAcceptInput(transcriptHash, response.account)
        if (!Signatures.verify(response.signature, input, invitation.computerPublicKey)) {
            throw TapLoginException.BadSignature()
        }
        return PairedComputer(
            id = invitation.computerID,
            name = response.computerName,
            publicKey = invitation.computerPublicKey,
            account = response.account,
            deviceID = deviceID,
            pairedAtMillis = nowMillis,
        )
    }
}

internal fun String.truncateCodePoints(max: Int): String {
    if (codePointCount(0, length) <= max) return this
    return substring(0, offsetByCodePoints(0, max))
}
