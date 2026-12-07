package com.taplogin.core

import java.math.BigInteger
import java.nio.ByteBuffer
import java.security.AlgorithmParameters
import java.security.GeneralSecurityException
import java.security.KeyFactory
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.PrivateKey
import java.security.PublicKey
import java.security.Signature
import java.security.interfaces.ECPublicKey
import java.security.spec.ECFieldFp
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECParameterSpec
import java.security.spec.ECPoint
import java.security.spec.ECPublicKeySpec
import javax.crypto.Cipher
import javax.crypto.KeyAgreement
import javax.crypto.Mac
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec

// MARK: - Transcript hashing

/**
 * SHA-256 over a label and a list of fields, each written as a 4-byte
 * big-endian length followed by its bytes. Byte-for-byte the same as the
 * Swift `Transcript`.
 */
class Transcript(label: String) {
    private val digest = MessageDigest.getInstance("SHA-256")

    init {
        append(label.toByteArray(Charsets.UTF_8))
    }

    fun append(data: ByteArray): Transcript {
        digest.update(ByteBuffer.allocate(4).putInt(data.size).array())
        digest.update(data)
        return this
    }

    fun append(text: String): Transcript = append(text.toByteArray(Charsets.UTF_8))

    fun append(value: Long): Transcript = append(ByteBuffer.allocate(8).putLong(value).array())

    fun finalizeHash(): ByteArray = digest.digest()
}

fun sha256(data: ByteArray): ByteArray = MessageDigest.getInstance("SHA-256").digest(data)

// MARK: - P-256 helpers

object P256 {
    /** Curve parameters for secp256r1 / prime256v1 / NIST P-256. */
    val params: ECParameterSpec by lazy {
        val parameters = AlgorithmParameters.getInstance("EC")
        parameters.init(ECGenParameterSpec("secp256r1"))
        parameters.getParameterSpec(ECParameterSpec::class.java)
    }

    /** Uncompressed X9.63 encoding: 0x04 || X (32 bytes) || Y (32 bytes). */
    fun encodeX963(key: PublicKey): ByteArray {
        val point = (key as ECPublicKey).w
        return byteArrayOf(0x04) + fixed32(point.affineX) + fixed32(point.affineY)
    }

    /**
     * Parses an uncompressed X9.63 key and checks that the point lies on the
     * curve (some providers skip that check, which would allow invalid-curve
     * attacks on ECDH).
     */
    fun decodeX963(data: ByteArray): PublicKey {
        if (data.size != 65 || data[0] != 0x04.toByte()) throw TapLoginException.MalformedMessage()
        val x = BigInteger(1, data.copyOfRange(1, 33))
        val y = BigInteger(1, data.copyOfRange(33, 65))
        val curve = params.curve
        val p = (curve.field as ECFieldFp).p
        if (x >= p || y >= p) throw TapLoginException.MalformedMessage()
        val left = y.multiply(y).mod(p)
        val right = x.pow(3).add(curve.a.multiply(x)).add(curve.b).mod(p)
        if (left != right) throw TapLoginException.MalformedMessage()
        return try {
            KeyFactory.getInstance("EC").generatePublic(ECPublicKeySpec(ECPoint(x, y), params))
        } catch (e: GeneralSecurityException) {
            throw TapLoginException.MalformedMessage()
        }
    }

    fun isValidPublicKey(data: ByteArray): Boolean =
        try {
            decodeX963(data); true
        } catch (e: Exception) {
            false
        }

    /** A fresh software key pair, used for the ephemeral ECDH keys. */
    fun generateKeyPair(): KeyPair {
        val generator = KeyPairGenerator.getInstance("EC")
        generator.initialize(ECGenParameterSpec("secp256r1"))
        return generator.generateKeyPair()
    }

    /** Raw ECDH shared secret (the X coordinate), as CryptoKit's `SharedSecret` holds it. */
    fun sharedSecret(privateKey: PrivateKey, peerX963: ByteArray): ByteArray {
        val agreement = KeyAgreement.getInstance("ECDH")
        agreement.init(privateKey)
        agreement.doPhase(decodeX963(peerX963), true)
        return agreement.generateSecret()
    }

    private fun fixed32(value: BigInteger): ByteArray {
        val bytes = value.toByteArray()
        return when {
            bytes.size == 32 -> bytes
            bytes.size > 32 -> bytes.copyOfRange(bytes.size - 32, bytes.size)
            else -> ByteArray(32 - bytes.size) + bytes
        }
    }
}

// MARK: - Signing

/** Anything that can make a DER ECDSA P-256 / SHA-256 signature. */
interface TapLoginSigner {
    /** Uncompressed X9.63 public key (65 bytes). */
    val publicKeyX963: ByteArray

    fun sign(data: ByteArray): ByteArray
}

/** In-memory key, used only by tests. The Android app uses Keystore keys. */
class SoftwareSigner(private val keyPair: KeyPair = P256.generateKeyPair()) : TapLoginSigner {
    override val publicKeyX963: ByteArray = P256.encodeX963(keyPair.public)

    override fun sign(data: ByteArray): ByteArray {
        val signature = Signature.getInstance("SHA256withECDSA")
        signature.initSign(keyPair.private)
        signature.update(data)
        return signature.sign()
    }
}

object Signatures {
    /** Verifies a DER ECDSA P-256 / SHA-256 signature; false for any malformed input. */
    fun verify(signature: ByteArray, data: ByteArray, publicKeyX963: ByteArray): Boolean =
        try {
            val verifier = Signature.getInstance("SHA256withECDSA")
            verifier.initVerify(P256.decodeX963(publicKeyX963))
            verifier.update(data)
            verifier.verify(signature)
        } catch (e: Exception) {
            false
        }

    /** Short, human-comparable fingerprint, e.g. "3F9A-12CE-0B77-41D2". Same as the Mac shows. */
    fun fingerprint(x963: ByteArray): String {
        val digest = sha256(x963).copyOfRange(0, 8)
        return (digest.indices step 2).joinToString("-") {
            "%02X%02X".format(digest[it].toInt() and 0xFF, digest[it + 1].toInt() and 0xFF)
        }
    }
}

// MARK: - Key derivation

object Hkdf {
    fun hmacSha256(key: ByteArray, data: ByteArray): ByteArray {
        val mac = Mac.getInstance("HmacSHA256")
        // An empty HMAC key is legal; SecretKeySpec rejects it, so substitute one zero block,
        // which HMAC treats identically (keys are zero-padded to the block size).
        mac.init(SecretKeySpec(if (key.isEmpty()) ByteArray(64) else key, "HmacSHA256"))
        return mac.doFinal(data)
    }

    /** RFC 5869 HKDF-SHA256. */
    fun derive(ikm: ByteArray, salt: ByteArray, info: ByteArray, length: Int): ByteArray {
        require(length in 1..(255 * 32))
        val prk = hmacSha256(salt, ikm)
        val out = java.io.ByteArrayOutputStream()
        var block = ByteArray(0)
        var counter = 1
        while (out.size() < length) {
            block = hmacSha256(prk, block + info + byteArrayOf(counter.toByte()))
            out.write(block)
            counter++
        }
        return out.toByteArray().copyOf(length)
    }
}

// MARK: - Encrypted channel

/**
 * ChaCha20-Poly1305 with implicit counter nonces (4 zero bytes + 8-byte
 * big-endian counter), output = ciphertext || 16-byte tag. Identical to
 * the Swift `SecureChannel`.
 */
class SecureChannel(private val sendKey: ByteArray, private val receiveKey: ByteArray) {
    private var sendCounter = 0L
    private var receiveCounter = 0L

    companion object {
        fun session(sharedSecret: ByteArray, transcriptHash: ByteArray, isClient: Boolean): SecureChannel {
            val c2s = Hkdf.derive(sharedSecret, transcriptHash, TapLogin.Label.SESSION_CLIENT_TO_SERVER.utf8(), 32)
            val s2c = Hkdf.derive(sharedSecret, transcriptHash, TapLogin.Label.SESSION_SERVER_TO_CLIENT.utf8(), 32)
            return if (isClient) SecureChannel(c2s, s2c) else SecureChannel(s2c, c2s)
        }

        fun pairing(secret: ByteArray, pairingId: String, isClient: Boolean): SecureChannel {
            val salt = pairingId.utf8()
            val c2s = Hkdf.derive(secret, salt, TapLogin.Label.PAIR_CLIENT_TO_SERVER.utf8(), 32)
            val s2c = Hkdf.derive(secret, salt, TapLogin.Label.PAIR_SERVER_TO_CLIENT.utf8(), 32)
            return if (isClient) SecureChannel(c2s, s2c) else SecureChannel(s2c, c2s)
        }

        internal fun nonce(counter: Long): ByteArray = ByteArray(4) + ByteBuffer.allocate(8).putLong(counter).array()

        /** JDK 11+ calls it "ChaCha20-Poly1305"; Android (API 28+) calls it "ChaCha20/Poly1305/NoPadding". */
        internal fun newCipher(): Cipher {
            for (name in listOf("ChaCha20-Poly1305", "ChaCha20/Poly1305/NoPadding")) {
                try {
                    return Cipher.getInstance(name)
                } catch (e: GeneralSecurityException) {
                    // try the next name
                }
            }
            throw IllegalStateException("ChaCha20-Poly1305 is not available on this device.")
        }

        fun chachaSeal(key: ByteArray, nonce: ByteArray, plaintext: ByteArray, aad: ByteArray): ByteArray {
            val cipher = newCipher()
            cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "ChaCha20"), IvParameterSpec(nonce))
            cipher.updateAAD(aad)
            return cipher.doFinal(plaintext)
        }

        fun chachaOpen(key: ByteArray, nonce: ByteArray, sealed: ByteArray, aad: ByteArray): ByteArray {
            val cipher = newCipher()
            cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "ChaCha20"), IvParameterSpec(nonce))
            cipher.updateAAD(aad)
            return cipher.doFinal(sealed)
        }
    }

    fun seal(plaintext: ByteArray, associatedData: ByteArray): ByteArray {
        val sealed = chachaSeal(sendKey, nonce(sendCounter), plaintext, associatedData)
        sendCounter++
        return sealed
    }

    fun open(sealed: ByteArray, associatedData: ByteArray): ByteArray {
        if (sealed.size < 16) throw TapLoginException.DecryptionFailed()
        val plaintext = try {
            chachaOpen(receiveKey, nonce(receiveCounter), sealed, associatedData)
        } catch (e: GeneralSecurityException) {
            throw TapLoginException.DecryptionFailed()
        }
        receiveCounter++
        return plaintext
    }
}

// MARK: - Pairing confirmation code

object PairingCode {
    /** Six digits derived from the pairing transcript and the QR secret; matches the Mac's screen. */
    fun code(transcriptHash: ByteArray, secret: ByteArray): String {
        val mac = Hkdf.hmacSha256(secret, TapLogin.Label.PAIR_CODE.utf8() + transcriptHash)
        val value = ByteBuffer.wrap(mac, 0, 4).int.toLong() and 0xFFFF_FFFFL
        return "%06d".format(value % 1_000_000)
    }
}

internal fun String.utf8(): ByteArray = toByteArray(Charsets.UTF_8)
