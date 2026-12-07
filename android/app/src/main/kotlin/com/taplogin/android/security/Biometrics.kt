package com.taplogin.android.security

import android.app.Activity
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.os.Build
import android.os.CancellationSignal
import com.taplogin.core.TapLoginException
import kotlinx.coroutines.suspendCancellableCoroutine
import java.security.Signature
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/** Strong (Class 3) biometrics through the system BiometricPrompt, bound to a Keystore signature. */
object Biometrics {
    fun isAvailable(activity: Activity): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val manager = activity.getSystemService(BiometricManager::class.java) ?: return false
            return manager.canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG) == BiometricManager.BIOMETRIC_SUCCESS
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val manager = activity.getSystemService(BiometricManager::class.java) ?: return false
            @Suppress("DEPRECATION")
            return manager.canAuthenticate() == BiometricManager.BIOMETRIC_SUCCESS
        }
        // Android 9 has no query API; key creation fails cleanly if nothing is enrolled.
        return true
    }

    /**
     * Shows the prompt and returns [signature] unlocked for one use.
     * Throws [TapLoginException.BiometryFailed] if the person cancels or fails.
     */
    suspend fun unlock(activity: Activity, title: String, subtitle: String, signature: Signature): Signature =
        suspendCancellableCoroutine { continuation ->
            val cancel = CancellationSignal()
            val executor = activity.mainExecutor
            val builder = BiometricPrompt.Builder(activity)
                .setTitle(title)
                .setSubtitle(subtitle)
                .setNegativeButton("Cancel", executor) { _, _ ->
                    if (continuation.isActive) continuation.resumeWithException(TapLoginException.BiometryFailed())
                }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                builder.setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                builder.setConfirmationRequired(false)
            }
            val callback = object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                    val unlocked = result.cryptoObject?.signature
                    if (!continuation.isActive) return
                    if (unlocked != null) continuation.resume(unlocked)
                    else continuation.resumeWithException(TapLoginException.BiometryFailed())
                }

                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                    if (continuation.isActive) continuation.resumeWithException(TapLoginException.BiometryFailed())
                }
            }
            continuation.invokeOnCancellation { cancel.cancel() }
            builder.build().authenticate(BiometricPrompt.CryptoObject(signature), cancel, executor, callback)
        }
}
