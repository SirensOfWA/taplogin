package com.taplogin.core

import java.security.SecureRandom
import java.util.Base64

/**
 * Protocol-wide constants. These mirror `Shared/TapLoginCore/Constants.swift`
 * exactly; changing any value is a protocol version bump on every platform.
 */
object TapLogin {
    const val PROTOCOL_VERSION: Int = 1

    /** Bonjour / DNS-SD service type advertised by the Mac companion. */
    const val BONJOUR_SERVICE_TYPE = "_taplogin._tcp"

    /** Prefix of the Bonjour instance name. The full name is `TapLogin-<computerID>`. */
    const val BONJOUR_NAME_PREFIX = "TapLogin-"

    /** How long a challenge stays valid after the Mac issues it (seconds). */
    const val CHALLENGE_LIFETIME_SECONDS: Long = 20

    /** How long a pairing QR code stays valid (seconds). */
    const val PAIRING_WINDOW_SECONDS: Long = 120

    /** Largest frame either side accepts, in bytes. */
    const val MAX_FRAME_SIZE: Int = 16 * 1024

    /** Deadline for one network step (connect, read or write), in milliseconds. */
    const val NETWORK_TIMEOUT_MS: Int = 8_000

    /** Domain-separation labels; identical strings to the Swift side. */
    object Label {
        const val AUTH_TRANSCRIPT = "TapLogin-auth-transcript-v1"
        const val ASSERTION = "TapLogin-assertion-v1"
        const val PAIR_TRANSCRIPT = "TapLogin-pair-transcript-v1"
        const val PAIR_ACCEPT = "TapLogin-pair-accept-v1"
        const val PAIR_CHANNEL = "TapLogin-pair-channel-v1"
        const val PAIR_CODE = "TapLogin-pair-code-v1"
        const val SESSION_CLIENT_TO_SERVER = "TapLogin-session-c2s-v1"
        const val SESSION_SERVER_TO_CLIENT = "TapLogin-session-s2c-v1"
        const val PAIR_CLIENT_TO_SERVER = "TapLogin-pair-c2s-v1"
        const val PAIR_SERVER_TO_CLIENT = "TapLogin-pair-s2c-v1"
    }
}

/** Random identifiers: 16 random bytes as unpadded base64url (22 characters). */
object TapLoginId {
    fun random(): String = Base64Url.encode(SecureRandomBytes.bytes(16))

    fun isValid(id: String): Boolean {
        if (id.length != 22) return false
        val data = Base64Url.decode(id) ?: return false
        return data.size == 16
    }
}

object Base64Url {
    private val alphabet = Regex("^[A-Za-z0-9_-]*$")

    fun encode(data: ByteArray): String =
        Base64.getUrlEncoder().withoutPadding().encodeToString(data)

    /** Returns null for anything outside the base64url alphabet or of impossible length. */
    fun decode(text: String): ByteArray? {
        if (!alphabet.matches(text)) return null
        if (text.length % 4 == 1) return null
        return try {
            Base64.getUrlDecoder().decode(text)
        } catch (e: IllegalArgumentException) {
            null
        }
    }
}

object SecureRandomBytes {
    private val random = SecureRandom()

    fun bytes(count: Int): ByteArray = ByteArray(count).also { random.nextBytes(it) }
}

/** Errors with the same wording the iPhone app uses. */
sealed class TapLoginException(message: String) : Exception(message) {
    class MalformedMessage : TapLoginException("The message was malformed.")
    class UnsupportedVersion : TapLoginException("The other side runs an incompatible TapLogin version.")
    class FrameTooLarge : TapLoginException("The message was too large.")
    class ConnectionClosed : TapLoginException("The connection closed.")
    class Timeout : TapLoginException("The computer did not answer in time.")
    class BadSignature : TapLoginException("A signature did not verify.")
    class DecryptionFailed : TapLoginException("A message failed its integrity check.")
    class UnknownComputer : TapLoginException("This computer is not paired with this phone.")
    class UnknownDevice : TapLoginException("This phone is not registered on that computer.")
    class ChallengeExpired : TapLoginException("The request expired. Tap again.")
    class ChallengeReused : TapLoginException("That request was already used.")
    class PairingClosed : TapLoginException("Pairing is not open on the computer.")
    class PairingRejected : TapLoginException("Pairing was rejected on the computer.")
    class RateLimited : TapLoginException("Too many attempts. Wait a minute and try again.")
    class Revoked : TapLoginException("This phone has been revoked on that computer.")
    class NotEnrolled : TapLoginException("Your account is not enrolled on that computer.")
    class BiometryFailed : TapLoginException("Fingerprint or face unlock did not succeed.")
    class ComputerNotFound : TapLoginException(
        "Couldn't find that computer on this network. Check that the phone and the Mac are on the same Wi-Fi and TapLogin is running on the Mac."
    )
    class Remote(text: String) : TapLoginException(text)
}
