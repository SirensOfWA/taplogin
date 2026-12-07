import CoreNFC
import Foundation
import TapLoginCore

/// In-app NFC scanning and tag writing with Core NFC.
///
/// Reading in the background (phone not in the app) needs no code here: iOS
/// reads the tag's universal link, shows a notification, and on tap opens
/// the app with the URL (handled in `TapLoginApp`). This class covers the
/// in-app "Scan Tag" button and the administrator's Tag Setup screen.
final class NFCService: NSObject {
    enum NFCError: LocalizedError {
        case unavailable, noURL, readOnly, tooSmall(Int), cancelled, failed(String)
        var errorDescription: String? {
            switch self {
            case .unavailable: return "NFC isn't available on this device."
            case .noURL: return "That tag has no link on it."
            case .readOnly: return "That tag is locked and can't be written."
            case .tooSmall(let capacity): return "That tag only holds \(capacity) bytes."
            case .cancelled: return "Scanning was cancelled."
            case .failed(let text): return text
            }
        }
    }

    static var isAvailable: Bool { NFCNDEFReaderSession.readingAvailable }

    private var session: NFCNDEFReaderSession?
    private var readContinuation: CheckedContinuation<URL, Error>?
    private var writeContinuation: CheckedContinuation<Void, Error>?
    private var messageToWrite: NFCNDEFMessage?
    private var lockAfterWrite = false

    // MARK: Read

    /// Shows the system scan sheet and returns the first URI on the tag.
    @MainActor
    func scanForURL() async throws -> URL {
        guard Self.isAvailable else { throw NFCError.unavailable }
        return try await withCheckedThrowingContinuation { continuation in
            readContinuation = continuation
            let session = NFCNDEFReaderSession(delegate: self, queue: nil, invalidateAfterFirstRead: true)
            session.alertMessage = "Hold the top of your iPhone near the TapLogin tag on your Mac."
            self.session = session
            session.begin()
        }
    }

    // MARK: Write

    /// Writes `payload` as a single NDEF URI record. With `lock`, the tag is
    /// made permanently read-only afterwards so nobody can overwrite it with
    /// a different link.
    @MainActor
    func write(_ payload: TagPayload, lock: Bool) async throws {
        guard Self.isAvailable else { throw NFCError.unavailable }
        guard let record = NFCNDEFPayload.wellKnownTypeURIPayload(url: payload.url) else {
            throw NFCError.failed("Could not encode the link.")
        }
        messageToWrite = NFCNDEFMessage(records: [record])
        lockAfterWrite = lock
        return try await withCheckedThrowingContinuation { continuation in
            writeContinuation = continuation
            let session = NFCNDEFReaderSession(delegate: self, queue: nil, invalidateAfterFirstRead: false)
            session.alertMessage = "Hold your iPhone near a blank NTAG213, NTAG215 or NTAG216 tag."
            self.session = session
            session.begin()
        }
    }

    private func finishRead(_ result: Result<URL, Error>) {
        guard let continuation = readContinuation else { return }
        readContinuation = nil
        continuation.resume(with: result)
    }

    private func finishWrite(_ result: Result<Void, Error>) {
        guard let continuation = writeContinuation else { return }
        writeContinuation = nil
        continuation.resume(with: result)
    }
}

extension NFCService: NFCNDEFReaderSessionDelegate {
    func readerSessionDidBecomeActive(_ session: NFCNDEFReaderSession) {}

    func readerSession(_ session: NFCNDEFReaderSession, didInvalidateWithError error: Error) {
        let nfcError = error as? NFCReaderError
        let mapped: Error
        switch nfcError?.code {
        case .readerSessionInvalidationErrorUserCanceled, .readerSessionInvalidationErrorFirstNDEFTagRead:
            mapped = NFCError.cancelled
        default:
            mapped = NFCError.failed(error.localizedDescription)
        }
        finishRead(.failure(mapped))
        finishWrite(.failure(mapped))
        self.session = nil
    }

    /// Read path (invalidateAfterFirstRead = true).
    func readerSession(_ session: NFCNDEFReaderSession, didDetectNDEFs messages: [NFCNDEFMessage]) {
        let url = messages
            .flatMap(\.records)
            .compactMap { $0.wellKnownTypeURIPayload() }
            .first
        if let url { finishRead(.success(url)) } else { finishRead(.failure(NFCError.noURL)) }
    }

    /// Write path. Implementing this method makes Core NFC hand us the tag
    /// itself instead of calling `didDetectNDEFs`.
    func readerSession(_ session: NFCNDEFReaderSession, didDetect tags: [NFCNDEFTag]) {
        guard writeContinuation != nil else {
            // Read session: read the message from the first tag ourselves.
            guard let tag = tags.first else { return }
            session.connect(to: tag) { error in
                if let error { session.invalidate(errorMessage: error.localizedDescription); return }
                tag.readNDEF { message, error in
                    if let url = message?.records.compactMap({ $0.wellKnownTypeURIPayload() }).first {
                        session.alertMessage = "Tag read."
                        session.invalidate()
                        self.finishRead(.success(url))
                    } else {
                        session.invalidate(errorMessage: "No TapLogin link on this tag.")
                        self.finishRead(.failure(error ?? NFCError.noURL))
                    }
                }
            }
            return
        }
        guard tags.count == 1, let tag = tags.first, let message = messageToWrite else {
            session.alertMessage = "More than one tag found. Present only one."
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { session.restartPolling() }
            return
        }
        session.connect(to: tag) { error in
            if let error { return self.fail(session, error.localizedDescription) }
            tag.queryNDEFStatus { status, capacity, error in
                if let error { return self.fail(session, error.localizedDescription) }
                switch status {
                case .notSupported:
                    return self.fail(session, "This tag doesn't support NDEF.")
                case .readOnly:
                    return self.fail(session, NFCError.readOnly.localizedDescription)
                case .readWrite:
                    guard message.length <= capacity else {
                        return self.fail(session, NFCError.tooSmall(capacity).localizedDescription)
                    }
                    tag.writeNDEF(message) { error in
                        if let error { return self.fail(session, error.localizedDescription) }
                        guard self.lockAfterWrite else { return self.succeed(session, "Tag written.") }
                        tag.writeLock { error in
                            if let error { return self.fail(session, "Written, but locking failed: \(error.localizedDescription)") }
                            self.succeed(session, "Tag written and locked.")
                        }
                    }
                @unknown default:
                    self.fail(session, "Unknown tag status.")
                }
            }
        }
    }

    private func succeed(_ session: NFCNDEFReaderSession, _ text: String) {
        session.alertMessage = text
        session.invalidate()
        finishWrite(.success(Void()))
    }

    private func fail(_ session: NFCNDEFReaderSession, _ text: String) {
        session.invalidate(errorMessage: text)
        finishWrite(.failure(NFCError.failed(text)))
    }
}
