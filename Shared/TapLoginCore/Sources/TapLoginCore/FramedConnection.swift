#if canImport(Network)
import Foundation
import Network

/// Length-prefixed JSON envelopes over a TCP `NWConnection`.
/// Frame = 4-byte big-endian length + `Envelope` JSON.
public final class FramedConnection {
    public let connection: NWConnection
    private let queue: DispatchQueue

    public init(connection: NWConnection, queue: DispatchQueue = DispatchQueue(label: "taplogin.connection")) {
        self.connection = connection
        self.queue = queue
    }

    /// Client side: connect to a Mac by its Bonjour instance name.
    public static func toBonjourService(named name: String) -> FramedConnection {
        let endpoint = NWEndpoint.service(name: name, type: TapLogin.bonjourServiceType, domain: "local.", interface: nil)
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = false
        return FramedConnection(connection: NWConnection(to: endpoint, using: parameters))
    }

    /// Text key for rate limiting, e.g. "192.168.1.20".
    public var remoteKey: String {
        switch connection.endpoint {
        case .hostPort(let host, _): return "\(host)"
        default: return "\(connection.endpoint)"
        }
    }

    /// Starts the connection and waits until it is ready.
    public func start(timeout: TimeInterval = TapLogin.networkTimeout) async throws {
        try await withDeadline(timeout, onTimeout: { [connection] in connection.cancel() }) { [connection, queue] in
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let once = Once()
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        once.run { continuation.resume() }
                    case .failed(let error):
                        once.run { continuation.resume(throwing: error) }
                    case .waiting(let error):
                        // e.g. Local Network permission denied or service not found.
                        once.run { continuation.resume(throwing: error) }
                    case .cancelled:
                        once.run { continuation.resume(throwing: TapLoginError.connectionClosed) }
                    default:
                        break
                    }
                }
                connection.start(queue: queue)
            }
        }
    }

    /// Server side: the listener hands us an accepted connection.
    public func startAccepted() {
        connection.start(queue: queue)
    }

    public func send(_ envelope: Envelope, timeout: TimeInterval = TapLogin.networkTimeout) async throws {
        let body = try WireCoding.encode(envelope)
        guard body.count <= TapLogin.maxFrameSize else { throw TapLoginError.frameTooLarge }
        var length = UInt32(body.count).bigEndian
        let frame = withUnsafeBytes(of: &length) { Data($0) } + body
        try await withDeadline(timeout, onTimeout: { [connection] in connection.cancel() }) { [connection] in
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                connection.send(content: frame, completion: .contentProcessed { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                })
            }
        }
    }

    public func receive(timeout: TimeInterval = TapLogin.networkTimeout) async throws -> Envelope {
        try await withDeadline(timeout, onTimeout: { [connection] in connection.cancel() }) { [self] in
            let header = try await self.read(exactly: 4)
            let length = header.reduce(0) { ($0 << 8) | Int($1) }
            guard length > 0, length <= TapLogin.maxFrameSize else { throw TapLoginError.frameTooLarge }
            let body = try await self.read(exactly: length)
            return try WireCoding.decode(Envelope.self, from: body)
        }
    }

    public func close() {
        connection.cancel()
    }

    private func read(exactly count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, isComplete, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let data, data.count == count {
                    continuation.resume(returning: data)
                } else if isComplete {
                    continuation.resume(throwing: TapLoginError.connectionClosed)
                } else {
                    continuation.resume(throwing: TapLoginError.malformedMessage)
                }
            }
        }
    }
}

/// Runs `operation`, throwing `TapLoginError.timeout` if it takes longer than `seconds`.
/// `onTimeout` runs first so that a stuck network callback can be released
/// (cancelling the connection makes pending sends and receives complete).
public func withDeadline<T: Sendable>(_ seconds: TimeInterval, onTimeout: @escaping () -> Void = {},
                            _ operation: @escaping () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            onTimeout()
            throw TapLoginError.timeout
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else { throw TapLoginError.timeout }
        return first
    }
}

/// Ensures a continuation is resumed exactly once from a state handler that
/// may fire repeatedly.
final class Once {
    private var done = false
    private let lock = NSLock()
    func run(_ body: () -> Void) {
        lock.lock()
        let shouldRun = !done
        done = true
        lock.unlock()
        if shouldRun { body() }
    }
}
#endif
