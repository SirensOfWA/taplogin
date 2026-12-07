package com.taplogin.android.net

import android.app.Activity
import com.taplogin.android.data.AppStore
import com.taplogin.android.security.Biometrics
import com.taplogin.android.security.DeviceKeys
import com.taplogin.core.AuthAction
import com.taplogin.core.AuthClientSession
import com.taplogin.core.AuthResult
import com.taplogin.core.ChallengeInfo
import com.taplogin.core.FramedConnection
import com.taplogin.core.PairedComputer
import com.taplogin.core.PairingClientSession
import com.taplogin.core.PairingInvitation
import com.taplogin.core.TapLoginException
import com.taplogin.core.TapLoginId
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import java.net.InetSocketAddress

/** Talks to a Mac's TapLogin companion over the local network. Same flow as the iPhone app. */
class TapLoginClient(private val activity: Activity, private val store: AppStore) {
    private val finder = MacFinder(activity)

    // MARK: Pairing

    class PairingDraft(val invitation: PairingInvitation, val session: PairingClientSession) {
        /** Six digits the person compares with the Mac's screen. */
        val confirmationCode: String get() = session.confirmationCode
    }

    /** Step 1: create this computer's Keystore key and the confirmation code. Nothing is sent yet. */
    fun preparePairing(invitation: PairingInvitation, deviceName: String): PairingDraft {
        // Allow a little clock skew; the Mac enforces the real deadline.
        if (System.currentTimeMillis() / 1000 > invitation.expiresAt + 30) throw TapLoginException.PairingClosed()
        val publicKey = DeviceKeys.create(invitation.computerID)
        val session = PairingClientSession(invitation, TapLoginId.random(), deviceName, publicKey)
        return PairingDraft(invitation, session)
    }

    /** Step 2: prove possession of the key with biometrics, send, and wait while the person approves on the Mac. */
    suspend fun completePairing(draft: PairingDraft): PairedComputer {
        val computerId = draft.invitation.computerID
        try {
            val signature = Biometrics.unlock(
                activity,
                title = "Pair with ${draft.invitation.computerName}",
                subtitle = "Code ${draft.confirmationCode}",
                signature = DeviceKeys.signatureFor(computerId),
            )
            signature.update(draft.session.transcriptHash)
            val request = draft.session.makeRequest(signature.sign())

            return withContext(Dispatchers.IO) {
                val address = finder.find(draft.invitation.bonjourName)
                FramedConnection.connect(address).use { connection ->
                    connection.send(request)
                    // The Mac waits up to 60 s for the person to compare codes.
                    val computer = draft.session.handleResponse(connection.receive(timeoutMs = 75_000))
                    computer.copy(lastHost = address.hostString, lastPort = address.port)
                }
            }
        } catch (e: Throwable) {
            DeviceKeys.delete(computerId)
            throw e
        }
    }

    // MARK: Authentication

    class VerifyResult(val result: AuthResult, val milliseconds: Long)

    /**
     * One tap: connect and fetch the signed challenge while the biometric
     * prompt runs in parallel, then sign and send.
     */
    suspend fun verify(computer: PairedComputer): VerifyResult = coroutineScope {
        val started = System.currentTimeMillis()
        val session = AuthClientSession(computer, AuthAction.VERIFY)
        val pending = DeviceKeys.signatureFor(computer.id)

        val network = async(Dispatchers.IO) {
            val (connection, address) = connect(computer)
            try {
                connection.send(session.makeHello())
                val info = session.handleChallenge(connection.receive())
                // If the prompt was cancelled meanwhile, close instead of handing back an orphan.
                coroutineContext.ensureActive()
                Triple(connection, address, info)
            } catch (e: Throwable) {
                connection.close()
                throw e
            }
        }
        val biometrics = async {
            Biometrics.unlock(activity, "Verify on ${computer.name}", "As ${computer.account}", pending)
        }

        // The challenge must verify against the pinned Mac key before anything is signed.
        val (connection, address, info) = network.await()
        connection.use {
            val signature = biometrics.await()
            checkAccount(info, computer)
            signature.update(session.assertionInput())
            val assertion = session.makeAssertion(signature.sign())
            val result = withContext(Dispatchers.IO) {
                connection.send(assertion)
                session.handleResult(connection.receive())
            }
            store.update(
                computer.copy(
                    lastVerifiedAtMillis = System.currentTimeMillis(),
                    lastHost = address.hostString,
                    lastPort = address.port,
                ),
            )
            VerifyResult(result, System.currentTimeMillis() - started)
        }
    }

    private fun checkAccount(info: ChallengeInfo, computer: PairedComputer) {
        if (info.account != computer.account) throw TapLoginException.NotEnrolled()
    }

    /** Tries the last address first (fast path), then DNS-SD discovery. */
    private suspend fun connect(computer: PairedComputer): Pair<FramedConnection, InetSocketAddress> {
        val host = computer.lastHost
        val port = computer.lastPort
        if (host != null && port != null) {
            val cached = InetSocketAddress(host, port)
            try {
                return FramedConnection.connect(cached, timeoutMs = 1_200) to cached
            } catch (e: Exception) {
                // Address changed; fall through to discovery.
            }
        }
        val address = finder.find(computer.bonjourName)
        return FramedConnection.connect(address) to address
    }
}
