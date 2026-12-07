package com.taplogin.android.security

import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyInfo
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import android.security.keystore.StrongBoxUnavailableException
import com.taplogin.core.P256
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.PrivateKey
import java.security.Signature
import java.security.spec.ECGenParameterSpec

/**
 * Hardware-backed device keys, one per paired computer.
 *
 * Each key is a P-256 signing key generated inside the Android Keystore
 * (StrongBox secure element when the phone has one, otherwise the TEE). It
 * can't be exported, every single signature needs a fresh strong-biometric
 * check, and enrolling a new fingerprint or face destroys it, so the phone
 * must pair again. This mirrors the iPhone's Secure Enclave key with
 * `.biometryCurrentSet`.
 */
object DeviceKeys {
    private const val PROVIDER = "AndroidKeyStore"

    class KeyChangedException : Exception(
        "Your fingerprints or face data changed, so the key for this computer was destroyed. Remove the computer and pair again."
    )

    class MissingKeyException : Exception("The key for this computer is missing. Remove the computer and pair again.")

    class NoBiometricsException : Exception(
        "Set up a fingerprint or face unlock (Class 3 / strong) in Android Settings first."
    )

    private fun alias(computerId: String) = "taplogin-device-$computerId"

    private fun keyStore(): KeyStore = KeyStore.getInstance(PROVIDER).apply { load(null) }

    /** Creates (replacing any existing) the key for [computerId]. Returns its X9.63 public key. */
    fun create(computerId: String): ByteArray {
        delete(computerId)
        try {
            generate(computerId, strongBox = true)
        } catch (e: StrongBoxUnavailableException) {
            generate(computerId, strongBox = false)
        } catch (e: IllegalStateException) {
            // Thrown when no strong biometric is enrolled.
            throw NoBiometricsException()
        } catch (e: java.security.InvalidAlgorithmParameterException) {
            if (e.cause is IllegalStateException) throw NoBiometricsException()
            throw e
        }
        return publicKey(computerId)
    }

    private fun generate(computerId: String, strongBox: Boolean) {
        val builder = KeyGenParameterSpec.Builder(alias(computerId), KeyProperties.PURPOSE_SIGN)
            .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
            .setDigests(KeyProperties.DIGEST_SHA256)
            .setUserAuthenticationRequired(true)
            .setInvalidatedByBiometricEnrollment(true)
            .setIsStrongBoxBacked(strongBox)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            // 0 seconds = every use needs its own biometric check.
            builder.setUserAuthenticationParameters(0, KeyProperties.AUTH_BIOMETRIC_STRONG)
        } else {
            @Suppress("DEPRECATION")
            builder.setUserAuthenticationValidityDurationSeconds(-1)
        }
        val generator = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, PROVIDER)
        generator.initialize(builder.build())
        generator.generateKeyPair()
    }

    fun publicKey(computerId: String): ByteArray {
        val certificate = keyStore().getCertificate(alias(computerId)) ?: throw MissingKeyException()
        return P256.encodeX963(certificate.publicKey)
    }

    fun exists(computerId: String): Boolean = keyStore().containsAlias(alias(computerId))

    fun delete(computerId: String) {
        val store = keyStore()
        if (store.containsAlias(alias(computerId))) store.deleteEntry(alias(computerId))
    }

    /**
     * A Signature ready for a biometric prompt. After the prompt succeeds it
     * can sign exactly one message.
     */
    fun signatureFor(computerId: String): Signature {
        val key = keyStore().getKey(alias(computerId), null) as? PrivateKey ?: throw MissingKeyException()
        return try {
            Signature.getInstance("SHA256withECDSA").apply { initSign(key) }
        } catch (e: KeyPermanentlyInvalidatedException) {
            throw KeyChangedException()
        }
    }

    /** "StrongBox", "Trusted Execution Environment" or "Software" for the settings screen. */
    fun storageDescription(computerId: String): String {
        val key = keyStore().getKey(alias(computerId), null) as? PrivateKey ?: return "Missing"
        val info = KeyFactory.getInstance(key.algorithm, PROVIDER).getKeySpec(key, KeyInfo::class.java)
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            when (info.securityLevel) {
                KeyProperties.SECURITY_LEVEL_STRONGBOX -> "StrongBox secure element"
                KeyProperties.SECURITY_LEVEL_TRUSTED_ENVIRONMENT -> "Trusted Execution Environment"
                KeyProperties.SECURITY_LEVEL_SOFTWARE -> "Software (not hardware-backed)"
                else -> "Hardware-backed"
            }
        } else {
            @Suppress("DEPRECATION")
            if (info.isInsideSecureHardware) "Hardware-backed" else "Software (not hardware-backed)"
        }
    }
}
