import XCTest
import CryptoKit
@testable import TapLoginCore

/// End-to-end protocol tests that run without a network or a phone:
/// `cd Shared/TapLoginCore && swift test` on any Mac with Xcode installed.
final class ProtocolTests: XCTestCase {
    let macIdentity = SoftwareSigner()
    let phoneKey = SoftwareSigner()
    let computerID = TapLoginID.random()
    let deviceID = TapLoginID.random()

    // MARK: Helpers

    func makeContext(devices: [RegisteredDevice], account: String = "alex",
                     clock: @escaping () -> Date = { Date() }) -> AuthServerContext {
        AuthServerContext(identity: macIdentity, computerID: computerID, computerName: "Studio iMac",
                          currentAccount: { account },
                          lookupDevice: { id in devices.first { $0.id == id } },
                          clock: clock)
    }

    func registeredPhone(revoked: Bool = false, account: String = "alex") -> RegisteredDevice {
        RegisteredDevice(id: deviceID, name: "Alex's iPhone", publicKey: phoneKey.publicKeyX963,
                         account: account, revoked: revoked)
    }

    func pairedComputer(publicKey: Data? = nil) -> PairedComputer {
        PairedComputer(id: computerID, name: "Studio iMac", publicKey: publicKey ?? macIdentity.publicKeyX963,
                       account: "alex", deviceID: deviceID)
    }

    /// Runs hello → challenge → assertion → result through JSON round trips.
    func runAuth(context: AuthServerContext, computer: PairedComputer, signer: TapLoginSigner) throws
        -> (AuthResult, AuthOutcome) {
        let server = AuthServerSession(context: context, remoteKey: "10.0.0.2")
        let client = AuthClientSession(computer: computer)
        let hello = try roundTrip(client.makeHello())
        let (challengeEnvelope, refused) = server.handleHello(hello)
        if let refused { XCTFail("hello refused: \(refused)") }
        _ = try client.handleChallenge(try roundTrip(challengeEnvelope))
        let signature = try signer.sign(try client.assertionInput())
        let (resultEnvelope, outcome) = server.handleAssertion(try roundTrip(client.makeAssertion(signature: signature)))
        let result = try client.handleResult(try roundTrip(resultEnvelope))
        return (result, outcome)
    }

    func roundTrip(_ envelope: Envelope) throws -> Envelope {
        try WireCoding.decode(Envelope.self, from: WireCoding.encode(envelope))
    }

    // MARK: Authentication

    func testSuccessfulVerification() throws {
        let context = makeContext(devices: [registeredPhone()])
        let (result, outcome) = try runAuth(context: context, computer: pairedComputer(), signer: phoneKey)
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.account, "alex")
        guard case .success(let device, .verify) = outcome else { return XCTFail("expected success") }
        XCTAssertEqual(device.id, deviceID)
    }

    func testImpersonatedComputerIsRejectedByPhone() throws {
        // The phone pinned a different Mac key, e.g. an attacker advertising
        // the same Bonjour name.
        let context = makeContext(devices: [registeredPhone()])
        let impostorPin = SoftwareSigner().publicKeyX963
        let server = AuthServerSession(context: context, remoteKey: "x")
        let client = AuthClientSession(computer: pairedComputer(publicKey: impostorPin))
        let (challenge, _) = server.handleHello(try client.makeHello())
        XCTAssertThrowsError(try client.handleChallenge(challenge)) { error in
            XCTAssertEqual(error as? TapLoginError, .badSignature)
        }
    }

    func testWrongDeviceKeyIsRejected() throws {
        let context = makeContext(devices: [registeredPhone()])
        let thief = SoftwareSigner()   // right device ID, wrong private key
        XCTAssertThrowsError(try runAuth(context: context, computer: pairedComputer(), signer: thief))
    }

    func testUnknownDeviceIsRejected() throws {
        let context = makeContext(devices: [])
        let server = AuthServerSession(context: context, remoteKey: "x")
        let client = AuthClientSession(computer: pairedComputer())
        let (reply, refused) = server.handleHello(try client.makeHello())
        XCTAssertEqual(reply.kind, .failure)
        XCTAssertNotNil(refused)
    }

    func testRevokedDeviceIsRejected() throws {
        let context = makeContext(devices: [registeredPhone(revoked: true)])
        let server = AuthServerSession(context: context, remoteKey: "x")
        let (reply, _) = server.handleHello(try AuthClientSession(computer: pairedComputer()).makeHello())
        XCTAssertEqual(reply.kind, .failure)
    }

    func testAccountMustMatchLoggedInUser() throws {
        let context = makeContext(devices: [registeredPhone(account: "sam")], account: "alex")
        let server = AuthServerSession(context: context, remoteKey: "x")
        let (reply, _) = server.handleHello(try AuthClientSession(computer: pairedComputer()).makeHello())
        XCTAssertEqual(reply.kind, .failure)
    }

    func testExpiredChallengeIsRejected() throws {
        var now = Date()
        let context = makeContext(devices: [registeredPhone()], clock: { now })
        let server = AuthServerSession(context: context, remoteKey: "x")
        let client = AuthClientSession(computer: pairedComputer())
        let (challenge, _) = server.handleHello(try client.makeHello())
        _ = try client.handleChallenge(challenge)
        now = now.addingTimeInterval(TapLogin.challengeLifetime + 1)
        let assertion = try client.makeAssertion(signature: try phoneKey.sign(try client.assertionInput()))
        let (reply, outcome) = server.handleAssertion(assertion)
        XCTAssertEqual(reply.kind, .failure)
        XCTAssertEqual(outcome, .failure(deviceID: deviceID, reason: "challenge expired"))
    }

    func testReplayedAssertionIsRejected() throws {
        let context = makeContext(devices: [registeredPhone()])
        let server = AuthServerSession(context: context, remoteKey: "x")
        let client = AuthClientSession(computer: pairedComputer())
        let (challenge, _) = server.handleHello(try client.makeHello())
        _ = try client.handleChallenge(challenge)
        let assertion = try client.makeAssertion(signature: try phoneKey.sign(try client.assertionInput()))
        let (first, _) = server.handleAssertion(assertion)
        XCTAssertEqual(first.kind, .authResult)

        // Same captured assertion on a new connection that never got a challenge.
        let attacker = AuthServerSession(context: context, remoteKey: "x")
        let (second, _) = attacker.handleAssertion(assertion)
        XCTAssertEqual(second.kind, .failure)
        // Same connection, second try.
        let (third, _) = server.handleAssertion(assertion)
        XCTAssertEqual(third.kind, .failure)
    }

    func testUnlockActionRefusedInPhaseOne() throws {
        let context = makeContext(devices: [registeredPhone()])
        let server = AuthServerSession(context: context, remoteKey: "x")
        let client = AuthClientSession(computer: pairedComputer(), action: .unlock)
        let (reply, _) = server.handleHello(try client.makeHello())
        XCTAssertEqual(reply.kind, .failure)
    }

    func testRateLimitingLocksOutAfterRepeatedFailures() throws {
        let context = makeContext(devices: [registeredPhone()])
        var lastKind: Envelope.Kind = .authChallenge
        for _ in 0..<(context.limiter.maxPerKey + 1) {
            let server = AuthServerSession(context: context, remoteKey: "10.0.0.9")
            lastKind = server.handleHello(try AuthClientSession(computer: pairedComputer()).makeHello()).reply.kind
        }
        XCTAssertEqual(lastKind, .failure)
    }

    func testSuccessesDoNotTriggerRateLimit() throws {
        let context = makeContext(devices: [registeredPhone()])
        for _ in 0..<(context.limiter.maxPerKey * 2) {
            let (result, _) = try runAuth(context: context, computer: pairedComputer(), signer: phoneKey)
            XCTAssertTrue(result.ok)
        }
    }

    func testTamperedSealedMessageFails() throws {
        let context = makeContext(devices: [registeredPhone()])
        let server = AuthServerSession(context: context, remoteKey: "x")
        let client = AuthClientSession(computer: pairedComputer())
        let (challenge, _) = server.handleHello(try client.makeHello())
        _ = try client.handleChallenge(challenge)
        var assertion = try client.makeAssertion(signature: try phoneKey.sign(try client.assertionInput()))
        assertion.body[assertion.body.startIndex] ^= 0xFF
        let (reply, _) = server.handleAssertion(assertion)
        XCTAssertEqual(reply.kind, .failure)
    }

    // MARK: Pairing

    func testPairingRoundTrip() throws {
        let window = PairingWindow.open(computerID: computerID, computerName: "Studio iMac", identity: macIdentity)
        let invitation = try PairingInvitation.parse(try window.invitation.uri())
        XCTAssertEqual(invitation, window.invitation)

        let client = PairingClientSession(invitation: invitation, deviceID: deviceID, deviceName: "Alex's iPhone",
                                          devicePublicKey: phoneKey.publicKeyX963)
        let request = try client.makeRequest(signature: try phoneKey.sign(client.transcript()))
        let server = PairingServerSession(window: window, identity: macIdentity, account: "alex")
        let pending = try server.handleRequest(try roundTrip(request))
        XCTAssertEqual(pending.confirmationCode, client.confirmationCode())
        XCTAssertEqual(pending.device.publicKey, phoneKey.publicKeyX963)

        let computer = try client.handleResponse(try roundTrip(server.makeResponse(accepted: true)))
        XCTAssertEqual(computer.publicKey, macIdentity.publicKeyX963)
        XCTAssertEqual(computer.account, "alex")
        XCTAssertFalse(window.isUsable())
    }

    func testPairingQRCodeIsSingleUse() throws {
        let window = PairingWindow.open(computerID: computerID, computerName: "Mac", identity: macIdentity)
        func attempt() throws {
            let client = PairingClientSession(invitation: window.invitation, deviceID: TapLoginID.random(),
                                              deviceName: "Phone", devicePublicKey: phoneKey.publicKeyX963)
            let request = try client.makeRequest(signature: try phoneKey.sign(client.transcript()))
            _ = try PairingServerSession(window: window, identity: macIdentity, account: "alex").handleRequest(request)
        }
        XCTAssertNoThrow(try attempt())
        XCTAssertThrowsError(try attempt())
    }

    func testPairingWithoutQRSecretFails() throws {
        let window = PairingWindow.open(computerID: computerID, computerName: "Mac", identity: macIdentity)
        var forged = window.invitation
        forged.secret = SecureRandom.bytes(32)  // attacker guessed the rest from the network
        let client = PairingClientSession(invitation: forged, deviceID: deviceID, deviceName: "Evil",
                                          devicePublicKey: phoneKey.publicKeyX963)
        let request = try client.makeRequest(signature: try phoneKey.sign(client.transcript()))
        XCTAssertThrowsError(try PairingServerSession(window: window, identity: macIdentity, account: "alex")
            .handleRequest(request))
        XCTAssertTrue(window.isUsable(), "a failed attempt must not burn the QR code")
    }

    func testExpiredPairingWindowRefuses() throws {
        let start = Date()
        let window = PairingWindow.open(computerID: computerID, computerName: "Mac", identity: macIdentity, now: start)
        let client = PairingClientSession(invitation: window.invitation, deviceID: deviceID, deviceName: "Phone",
                                          devicePublicKey: phoneKey.publicKeyX963)
        let request = try client.makeRequest(signature: try phoneKey.sign(client.transcript()))
        let server = PairingServerSession(window: window, identity: macIdentity, account: "alex",
                                          clock: { start.addingTimeInterval(TapLogin.pairingWindow + 5) })
        XCTAssertThrowsError(try server.handleRequest(request))
    }

    // MARK: Tags and encoding

    func testTagPayloadRoundTripAndFitsNTAG213() throws {
        let payload = TagPayload(host: "taplogin.example.com", computerID: computerID)
        let parsed = TagPayload.parse(payload.url, allowedHosts: ["taplogin.example.com"])
        XCTAssertEqual(parsed, payload)
        XCTAssertLessThan(payload.ndefMessageSize, 137, "NTAG213 has 144 bytes; leave room for the TLV wrapper")
    }

    func testTagFromForeignDomainIsIgnored() {
        let url = URL(string: "https://evil.example.net/t/\(computerID)")!
        XCTAssertNil(TagPayload.parse(url, allowedHosts: ["taplogin.example.com"]))
        XCTAssertNil(TagPayload.parse(URL(string: "https://taplogin.example.com/t/notanid")!,
                                      allowedHosts: ["taplogin.example.com"]))
    }

    func testBase64URL() {
        for length in 0..<40 {
            let data = SecureRandom.bytes(length)
            XCTAssertEqual(Base64URL.decode(Base64URL.encode(data)), data)
        }
        XCTAssertNil(Base64URL.decode("a+b/"))
    }
}
