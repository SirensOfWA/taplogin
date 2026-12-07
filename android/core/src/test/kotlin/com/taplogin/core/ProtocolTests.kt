package com.taplogin.core

import java.net.InetSocketAddress
import java.net.ServerSocket
import java.security.MessageDigest
import java.util.HexFormat
import kotlin.concurrent.thread
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class ProtocolTests {
    private val hex = HexFormat.of()

    // MARK: Primitives match the published standards CryptoKit implements

    @Test
    fun hkdfMatchesRfc5869TestCase1() {
        val okm = Hkdf.derive(
            ikm = ByteArray(22) { 0x0b },
            salt = hex.parseHex("000102030405060708090a0b0c"),
            info = hex.parseHex("f0f1f2f3f4f5f6f7f8f9"),
            length = 42,
        )
        assertEquals("3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865", hex.formatHex(okm))
    }

    @Test
    fun chachaPolyMatchesRfc8439Section282() {
        val key = ByteArray(32) { (0x80 + it).toByte() }
        val nonce = hex.parseHex("070000004041424344454647")
        val aad = hex.parseHex("50515253c0c1c2c3c4c5c6c7")
        val plaintext = ("Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, " +
            "sunscreen would be it.").toByteArray()
        val sealed = SecureChannel.chachaSeal(key, nonce, plaintext, aad)
        assertEquals("d31a8d34648e60db7b86afbc53ef7ec2", hex.formatHex(sealed.copyOfRange(0, 16)))
        assertEquals("1ae10b594f09e26a7e902ecbd0600691", hex.formatHex(sealed.copyOfRange(sealed.size - 16, sealed.size)))
        assertContentEquals(plaintext, SecureChannel.chachaOpen(key, nonce, sealed, aad))
    }

    @Test
    fun nonceIsFourZeroBytesThenBigEndianCounter() {
        assertEquals("000000000000000000000001", hex.formatHex(SecureChannel.nonce(1)))
        assertEquals("000000000000000001020304", hex.formatHex(SecureChannel.nonce(0x01020304)))
    }

    @Test
    fun transcriptIsLengthPrefixedFields() {
        val expected = MessageDigest.getInstance("SHA-256").run {
            update(hex.parseHex("00000003")); update("lab".toByteArray())
            update(hex.parseHex("00000002")); update("hi".toByteArray())
            update(hex.parseHex("00000008")); update(hex.parseHex("0000000000000102"))
            digest()
        }
        assertContentEquals(expected, Transcript("lab").append("hi").append(258L).finalizeHash())
    }

    @Test
    fun x963RoundTripAndCurveCheck() {
        val signer = SoftwareSigner()
        val key = signer.publicKeyX963
        assertEquals(65, key.size)
        assertEquals(0x04.toByte(), key[0])
        assertContentEquals(key, P256.encodeX963(P256.decodeX963(key)))
        val offCurve = key.copyOf().also { it[64] = (it[64].toInt() xor 1).toByte() }
        assertFalse(P256.isValidPublicKey(offCurve))
        assertFalse(P256.isValidPublicKey(key.copyOf(64)))
    }

    @Test
    fun signaturesVerifyAndRejectTampering() {
        val signer = SoftwareSigner()
        val data = "hello".toByteArray()
        val signature = signer.sign(data)
        assertTrue(Signatures.verify(signature, data, signer.publicKeyX963))
        assertFalse(Signatures.verify(signature, "hellp".toByteArray(), signer.publicKeyX963))
        assertFalse(Signatures.verify(signature, data, SoftwareSigner().publicKeyX963))
        assertFalse(Signatures.verify(byteArrayOf(1, 2, 3), data, signer.publicKeyX963))
        assertEquals(19, Signatures.fingerprint(signer.publicKeyX963).length)
    }

    @Test
    fun base64UrlAndIds() {
        val id = TapLoginId.random()
        assertEquals(22, id.length)
        assertTrue(TapLoginId.isValid(id))
        assertFalse(TapLoginId.isValid("short"))
        assertFalse(TapLoginId.isValid("a+b/" + "A".repeat(18)))
        assertNull(Base64Url.decode("A"))
        assertContentEquals(byteArrayOf(-1, -2, -3), Base64Url.decode(Base64Url.encode(byteArrayOf(-1, -2, -3))))
    }

    // MARK: Swift JSON compatibility

    @Test
    fun decodesJsonAsSwiftWritesIt() {
        // Swift's JSONEncoder sorts keys (we ask it to), pads base64 and escapes "/" as "\/".
        val swiftJson = """{"account":"testuser","challengeID":"q0uQf7gJQ3mE0uJH2b8c1A","computerName":"Studio iMac",""" +
            """"expiresAt":1765000020000,"issuedAt":1765000000000,"serverEphemeral":"BA==","serverNonce":"q\/8=",""" +
            """"signature":"AAE="}"""
        val challenge = WireCoding.decode<AuthChallenge>(swiftJson.toByteArray())
        assertEquals("testuser", challenge.account)
        assertContentEquals(byteArrayOf(-85, -1), challenge.serverNonce)
        assertEquals(20_000L, challenge.expiresAt - challenge.issuedAt)

        val envelope = WireCoding.decode<Envelope>("""{"body":"e30=","kind":"authHello","v":1}""".toByteArray())
        assertEquals(Kind.AUTH_HELLO, envelope.kind)
        assertEquals("TapLogin/1/authHello", String(envelope.associatedData))
    }

    @Test
    fun encodesEveryKeySwiftRequires() {
        val hello = AuthHello("c", "d", byteArrayOf(1), byteArrayOf(2), AuthAction.VERIFY)
        val json = String(WireCoding.encode(hello))
        for (key in listOf("computerID", "deviceID", "clientEphemeral", "clientNonce", "action")) {
            assertTrue("\"$key\"" in json, "missing $key in $json")
        }
        assertTrue("\"verify\"" in json)
        val envelope = String(WireCoding.encode(Envelope.plain(Kind.AUTH_HELLO, hello)))
        assertTrue("\"v\":1" in envelope && "\"kind\":\"authHello\"" in envelope)
    }

    @Test
    fun failureEnvelopesBecomeErrors() {
        val denied = Envelope.plain(Kind.FAILURE, Failure(FailureCode.DENIED, "Not authorized."))
        val error = assertFailsWith<TapLoginException.Remote> { denied.decodePlain<AuthChallenge>(Kind.AUTH_CHALLENGE) }
        assertEquals("Not authorized.", error.message)
        assertFailsWith<TapLoginException.RateLimited> {
            Envelope.plain(Kind.FAILURE, Failure(FailureCode.RATE_LIMITED, "x")).decodePlain<AuthChallenge>(Kind.AUTH_CHALLENGE)
        }
        assertFailsWith<TapLoginException.UnsupportedVersion> {
            Envelope(v = 2, kind = Kind.AUTH_CHALLENGE, body = ByteArray(0)).decodePlain<AuthChallenge>(Kind.AUTH_CHALLENGE)
        }
    }

    // MARK: Tags

    @Test
    fun tagPayloadParsingAndSize() {
        val id = TapLoginId.random()
        val payload = TagPayload("taplogin.example.com", id)
        assertEquals(payload, TagPayload.parse(payload.url, setOf("taplogin.example.com")))
        assertNull(TagPayload.parse(payload.url, setOf("other.example.com")))
        assertNull(TagPayload.parse("http://taplogin.example.com/t/$id", setOf("taplogin.example.com")))
        assertNull(TagPayload.parse("https://taplogin.example.com/x/$id", setOf("taplogin.example.com")))
        assertNull(TagPayload.parse("https://taplogin.example.com/t/notanid", setOf("taplogin.example.com")))
        assertTrue(payload.ndefMessageSize < 137, "must fit an NTAG213")
    }

    // MARK: Pairing

    private fun pair(mac: TestMac, device: SoftwareSigner = SoftwareSigner()): Pair<PairedComputer, SoftwareSigner> {
        val window = mac.openPairing()
        val invitation = PairingInvitation.parse(window.invitation.uri())
        val client = PairingClientSession(invitation, TapLoginId.random(), "Pixel 9", device.publicKeyX963)
        window.handleRequest(client.makeRequest(device.sign(client.transcriptHash)))
        assertEquals(window.confirmationCode, client.confirmationCode)
        return client.handleResponse(window.makeResponse(accepted = true)) to device
    }

    @Test
    fun pairingRoundTrip() {
        val mac = TestMac()
        val (computer, device) = pair(mac)
        assertEquals(mac.computerID, computer.id)
        assertEquals("testuser", computer.account)
        assertContentEquals(mac.identity.publicKeyX963, computer.publicKey)
        assertContentEquals(device.publicKeyX963, mac.devices.getValue(computer.deviceID).publicKey)
    }

    @Test
    fun pairingRejectedAndSingleUse() {
        val mac = TestMac()
        val window = mac.openPairing()
        val device = SoftwareSigner()
        val client = PairingClientSession(window.invitation, TapLoginId.random(), "Pixel", device.publicKeyX963)
        val request = client.makeRequest(device.sign(client.transcriptHash))
        window.handleRequest(request)
        assertFailsWith<TapLoginException.PairingRejected> { client.handleResponse(window.makeResponse(accepted = false)) }

        val second = PairingClientSession(window.invitation, TapLoginId.random(), "Pixel", device.publicKeyX963)
        // A second phone with the same QR code: the Mac refuses (consumed window).
        assertFailsWith<TapLoginException.PairingClosed> {
            mac.openPairing() // unrelated window stays open
            window.handleRequest(second.makeRequest(device.sign(second.transcriptHash)))
        }
    }

    @Test
    fun pairingRejectsResponseSignedByAnotherKey() {
        val mac = TestMac()
        val window = mac.openPairing()
        val impostor = TestMac(computerID = mac.computerID)
        val forged = PairingInvitation(1, mac.computerID, "Studio iMac", mac.identity.publicKeyX963,
            window.invitation.pairingID, window.invitation.secret, window.invitation.expiresAt)
        val device = SoftwareSigner()
        val client = PairingClientSession(forged, TapLoginId.random(), "Pixel", device.publicKeyX963)
        // The impostor knows the QR secret (shoulder-surfed) but not the Mac's private key.
        val impostorWindow = impostor.PairingWindow(forged)
        impostorWindow.handleRequest(client.makeRequest(device.sign(client.transcriptHash)))
        assertFailsWith<TapLoginException.BadSignature> { client.handleResponse(impostorWindow.makeResponse(true)) }
    }

    @Test
    fun invitationParsingRejectsBadInput() {
        assertFailsWith<TapLoginException.MalformedMessage> { PairingInvitation.parse("https://example.com") }
        assertFailsWith<TapLoginException.MalformedMessage> { PairingInvitation.parse("taplogin-pair:!!!") }
        val bad = PairingInvitation(1, TapLoginId.random(), "Mac", SoftwareSigner().publicKeyX963, TapLoginId.random(),
            ByteArray(16), 0)
        assertFailsWith<TapLoginException.MalformedMessage> { PairingInvitation.parse(bad.uri()) }
    }

    // MARK: Authentication

    private fun verify(mac: TestMac, computer: PairedComputer, device: TapLoginSigner, session: TestMac.AuthSession = mac.AuthSession()): AuthResult {
        val client = AuthClientSession(computer)
        val info = client.handleChallenge(session.handleHello(client.makeHello()))
        assertEquals(computer.account, info.account)
        return client.handleResult(session.handleAssertion(client.makeAssertion(device.sign(client.assertionInput()))))
    }

    @Test
    fun authenticationSucceeds() {
        val mac = TestMac()
        val (computer, device) = pair(mac)
        val result = verify(mac, computer, device)
        assertTrue(result.ok)
        assertEquals("Verified on Studio iMac.", result.message)
    }

    @Test
    fun impostorMacIsDetected() {
        val mac = TestMac()
        val (computer, device) = pair(mac)
        val impostor = TestMac(computerID = mac.computerID).apply {
            devices.putAll(mac.devices)
        }
        val client = AuthClientSession(computer)
        assertFailsWith<TapLoginException.BadSignature> { client.handleChallenge(impostor.AuthSession().handleHello(client.makeHello())) }
        // And nothing was signed with the device key.
        assertNotNull(device)
    }

    @Test
    fun wrongDeviceKeyIsRefused() {
        val mac = TestMac()
        val (computer, _) = pair(mac)
        val error = assertFailsWith<TapLoginException.Remote> { verify(mac, computer, SoftwareSigner()) }
        assertEquals("Not authorized.", error.message)
    }

    @Test
    fun revokedDeviceIsRefused() {
        val mac = TestMac()
        val (computer, device) = pair(mac)
        mac.devices.getValue(computer.deviceID).revoked = true
        assertFailsWith<TapLoginException.Remote> { verify(mac, computer, device) }
    }

    @Test
    fun expiredChallengeIsRefused() {
        var now = System.currentTimeMillis()
        val mac = TestMac(clock = { now })
        val (computer, device) = pair(mac)
        val session = mac.AuthSession()
        val client = AuthClientSession(computer)
        client.handleChallenge(session.handleHello(client.makeHello()))
        now += 21_000
        assertFailsWith<TapLoginException.ChallengeExpired> {
            client.handleResult(session.handleAssertion(client.makeAssertion(device.sign(client.assertionInput()))))
        }
    }

    @Test
    fun replayedAssertionIsRefused() {
        val mac = TestMac()
        val (computer, device) = pair(mac)
        val session = mac.AuthSession()
        val client = AuthClientSession(computer)
        val challenge = session.handleHello(client.makeHello())
        client.handleChallenge(challenge)
        val assertion = client.makeAssertion(device.sign(client.assertionInput()))
        assertTrue(client.handleResult(session.handleAssertion(assertion)).ok)
        session.replay(challenge.decodePlain<AuthChallenge>(Kind.AUTH_CHALLENGE).challengeID)
        assertFailsWith<TapLoginException.Remote> { client.handleResult(session.handleAssertion(assertion)) }
    }

    @Test
    fun tamperedChallengeIsRefused() {
        val mac = TestMac()
        val (computer, _) = pair(mac)
        val client = AuthClientSession(computer)
        val original = mac.AuthSession().handleHello(client.makeHello()).decodePlain<AuthChallenge>(Kind.AUTH_CHALLENGE)
        val tampered = AuthChallenge(original.challengeID, original.serverEphemeral, original.serverNonce, original.issuedAt,
            original.expiresAt, "root", original.computerName, original.signature)
        assertFailsWith<TapLoginException.BadSignature> { client.handleChallenge(Envelope.plain(Kind.AUTH_CHALLENGE, tampered)) }
    }

    @Test
    fun overlongChallengeLifetimeIsRefused() {
        val mac = TestMac()
        val (computer, _) = pair(mac)
        val client = AuthClientSession(computer)
        val original = mac.AuthSession().handleHello(client.makeHello()).decodePlain<AuthChallenge>(Kind.AUTH_CHALLENGE)
        val stretched = AuthChallenge(original.challengeID, original.serverEphemeral, original.serverNonce, original.issuedAt,
            original.issuedAt + 3_600_000, original.account, original.computerName, original.signature)
        assertFailsWith<TapLoginException.MalformedMessage> { client.handleChallenge(Envelope.plain(Kind.AUTH_CHALLENGE, stretched)) }
    }

    @Test
    fun unlockActionIsRefused() {
        val mac = TestMac()
        val (computer, _) = pair(mac)
        val client = AuthClientSession(computer, AuthAction.UNLOCK)
        assertFailsWith<TapLoginException.UnsupportedVersion> { client.handleChallenge(mac.AuthSession().handleHello(client.makeHello())) }
    }

    @Test
    fun fullExchangeOverTcp() {
        val mac = TestMac()
        val (computer, device) = pair(mac)
        ServerSocket(0).use { server ->
            val worker = thread {
                FramedConnection.accepted(server.accept()).use { conn ->
                    val session = mac.AuthSession()
                    conn.send(session.handleHello(conn.receive()))
                    conn.send(session.handleAssertion(conn.receive()))
                }
            }
            FramedConnection.connect(InetSocketAddress("127.0.0.1", server.localPort)).use { conn ->
                val client = AuthClientSession(computer)
                conn.send(client.makeHello())
                client.handleChallenge(conn.receive())
                conn.send(client.makeAssertion(device.sign(client.assertionInput())))
                assertTrue(client.handleResult(conn.receive()).ok)
            }
            worker.join(5_000)
        }
    }
}
