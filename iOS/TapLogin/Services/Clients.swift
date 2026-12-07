import Foundation
import LocalAuthentication
import TapLoginCore

/// Talks to a Mac's TapLogin companion over the local network.
enum TapLoginClient {

    // MARK: Pairing

    struct PairingDraft {
        let invitation: PairingInvitation
        let deviceID: String
        let session: PairingClientSession
        /// Six digits the person compares with the Mac's screen.
        let confirmationCode: String
    }

    /// Step 1: create this computer's Secure Enclave key
    /// and compute the confirmation code. Nothing is sent yet.
    static func preparePairing(invitation: PairingInvitation, deviceName: String) throws -> PairingDraft {
        guard Int64(Date().timeIntervalSince1970) <= invitation.expiresAt + 30 else {   // allow small clock skew
            throw TapLoginError.pairingClosed
        }
        let publicKey = try DeviceKeys.create(for: invitation.computerID)
        let deviceID = TapLoginID.random()
        let session = PairingClientSession(invitation: invitation, deviceID: deviceID,
                                           deviceName: deviceName, devicePublicKey: publicKey)
        return PairingDraft(invitation: invitation, deviceID: deviceID, session: session,
                            confirmationCode: session.confirmationCode())
    }

    /// Step 2: prove possession of the key with biometrics, send the request,
    /// and wait while the person approves on the Mac.
    static func completePairing(_ draft: PairingDraft) async throws -> PairedComputer {
        do {
            let context = try await DeviceKeys.authenticate(reason: "Pair with \(draft.invitation.computerName)")
            let signer = try DeviceKeys.signer(for: draft.invitation.computerID, context: context)
            let request = try draft.session.makeRequest(signature: try signer.sign(draft.session.transcript()))

            let connection = FramedConnection.toBonjourService(named: draft.invitation.bonjourName)
            defer { connection.close() }
            try await connection.start()
            try await connection.send(request)
            // The Mac waits up to 60 s for the person to compare codes.
            let response = try await connection.receive(timeout: 75)
            return try draft.session.handleResponse(response)
        } catch {
            DeviceKeys.delete(for: draft.invitation.computerID)
            throw error
        }
    }

    // MARK: Authentication

    struct VerifyResult {
        let result: AuthResult
        let milliseconds: Int
    }

    /// One tap: connect and fetch the signed challenge while Face ID runs in
    /// parallel, then sign and send. Typical total on a home network: well
    /// under the 3-second target (see docs/TESTING_IMAC.md for measuring).
    static func verify(computer: PairedComputer) async throws -> VerifyResult {
        let started = Date()
        let session = AuthClientSession(computer: computer, action: .verify)
        let connection = FramedConnection.toBonjourService(named: computer.bonjourName)
        defer { connection.close() }

        async let biometrics: LAContext = DeviceKeys.authenticate(
            reason: "Verify \(computer.account) on \(computer.name)")
        async let challenge: ChallengeInfo = fetchChallenge(connection: connection, session: session)

        // The challenge must verify against the pinned Mac key before we sign anything.
        let info = try await challenge
        let context = try await biometrics
        guard info.account == computer.account else { throw TapLoginError.notEnrolled }

        let signer = try DeviceKeys.signer(for: computer.id, context: context)
        let signature = try signer.sign(try session.assertionInput())
        try await connection.send(try session.makeAssertion(signature: signature))
        let result = try session.handleResult(try await connection.receive())
        return VerifyResult(result: result, milliseconds: Int(Date().timeIntervalSince(started) * 1000))
    }

    private static func fetchChallenge(connection: FramedConnection, session: AuthClientSession) async throws -> ChallengeInfo {
        try await connection.start()
        try await connection.send(try session.makeHello())
        return try session.handleChallenge(try await connection.receive())
    }
}
