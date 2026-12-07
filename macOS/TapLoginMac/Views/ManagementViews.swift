import ServiceManagement
import SwiftUI
import TapLoginCore
import UniformTypeIdentifiers

// MARK: - Registered Devices

struct DevicesView: View {
    @EnvironmentObject private var model: AppModel
    @State private var confirmRemove: RegisteredDevice?

    var body: some View {
        Group {
            if model.devices.isEmpty {
                ContentUnavailableCompat(title: "No phones yet", systemImage: "iphone.slash",
                                         message: "Choose Pair New Phone from the menu bar.")
            } else {
                List(model.devices) { device in
                    HStack(spacing: 12) {
                        Image(systemName: device.revoked ? "iphone.slash" : "iphone")
                            .font(.title2)
                            .foregroundStyle(device.revoked ? Color.secondary : Color.accentColor)
                            .frame(width: 30)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(device.name).font(.headline)
                            Text("Account \(device.account) · paired \(device.pairedAt.formatted(date: .abbreviated, time: .omitted))")
                                .font(.caption).foregroundStyle(.secondary)
                            Text(device.lastUsedAt.map { "Last used \($0.formatted(.relative(presentation: .named)))" } ?? "Never used")
                                .font(.caption).foregroundStyle(.secondary)
                            Text(device.fingerprint).font(.caption2.monospaced()).foregroundStyle(.tertiary)
                        }
                        Spacer()
                        if device.revoked {
                            Button("Restore") { model.setRevoked(device, false) }
                        } else {
                            Button("Revoke") { model.setRevoked(device, true) }
                        }
                        Button(role: .destructive) { confirmRemove = device } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .frame(minWidth: 520, minHeight: 320)
        .confirmationDialog("Remove \(confirmRemove?.name ?? "")?", isPresented: Binding(
            get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } })) {
            Button("Remove", role: .destructive) {
                if let device = confirmRemove { model.remove(device) }
                confirmRemove = nil
            }
        } message: {
            Text("The phone will need to pair again to use this Mac.")
        }
    }
}

// MARK: - Configure NFC Tag

struct TagConfigView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: MacSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Configure NFC Tag").font(.title2.bold())
            Text("Write this link to an NTAG213, NTAG215 or NTAG216 sticker with **Tag Setup** in the iPhone app, then stick it where you tap your phone. The tag holds no password or key.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Card {
                Text("Tag link").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Text(model.tagPayload.url.absoluteString)
                        .font(.body.monospaced())
                        .textSelection(.enabled)
                    Spacer()
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(model.tagPayload.url.absoluteString, forType: .string)
                    } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.borderless)
                    .help("Copy")
                }
                Text("NDEF size ≈ \(model.tagPayload.ndefMessageSize) bytes. NTAG213 holds 144.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Card {
                Text("Universal link domain").font(.caption).foregroundStyle(.secondary)
                TextField("taplogin.example.com", text: $settings.universalLinkHost)
                    .textFieldStyle(.roundedBorder)
                Text("Must match the iPhone app's Associated Domains entry and host the apple-app-site-association file. See docs/NFC_TAGS.md.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Card {
                Label("Computer ID: \(model.computerID)", systemImage: "number")
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
        }
        .padding(24)
        .frame(width: 480)
    }
}

// MARK: - Authentication History

struct HistoryView: View {
    @EnvironmentObject private var log: AuthLog
    @State private var exporting = false

    var body: some View {
        VStack(spacing: 0) {
            if log.events.isEmpty {
                ContentUnavailableCompat(title: "No activity yet", systemImage: "clock",
                                         message: "Verifications, pairings and refusals appear here.")
            } else {
                List(log.events) { event in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: event.kind.symbol)
                            .foregroundStyle(event.kind.color)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(event.kind.title + (event.deviceName.map { " · \($0)" } ?? ""))
                                .font(.headline)
                            Text(event.detail).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(event.date.formatted(date: .abbreviated, time: .standard))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }
            Divider()
            HStack {
                Text("\(log.events.count) events").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Export…") { exporting = true }.disabled(log.events.isEmpty)
                Button("Clear") { log.clear() }.disabled(log.events.isEmpty)
            }
            .padding(10)
        }
        .frame(minWidth: 560, minHeight: 360)
        .fileExporter(isPresented: $exporting, document: HistoryDocument(events: log.events),
                      contentType: .json, defaultFilename: "TapLogin-history") { _ in }
    }
}

struct HistoryDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var events: [AuthEvent]
    init(events: [AuthEvent]) { self.events = events }
    init(configuration: ReadConfiguration) throws { events = [] }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let encoder = JSONEncoder.taplogin
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return FileWrapper(regularFileWithContents: try encoder.encode(events))
    }
}

extension AuthEvent.Kind {
    var title: String {
        switch self {
        case .verified: return "Verified"
        case .denied: return "Refused"
        case .paired: return "Paired"
        case .pairingRejected: return "Pairing rejected"
        case .revoked: return "Revoked"
        case .restored: return "Restored"
        case .removed: return "Removed"
        }
    }
    var symbol: String {
        switch self {
        case .verified: return "checkmark.seal.fill"
        case .denied: return "xmark.octagon.fill"
        case .paired: return "link.circle.fill"
        case .pairingRejected: return "link.badge.plus"
        case .revoked: return "hand.raised.fill"
        case .restored: return "arrow.uturn.backward.circle.fill"
        case .removed: return "trash.fill"
        }
    }
    var color: Color {
        switch self {
        case .verified, .paired, .restored: return .green
        case .denied, .revoked, .pairingRejected: return .red
        case .removed: return .secondary
        }
    }
}

// MARK: - Security Settings

struct SecuritySettingsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: MacSettings
    @State private var confirmRotate = false
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginItemError: String?

    var body: some View {
        Form {
            Section("This computer") {
                TextField("Name shown on phones", text: $settings.computerName)
                LabeledContent("Identity key", value: model.identityFingerprint)
                    .font(.body.monospaced())
                LabeledContent("Key storage", value: "Login keychain (no Secure Enclave on Intel iMacs without T2)")
                LabeledContent("Enrolled account", value: NSUserName())
            }
            Section("Requests") {
                Toggle("Accept taps from paired phones", isOn: $settings.acceptRequests)
                Toggle("Show a notification on each verification", isOn: $settings.notifyOnVerify)
                Toggle("Open TapLogin at login", isOn: $openAtLogin)
                    .onChange(of: openAtLogin) { enabled in
                        do {
                            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                            loginItemError = nil
                        } catch {
                            loginItemError = error.localizedDescription
                        }
                    }
                if let loginItemError { Text(loginItemError).font(.caption).foregroundStyle(.red) }
                LabeledContent("Challenge lifetime", value: "\(Int(TapLogin.challengeLifetime)) seconds, single use")
                LabeledContent("Rate limit", value: "5 attempts per minute per phone and per address")
            }
            Section("What this prototype does not do") {
                Text("It does not unlock the screen, sign in at the login window, store your macOS password, type keystrokes, or change FileVault or SIP. Password login always works as before.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Section {
                Button("Rotate Computer Identity…", role: .destructive) { confirmRotate = true }
            } footer: {
                Text("Use if you think this Mac's keychain was copied. Every phone must pair again.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .padding(.vertical)
        .confirmationDialog("Rotate this Mac's identity?", isPresented: $confirmRotate) {
            Button("Rotate and Remove All Phones", role: .destructive) { model.rotateIdentity() }
        }
    }
}

// MARK: - Shared

/// `ContentUnavailableView` needs macOS 14; this keeps macOS 13 support.
struct ContentUnavailableCompat: View {
    let title: String
    let systemImage: String
    let message: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage).font(.system(size: 40)).foregroundStyle(.secondary)
            Text(title).font(.title3.bold())
            Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
