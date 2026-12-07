import Foundation
import SwiftUI
import TapLoginCore

/// Build-time configuration. The universal-link host comes from the
/// `TAPLOGIN_LINK_HOST` build setting via Info.plist so it is set in one
/// place (project.yml) together with the Associated Domains entitlement.
enum AppConfig {
    static var universalLinkHost: String {
        (Bundle.main.object(forInfoDictionaryKey: "TLUniversalLinkHost") as? String)?.lowercased()
            ?? "taplogin.example.com"
    }
}

struct HistoryEntry: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case verified, failed, paired, removed }
    var id = UUID()
    var date = Date()
    var kind: Kind
    var computerName: String
    var detail: String
    var milliseconds: Int?
}

/// Paired computers and local history. Stored with complete file
/// protection: unreadable while the phone is locked. Contains only public
/// keys and names; the private keys are in the Secure Enclave.
@MainActor
final class AppState: ObservableObject {
    @Published private(set) var computers: [PairedComputer] = []
    @Published private(set) var history: [HistoryEntry] = []
    /// The computer a tag tap or universal link asked to unlock.
    @Published var unlockRequest: UnlockRequest?
    @Published var unknownTagMessage: String?

    struct UnlockRequest: Identifiable, Equatable {
        let id = UUID()
        let computer: PairedComputer
    }

    private let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("TapLogin", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()
    private var lastHandled: (id: String, at: Date)?

    init() {
        computers = load([PairedComputer].self, "computers.json") ?? []
        history = load([HistoryEntry].self, "history.json") ?? []
    }

    // MARK: Tag and link handling

    /// Entry point for NFC reads (background or in-app) and universal links.
    func handle(url: URL) {
        guard let payload = TagPayload.parse(url, allowedHosts: [AppConfig.universalLinkHost]) else {
            unknownTagMessage = "That tag isn't a TapLogin tag."
            return
        }
        // Background reading can deliver the same tap through two callbacks.
        if let last = lastHandled, last.id == payload.computerID, Date().timeIntervalSince(last.at) < 2 { return }
        lastHandled = (payload.computerID, Date())

        guard let computer = computers.first(where: { $0.id == payload.computerID }) else {
            // A copied or foreign tag: harmless, because this phone holds no key for it.
            unknownTagMessage = "This phone isn't paired with that computer. Pair it from the Mac's menu bar first."
            return
        }
        unlockRequest = UnlockRequest(computer: computer)
    }

    // MARK: Computers

    func add(_ computer: PairedComputer) {
        computers.removeAll { $0.id == computer.id }
        computers.append(computer)
        save(computers, "computers.json")
        record(.paired, computer.name, "Paired as \(computer.account).")
    }

    func remove(_ computer: PairedComputer) {
        DeviceKeys.delete(for: computer.id)
        computers.removeAll { $0.id == computer.id }
        save(computers, "computers.json")
        record(.removed, computer.name, "Removed from this phone. Its key was deleted.")
    }

    func markUnlocked(_ computer: PairedComputer) {
        guard let index = computers.firstIndex(where: { $0.id == computer.id }) else { return }
        computers[index].lastUnlockAt = Date()
        save(computers, "computers.json")
    }

    // MARK: History

    func record(_ kind: HistoryEntry.Kind, _ computerName: String, _ detail: String, milliseconds: Int? = nil) {
        history.insert(HistoryEntry(kind: kind, computerName: computerName, detail: detail, milliseconds: milliseconds), at: 0)
        if history.count > 500 { history.removeLast(history.count - 500) }
        save(history, "history.json")
    }

    func clearHistory() {
        history = []
        save(history, "history.json")
    }

    // MARK: Persistence

    private func load<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(type, from: data)
    }

    private func save<T: Encodable>(_ value: T, _ name: String) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(value) else { return }
        try? data.write(to: directory.appendingPathComponent(name), options: [.atomic, .completeFileProtection])
    }
}
