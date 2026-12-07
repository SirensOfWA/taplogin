import Foundation
import CryptoKit
import TapLoginCore

/// Where the companion keeps its files: ~/Library/Containers/com.taplogin.mac/
/// Data/Library/Application Support/TapLogin (sandboxed).
enum StoragePaths {
    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("TapLogin", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

/// Registered phones, stored as JSON with an HMAC-SHA256 whose key lives in
/// the Keychain. If the file is edited on disk the MAC fails and the
/// registry loads empty (fail closed), so no phone can be slipped in by
/// writing to the file.
final class DeviceRegistry {
    private struct SignedFile: Codable {
        var payload: Data   // JSON of [RegisteredDevice]
        var mac: Data       // HMAC-SHA256(payload)
    }

    private let url = StoragePaths.directory.appendingPathComponent("devices.json")
    private let key = SymmetricKey(data: MacIdentity.registryKey())
    private let lock = NSLock()
    private var devices: [RegisteredDevice] = []
    private(set) var integrityFailure = false

    init() { load() }

    var all: [RegisteredDevice] {
        lock.lock(); defer { lock.unlock() }
        return devices.sorted { $0.pairedAt > $1.pairedAt }
    }

    func device(id: String) -> RegisteredDevice? {
        lock.lock(); defer { lock.unlock() }
        return devices.first { $0.id == id }
    }

    func add(_ device: RegisteredDevice) {
        mutate { list in
            list.removeAll { $0.id == device.id }
            list.append(device)
        }
    }

    func setRevoked(_ id: String, _ revoked: Bool) {
        mutate { list in
            if let index = list.firstIndex(where: { $0.id == id }) { list[index].revoked = revoked }
        }
    }

    func remove(_ id: String) {
        mutate { list in list.removeAll { $0.id == id } }
    }

    func markUsed(_ id: String, at date: Date = Date()) {
        mutate { list in
            if let index = list.firstIndex(where: { $0.id == id }) { list[index].lastUsedAt = date }
        }
    }

    func removeAll() {
        mutate { $0.removeAll() }
    }

    private func mutate(_ change: (inout [RegisteredDevice]) -> Void) {
        lock.lock()
        change(&devices)
        let snapshot = devices
        lock.unlock()
        save(snapshot)
    }

    private func load() {
        guard let data = try? Data(contentsOf: url) else { return }
        guard let file = try? JSONDecoder.taplogin.decode(SignedFile.self, from: data),
              HMAC<SHA256>.isValidAuthenticationCode(file.mac, authenticating: file.payload, using: key),
              let list = try? JSONDecoder.taplogin.decode([RegisteredDevice].self, from: file.payload) else {
            integrityFailure = true
            devices = []
            return
        }
        devices = list
    }

    private func save(_ list: [RegisteredDevice]) {
        guard let payload = try? JSONEncoder.taplogin.encode(list) else { return }
        let mac = Data(HMAC<SHA256>.authenticationCode(for: payload, using: key))
        guard let data = try? JSONEncoder.taplogin.encode(SignedFile(payload: payload, mac: mac)) else { return }
        try? data.write(to: url, options: [.atomic])
    }
}

struct AuthEvent: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case verified, denied, paired, pairingRejected, revoked, restored, removed }
    var id = UUID()
    var date: Date
    var kind: Kind
    var deviceName: String?
    var deviceID: String?
    var detail: String
}

/// Append-only authentication history, capped at 1,000 entries.
final class AuthLog: ObservableObject {
    @Published private(set) var events: [AuthEvent] = []
    private let url = StoragePaths.directory.appendingPathComponent("history.json")
    private let limit = 1000

    init() {
        if let data = try? Data(contentsOf: url),
           let saved = try? JSONDecoder.taplogin.decode([AuthEvent].self, from: data) {
            events = saved
        }
    }

    func record(_ kind: AuthEvent.Kind, device: RegisteredDevice? = nil, deviceID: String? = nil, detail: String) {
        let event = AuthEvent(date: Date(), kind: kind, deviceName: device?.name,
                              deviceID: device?.id ?? deviceID, detail: detail)
        let apply = {
            self.events.insert(event, at: 0)
            if self.events.count > self.limit { self.events.removeLast(self.events.count - self.limit) }
            if let data = try? JSONEncoder.taplogin.encode(self.events) { try? data.write(to: self.url, options: [.atomic]) }
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }

    func clear() {
        events = []
        try? FileManager.default.removeItem(at: url)
    }
}

/// Stable per-Mac settings.
final class MacSettings: ObservableObject {
    private let defaults = UserDefaults.standard

    /// Random, stable identifier written to this Mac's NFC tag. Not secret.
    var computerID: String {
        if let id = defaults.string(forKey: "computerID"), TapLoginID.isValid(id) { return id }
        let id = TapLoginID.random()
        defaults.set(id, forKey: "computerID")
        return id
    }

    @Published var computerName: String {
        didSet { defaults.set(computerName, forKey: "computerName") }
    }

    /// Your universal-link domain (see docs/NFC_TAGS.md). Must match the
    /// iPhone app's Associated Domains entitlement.
    @Published var universalLinkHost: String {
        didSet { defaults.set(universalLinkHost.lowercased(), forKey: "universalLinkHost") }
    }

    @Published var notifyOnVerify: Bool {
        didSet { defaults.set(notifyOnVerify, forKey: "notifyOnVerify") }
    }

    @Published var acceptRequests: Bool {
        didSet { defaults.set(acceptRequests, forKey: "acceptRequests") }
    }

    init() {
        computerName = defaults.string(forKey: "computerName") ?? (Host.current().localizedName ?? "My iMac")
        universalLinkHost = defaults.string(forKey: "universalLinkHost") ?? "taplogin.example.com"
        notifyOnVerify = defaults.object(forKey: "notifyOnVerify") as? Bool ?? true
        acceptRequests = defaults.object(forKey: "acceptRequests") as? Bool ?? true
    }

    func resetComputerID() {
        defaults.removeObject(forKey: "computerID")
    }
}

extension JSONEncoder {
    static var taplogin: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

extension JSONDecoder {
    static var taplogin: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
