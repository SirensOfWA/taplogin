import Foundation
import Network
import TapLoginCore

/// Local-network server. Advertises `_taplogin._tcp` over Bonjour as
/// `TapLogin-<computerID>` and handles two kinds of connection:
///  - pairing: one sealed `PairRequest`, local approval, sealed `PairResponse`
///  - authentication: `AuthHello` → `AuthChallenge` → `AuthAssertion` → `AuthResult`
/// Every connection carries exactly one exchange and is then closed.
final class AuthServer {
    struct Hooks {
        var isAcceptingRequests: () -> Bool
        var currentPairingWindow: () -> PairingWindow?
        /// Shows the pending phone and its code; resolves true only if the
        /// person at the Mac approves.
        var approvePairing: (PendingPairing) async -> Bool
        var pairingFinished: (PendingPairing, Bool) -> Void
        var authFinished: (AuthOutcome) -> Void
        var stateChanged: (String) -> Void
    }

    private let context: AuthServerContext
    private let identity: TapLoginSigner
    private let hooks: Hooks
    private let queue = DispatchQueue(label: "taplogin.server")
    private var listener: NWListener?
    private var activeConnections = 0
    private let maxConnections = 8

    init(context: AuthServerContext, identity: TapLoginSigner, hooks: Hooks) {
        self.context = context
        self.identity = identity
        self.hooks = hooks
    }

    func start() {
        do {
            let parameters = NWParameters.tcp
            parameters.includePeerToPeer = false
            let listener = try NWListener(using: parameters)
            listener.service = NWListener.Service(name: TapLogin.bonjourNamePrefix + context.computerID,
                                                  type: TapLogin.bonjourServiceType)
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                switch state {
                case .ready:
                    let port = listener?.port.map { String($0.rawValue) } ?? "?"
                    self?.hooks.stateChanged("Listening on port \(port)")
                case .failed(let error):
                    self?.hooks.stateChanged("Server failed: \(error.localizedDescription)")
                    // Typical cause: network change. Restart after a moment.
                    self?.queue.asyncAfter(deadline: .now() + 3) { self?.restart() }
                case .waiting(let error):
                    self?.hooks.stateChanged("Waiting for network: \(error.localizedDescription)")
                case .cancelled:
                    self?.hooks.stateChanged("Stopped")
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            hooks.stateChanged("Could not start server: \(error.localizedDescription)")
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func restart() {
        stop()
        start()
    }

    private func accept(_ connection: NWConnection) {
        // Runs on `queue`, so the counter needs no extra lock.
        guard activeConnections < maxConnections else {
            connection.cancel()
            return
        }
        activeConnections += 1
        let framed = FramedConnection(connection: connection)
        framed.startAccepted()
        Task {
            await self.serve(framed)
            framed.close()
            self.queue.async { self.activeConnections -= 1 }
        }
    }

    private func serve(_ connection: FramedConnection) async {
        do {
            let first = try await connection.receive()
            switch first.kind {
            case .authHello:
                try await serveAuth(first, on: connection)
            case .pairRequest:
                try await servePairing(first, on: connection)
            default:
                try? await connection.send(Self.failure(.unsupported, "Unsupported request."))
            }
        } catch {
            // Connection dropped, timed out or sent garbage. Nothing to answer.
        }
    }

    private func serveAuth(_ hello: Envelope, on connection: FramedConnection) async throws {
        guard hooks.isAcceptingRequests() else {
            try await connection.send(Self.failure(.denied, "TapLogin is paused on this computer."))
            return
        }
        let session = AuthServerSession(context: context, remoteKey: connection.remoteKey)
        let (reply, refused) = session.handleHello(hello)
        try await connection.send(reply)
        if let refused {
            hooks.authFinished(refused)
            return
        }
        // The user is now looking at Face ID / Touch ID on the phone.
        let assertion: Envelope
        do {
            assertion = try await connection.receive(timeout: TapLogin.challengeLifetime + 2)
        } catch {
            hooks.authFinished(.failure(deviceID: nil, reason: "phone did not complete authentication"))
            throw error
        }
        let (result, outcome) = session.handleAssertion(assertion)
        try? await connection.send(result)
        hooks.authFinished(outcome)
    }

    private func servePairing(_ request: Envelope, on connection: FramedConnection) async throws {
        guard let window = hooks.currentPairingWindow(), window.isUsable() else {
            try await connection.send(Self.failure(.pairingClosed, TapLoginError.pairingClosed.description))
            return
        }
        let session = PairingServerSession(window: window, identity: identity, account: NSUserName())
        let pending: PendingPairing
        do {
            pending = try session.handleRequest(request)
        } catch {
            try await connection.send(Self.failure(.denied, "Pairing failed. Scan a fresh code."))
            return
        }
        let approved = await hooks.approvePairing(pending)
        try await connection.send(try session.makeResponse(accepted: approved))
        hooks.pairingFinished(pending, approved)
    }

    private static func failure(_ code: Failure.Code, _ message: String) -> Envelope {
        (try? Envelope.plain(.failure, Failure(code, message))) ?? Envelope(kind: .failure, body: Data())
    }
}
