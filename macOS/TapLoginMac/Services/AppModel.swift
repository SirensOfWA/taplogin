import AppKit
import Combine
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import TapLoginCore
import UserNotifications

/// Central state for the menu bar companion.
///
/// Phase 1 scope, stated plainly: a successful tap is *verified and logged*
/// here. Nothing in this app unlocks the screen, logs a user in, stores a
/// macOS password or synthesizes keystrokes. See docs/FEASIBILITY.md for why
/// and docs/ARCHITECTURE.md for the supported Phase 3 route (smart card login).
@MainActor
final class AppModel: ObservableObject {
    let settings = MacSettings()
    let log = AuthLog()
    let registry = DeviceRegistry()
    private(set) var identity: SoftwareSigner

    @Published private(set) var devices: [RegisteredDevice] = []
    @Published private(set) var serverState = "Starting…"
    @Published private(set) var screenLocked = false

    // Pairing UI state
    @Published private(set) var pairingWindow: PairingWindow? {
        didSet { pairingWindowBox.value = pairingWindow }
    }
    @Published private(set) var pairingQRCode: NSImage?
    @Published private(set) var pendingPairing: PendingPairing?
    @Published private(set) var pairingMessage: String?
    private var approvalContinuation: CheckedContinuation<Bool, Never>?
    private var pairingExpiryTask: Task<Void, Never>?

    private var server: AuthServer?
    private var authContext: AuthServerContext?
    private var cancellables: Set<AnyCancellable> = []
    // Thread-safe copies read by the network queue.
    private let acceptingBox = Locked(true)
    private let pairingWindowBox = Locked<PairingWindow?>(nil)

    init() {
        identity = MacIdentity.load()
        devices = registry.all
        if registry.integrityFailure {
            log.record(.denied, detail: "Device list failed its integrity check and was ignored. Pair your phones again.")
        }
        observeScreenLock()
        requestNotificationPermission()
        startServer()
        settings.$acceptRequests
            .sink { [acceptingBox] in acceptingBox.value = $0 }
            .store(in: &cancellables)
        settings.$computerName
            .sink { [weak self] name in self?.authContext?.computerName = name }
            .store(in: &cancellables)
    }

    var computerID: String { settings.computerID }
    var identityFingerprint: String { Signatures.fingerprint(identity.publicKeyX963) }
    var tagPayload: TagPayload { TagPayload(host: settings.universalLinkHost, computerID: computerID) }

    // MARK: Server

    func startServer() {
        server?.stop()
        let registry = self.registry
        let context = AuthServerContext(
            identity: identity, computerID: computerID, computerName: settings.computerName,
            currentAccount: { NSUserName() },
            lookupDevice: { registry.device(id: $0) },
            allowedActions: [.verify])
        authContext = context

        let acceptingBox = self.acceptingBox
        let pairingWindowBox = self.pairingWindowBox
        let hooks = AuthServer.Hooks(
            isAcceptingRequests: { acceptingBox.value },
            currentPairingWindow: { pairingWindowBox.value },
            approvePairing: { [weak self] pending in
                guard let self else { return false }
                return await self.askForApproval(pending)
            },
            pairingFinished: { [weak self] pending, approved in
                Task { @MainActor in self?.finishPairing(pending, approved: approved) }
            },
            authFinished: { [weak self] outcome in
                Task { @MainActor in self?.handle(outcome) }
            },
            stateChanged: { [weak self] state in
                Task { @MainActor in self?.serverState = state }
            })
        let server = AuthServer(context: context, identity: identity, hooks: hooks)
        self.server = server
        server.start()
    }

    private func handle(_ outcome: AuthOutcome) {
        switch outcome {
        case .success(let device, _):
            registry.markUsed(device.id)
            devices = registry.all
            let note = screenLocked
                ? "Verified while the screen was locked. TapLogin Phase 1 does not unlock macOS; sign in as usual."
                : "Verified \(device.account)."
            log.record(.verified, device: device, detail: note)
            if settings.notifyOnVerify {
                notify(title: "Tap verified", body: "\(device.name) verified \(device.account) on \(settings.computerName).")
            }
        case .failure(let deviceID, let reason):
            let device = deviceID.flatMap { registry.device(id: $0) }
            log.record(.denied, device: device, deviceID: deviceID, detail: reason)
        }
    }

    // MARK: Pairing

    func openPairing() {
        cancelPairing()
        let window = PairingWindow.open(computerID: computerID, computerName: settings.computerName, identity: identity)
        pairingWindow = window
        pairingMessage = nil
        pairingQRCode = (try? window.invitation.uri()).flatMap { Self.qrImage(for: $0) }
        pairingExpiryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(TapLogin.pairingWindow * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.expirePairing()
        }
    }

    func cancelPairing() {
        pairingExpiryTask?.cancel()
        pairingWindow = nil
        pairingQRCode = nil
        resolveApproval(false)
    }

    func approvePending() { resolveApproval(true) }
    func rejectPending() { resolveApproval(false) }

    private func expirePairing() {
        guard pendingPairing == nil else { return }
        pairingWindow = nil
        pairingQRCode = nil
        pairingMessage = "The pairing code expired. Open a new one to try again."
    }

    private func askForApproval(_ pending: PendingPairing) async -> Bool {
        await withCheckedContinuation { continuation in
            approvalContinuation = continuation
            pendingPairing = pending
            pairingQRCode = nil
            NSApp.activate(ignoringOtherApps: true)
            // Give the person 60 seconds to compare codes and decide.
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard let self, self.pendingPairing == pending else { return }
                self.resolveApproval(false)
            }
        }
    }

    private func resolveApproval(_ approved: Bool) {
        guard let continuation = approvalContinuation else { return }
        approvalContinuation = nil
        continuation.resume(returning: approved)
    }

    private func finishPairing(_ pending: PendingPairing, approved: Bool) {
        pendingPairing = nil
        pairingWindow = nil
        pairingExpiryTask?.cancel()
        if approved {
            registry.add(pending.device)
            devices = registry.all
            log.record(.paired, device: pending.device, detail: "Enrolled for account \(pending.device.account). Key \(pending.device.fingerprint).")
            pairingMessage = "\(pending.device.name) is paired."
        } else {
            log.record(.pairingRejected, device: pending.device, detail: "Pairing was not approved.")
            pairingMessage = "Pairing was cancelled."
        }
    }

    // MARK: Device management

    func setRevoked(_ device: RegisteredDevice, _ revoked: Bool) {
        registry.setRevoked(device.id, revoked)
        devices = registry.all
        log.record(revoked ? .revoked : .restored, device: device, detail: revoked ? "Access revoked." : "Access restored.")
    }

    func remove(_ device: RegisteredDevice) {
        registry.remove(device.id)
        devices = registry.all
        log.record(.removed, device: device, detail: "Removed from this Mac.")
    }

    /// New identity key: every paired phone stops trusting this Mac and must pair again.
    func rotateIdentity() {
        identity = MacIdentity.rotate()
        registry.removeAll()
        devices = []
        log.record(.removed, detail: "Computer identity rotated; all phones removed.")
        startServer()
    }

    // MARK: Helpers

    static func qrImage(for string: String, scale: CGFloat = 10) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: scale, y: scale)),
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: output.extent.width / 2, height: output.extent.height / 2))
    }

    private func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    /// Informational only. These distributed notification names are widely
    /// used but not formally documented by Apple; the app works without them.
    private func observeScreenLock() {
        let center = DistributedNotificationCenter.default()
        center.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.screenLocked = true }
        }
        center.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.screenLocked = false }
        }
    }
}

/// A value guarded by a lock, for state the network queue reads.
final class Locked<Value>: @unchecked Sendable {
    private var stored: Value
    private let lock = NSLock()
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}
