package com.taplogin.core

/**
 * A line-for-line Kotlin port of the Mac side of the protocol
 * (`AuthServerSession` and `PairingServerSession` in Swift), used only to
 * exercise the Android client end to end in unit tests.
 */
class TestMac(
    val identity: TapLoginSigner = SoftwareSigner(),
    val computerID: String = TapLoginId.random(),
    var computerName: String = "Studio iMac",
    var account: String = "testuser",
    var clock: () -> Long = { System.currentTimeMillis() },
) {
    class Device(val id: String, val name: String, val publicKey: ByteArray, val account: String, var revoked: Boolean = false)

    private class Pending(val transcriptHash: ByteArray, val channel: SecureChannel, val device: Device, val expiresAt: Long)

    val devices = mutableMapOf<String, Device>()
    private val challenges = mutableMapOf<String, Pending>()

    // MARK: Pairing

    inner class PairingWindow(val invitation: PairingInvitation) {
        private var consumed = false
        // The Mac makes a fresh pairing session (and channel) for every connection.
        private var channel = SecureChannel.pairing(invitation.secret, invitation.pairingID, isClient = false)
        private var transcriptHash: ByteArray? = null
        var confirmationCode: String? = null
            private set
        private var pendingDevice: Device? = null

        fun handleRequest(envelope: Envelope) {
            channel = SecureChannel.pairing(invitation.secret, invitation.pairingID, isClient = false)
            val request = envelope.decodeSealed<PairRequest>(Kind.PAIR_REQUEST, channel)
            require(request.pairingID == invitation.pairingID && TapLoginId.isValid(request.deviceID) &&
                request.phoneNonce.size == 32 && request.deviceName.isNotEmpty() &&
                P256.isValidPublicKey(request.devicePublicKey)) { "malformed" }
            val hash = Transcripts.pairing(invitation, request.deviceID, request.deviceName, request.devicePublicKey, request.phoneNonce)
            if (!Signatures.verify(request.signature, hash, request.devicePublicKey)) throw TapLoginException.BadSignature()
            if (consumed || clock() / 1000 > invitation.expiresAt) throw TapLoginException.PairingClosed()
            consumed = true
            transcriptHash = hash
            confirmationCode = PairingCode.code(hash, invitation.secret)
            pendingDevice = Device(request.deviceID, request.deviceName, request.devicePublicKey, account)
        }

        fun makeResponse(accepted: Boolean): Envelope {
            val hash = transcriptHash ?: error("no request")
            val signature = if (accepted) identity.sign(Transcripts.pairAcceptInput(hash, account)) else ByteArray(0)
            if (accepted) pendingDevice?.let { devices[it.id] = it }
            return Envelope.sealed(
                Kind.PAIR_RESPONSE,
                PairResponse(accepted, if (accepted) null else "Pairing was rejected on the computer.", computerName, account, signature),
                channel,
            )
        }
    }

    fun openPairing(): PairingWindow = PairingWindow(
        PairingInvitation(
            v = TapLogin.PROTOCOL_VERSION,
            computerID = computerID,
            computerName = computerName,
            computerPublicKey = identity.publicKeyX963,
            pairingID = TapLoginId.random(),
            secret = SecureRandomBytes.bytes(32),
            expiresAt = clock() / 1000 + TapLogin.PAIRING_WINDOW_SECONDS,
        ),
    )

    // MARK: Authentication

    inner class AuthSession {
        private var issued: String? = null
        private var deviceID: String? = null

        fun handleHello(envelope: Envelope): Envelope {
            val hello = try {
                envelope.decodePlain<AuthHello>(Kind.AUTH_HELLO)
            } catch (e: Exception) {
                return failure(FailureCode.UNSUPPORTED, "Unsupported request.")
            }
            deviceID = hello.deviceID
            val device = devices[hello.deviceID]
            if (hello.computerID != computerID || hello.clientNonce.size != 32 || device == null || device.revoked ||
                device.account != account
            ) {
                return failure(FailureCode.DENIED, "Not authorized.")
            }
            if (hello.action != AuthAction.VERIFY) return failure(FailureCode.UNSUPPORTED, "This computer does not support that action.")

            val now = clock()
            val serverEphemeral = P256.generateKeyPair()
            val serverEphemeralX963 = P256.encodeX963(serverEphemeral.public)
            val serverNonce = SecureRandomBytes.bytes(32)
            val challengeID = TapLoginId.random()
            val expiresAt = now + TapLogin.CHALLENGE_LIFETIME_SECONDS * 1000
            val hash = Transcripts.auth(computerID, identity.publicKeyX963, hello, challengeID, serverEphemeralX963,
                serverNonce, now, expiresAt, account)
            val signature = identity.sign(hash)
            val shared = P256.sharedSecret(serverEphemeral.private, hello.clientEphemeral)
            challenges[challengeID] = Pending(hash, SecureChannel.session(shared, hash, isClient = false), device, expiresAt)
            issued = challengeID
            return Envelope.plain(
                Kind.AUTH_CHALLENGE,
                AuthChallenge(challengeID, serverEphemeralX963, serverNonce, now, expiresAt, account, computerName, signature),
            )
        }

        fun handleAssertion(envelope: Envelope): Envelope {
            val challengeID = issued ?: return failure(FailureCode.DENIED, "Not authorized.")
            issued = null
            val pending = challenges.remove(challengeID) ?: return failure(FailureCode.DENIED, "Not authorized.")
            if (clock() > pending.expiresAt) return failure(FailureCode.EXPIRED, TapLoginException.ChallengeExpired().message!!)
            return try {
                val assertion = envelope.decodeSealed<AuthAssertion>(Kind.AUTH_ASSERTION, pending.channel)
                check(assertion.challengeID == challengeID)
                val current = devices[pending.device.id]
                check(current != null && !current.revoked)
                check(Signatures.verify(assertion.signature, Transcripts.assertionInput(pending.transcriptHash), current.publicKey))
                Envelope.sealed(Kind.AUTH_RESULT, AuthResult(true, "Verified on $computerName.", current.account, computerName), pending.channel)
            } catch (e: Exception) {
                failure(FailureCode.DENIED, "Not authorized.")
            }
        }

        /** Replays a challenge ID that was already redeemed. */
        fun replay(challengeID: String) {
            issued = challengeID
        }
    }

    private fun failure(code: FailureCode, message: String) = Envelope.plain(Kind.FAILURE, Failure(code, message))
}
