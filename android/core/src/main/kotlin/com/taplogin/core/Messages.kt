package com.taplogin.core

import kotlinx.serialization.KSerializer
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.descriptors.PrimitiveKind
import kotlinx.serialization.descriptors.PrimitiveSerialDescriptor
import kotlinx.serialization.descriptors.SerialDescriptor
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlinx.serialization.decodeFromString
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.util.Base64

/**
 * Wire messages. Field names, enum values and JSON shapes are identical to
 * `Shared/TapLoginCore/Messages.swift`. Binary fields are standard padded
 * base64 strings, which is how Swift's JSONEncoder writes `Data`.
 */
object Base64Bytes : KSerializer<ByteArray> {
    override val descriptor: SerialDescriptor = PrimitiveSerialDescriptor("Base64Bytes", PrimitiveKind.STRING)

    override fun serialize(encoder: Encoder, value: ByteArray) {
        encoder.encodeString(Base64.getEncoder().encodeToString(value))
    }

    override fun deserialize(decoder: Decoder): ByteArray =
        try {
            Base64.getDecoder().decode(decoder.decodeString())
        } catch (e: IllegalArgumentException) {
            throw TapLoginException.MalformedMessage()
        }
}

typealias Bytes = @Serializable(with = Base64Bytes::class) ByteArray

object WireCoding {
    val json = Json {
        ignoreUnknownKeys = true
        encodeDefaults = true
        explicitNulls = false
    }

    inline fun <reified T> encode(value: T): ByteArray = json.encodeToString(value).toByteArray(Charsets.UTF_8)

    inline fun <reified T> decode(data: ByteArray): T =
        try {
            json.decodeFromString<T>(data.toString(Charsets.UTF_8))
        } catch (e: TapLoginException) {
            throw e
        } catch (e: Exception) {
            throw TapLoginException.MalformedMessage()
        }
}

@Serializable
enum class Kind(val raw: String) {
    @SerialName("pairRequest") PAIR_REQUEST("pairRequest"),
    @SerialName("pairResponse") PAIR_RESPONSE("pairResponse"),
    @SerialName("authHello") AUTH_HELLO("authHello"),
    @SerialName("authChallenge") AUTH_CHALLENGE("authChallenge"),
    @SerialName("authAssertion") AUTH_ASSERTION("authAssertion"),
    @SerialName("authResult") AUTH_RESULT("authResult"),
    @SerialName("failure") FAILURE("failure"),
}

/** One frame on the wire. Sealed bodies authenticate "TapLogin/<v>/<kind>". */
@Serializable
class Envelope(val v: Int = TapLogin.PROTOCOL_VERSION, val kind: Kind, val body: Bytes) {
    val associatedData: ByteArray get() = "TapLogin/$v/${kind.raw}".toByteArray(Charsets.UTF_8)

    fun checkHeader(expected: Kind) {
        if (v != TapLogin.PROTOCOL_VERSION) throw TapLoginException.UnsupportedVersion()
        if (kind == Kind.FAILURE) {
            val failure = runCatching { WireCoding.decode<Failure>(body) }.getOrNull()
            if (failure != null) throw failure.asException()
        }
        if (kind != expected) throw TapLoginException.MalformedMessage()
    }

    inline fun <reified T> decodePlain(expected: Kind): T {
        checkHeader(expected)
        return WireCoding.decode(body)
    }

    inline fun <reified T> decodeSealed(expected: Kind, channel: SecureChannel): T {
        checkHeader(expected)
        return WireCoding.decode(channel.open(body, associatedData))
    }

    companion object {
        inline fun <reified T> plain(kind: Kind, value: T): Envelope = Envelope(kind = kind, body = WireCoding.encode(value))

        inline fun <reified T> sealed(kind: Kind, value: T, channel: SecureChannel): Envelope {
            val empty = Envelope(kind = kind, body = ByteArray(0))
            return Envelope(kind = kind, body = channel.seal(WireCoding.encode(value), empty.associatedData))
        }
    }
}

// MARK: - Pairing

/** Contents of the Mac's pairing QR code: `taplogin-pair:` + base64url(JSON). */
@Serializable
class PairingInvitation(
    val v: Int,
    val computerID: String,
    val computerName: String,
    val computerPublicKey: Bytes,
    val pairingID: String,
    val secret: Bytes,
    /** Unix time in seconds. */
    val expiresAt: Long,
) {
    val bonjourName: String get() = TapLogin.BONJOUR_NAME_PREFIX + computerID

    fun uri(): String = URI_PREFIX + Base64Url.encode(WireCoding.encode(this))

    companion object {
        const val URI_PREFIX = "taplogin-pair:"

        fun parse(uri: String): PairingInvitation {
            val text = uri.trim()
            if (!text.startsWith(URI_PREFIX)) throw TapLoginException.MalformedMessage()
            val data = Base64Url.decode(text.removePrefix(URI_PREFIX)) ?: throw TapLoginException.MalformedMessage()
            val invitation = WireCoding.decode<PairingInvitation>(data)
            if (invitation.v != TapLogin.PROTOCOL_VERSION) throw TapLoginException.UnsupportedVersion()
            if (!TapLoginId.isValid(invitation.computerID) || !TapLoginId.isValid(invitation.pairingID) ||
                invitation.secret.size != 32 || !P256.isValidPublicKey(invitation.computerPublicKey)
            ) {
                throw TapLoginException.MalformedMessage()
            }
            return invitation
        }
    }
}

@Serializable
class PairRequest(
    val pairingID: String,
    val deviceID: String,
    val deviceName: String,
    val devicePublicKey: Bytes,
    val phoneNonce: Bytes,
    val signature: Bytes,
)

@Serializable
class PairResponse(
    val accepted: Boolean,
    val reason: String? = null,
    val computerName: String,
    val account: String,
    val signature: Bytes,
)

// MARK: - Authentication

@Serializable
enum class AuthAction(val raw: String) {
    /** Prove presence and identity to the companion. Never unlocks macOS. */
    @SerialName("verify") VERIFY("verify"),

    /** Reserved for a later phase. The current Mac companion refuses it. */
    @SerialName("unlock") UNLOCK("unlock"),
}

@Serializable
class AuthHello(
    val computerID: String,
    val deviceID: String,
    val clientEphemeral: Bytes,
    val clientNonce: Bytes,
    val action: AuthAction,
)

@Serializable
class AuthChallenge(
    val challengeID: String,
    val serverEphemeral: Bytes,
    val serverNonce: Bytes,
    /** Milliseconds since 1970. */
    val issuedAt: Long,
    val expiresAt: Long,
    val account: String,
    val computerName: String,
    val signature: Bytes,
)

@Serializable
class AuthAssertion(val challengeID: String, val signature: Bytes)

@Serializable
class AuthResult(val ok: Boolean, val message: String, val account: String, val computerName: String)

@Serializable
enum class FailureCode {
    @SerialName("denied") DENIED,
    @SerialName("rateLimited") RATE_LIMITED,
    @SerialName("expired") EXPIRED,
    @SerialName("pairingClosed") PAIRING_CLOSED,
    @SerialName("unsupported") UNSUPPORTED,
}

@Serializable
class Failure(val code: FailureCode, val message: String) {
    fun asException(): TapLoginException = when (code) {
        FailureCode.RATE_LIMITED -> TapLoginException.RateLimited()
        FailureCode.EXPIRED -> TapLoginException.ChallengeExpired()
        FailureCode.PAIRING_CLOSED -> TapLoginException.PairingClosed()
        FailureCode.UNSUPPORTED -> TapLoginException.UnsupportedVersion()
        FailureCode.DENIED -> TapLoginException.Remote(message)
    }
}

/** Transcript construction; field order identical to the Swift `Transcripts`. */
object Transcripts {
    fun auth(
        computerID: String,
        computerPublicKey: ByteArray,
        hello: AuthHello,
        challengeID: String,
        serverEphemeral: ByteArray,
        serverNonce: ByteArray,
        issuedAt: Long,
        expiresAt: Long,
        account: String,
    ): ByteArray = Transcript(TapLogin.Label.AUTH_TRANSCRIPT)
        .append(computerID)
        .append(computerPublicKey)
        .append(hello.deviceID)
        .append(hello.action.raw)
        .append(hello.clientEphemeral)
        .append(hello.clientNonce)
        .append(challengeID)
        .append(serverEphemeral)
        .append(serverNonce)
        .append(issuedAt)
        .append(expiresAt)
        .append(account)
        .finalizeHash()

    fun assertionInput(transcriptHash: ByteArray): ByteArray = TapLogin.Label.ASSERTION.utf8() + transcriptHash

    fun pairing(
        invitation: PairingInvitation,
        deviceID: String,
        deviceName: String,
        devicePublicKey: ByteArray,
        phoneNonce: ByteArray,
    ): ByteArray = Transcript(TapLogin.Label.PAIR_TRANSCRIPT)
        .append(invitation.computerID)
        .append(invitation.computerPublicKey)
        .append(invitation.pairingID)
        .append(deviceID)
        .append(deviceName)
        .append(devicePublicKey)
        .append(phoneNonce)
        .finalizeHash()

    fun pairAcceptInput(transcriptHash: ByteArray, account: String): ByteArray =
        Transcript(TapLogin.Label.PAIR_ACCEPT).append(transcriptHash).append(account).finalizeHash()
}
