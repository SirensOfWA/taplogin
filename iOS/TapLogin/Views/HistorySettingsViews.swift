import SwiftUI
import TapLoginCore

struct HistoryView: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        List {
            if state.history.isEmpty {
                Text("Verifications and pairings appear here.").foregroundStyle(.secondary)
            }
            ForEach(state.history) { entry in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: entry.kind.symbol)
                        .foregroundStyle(entry.kind.color)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.computerName).font(.headline)
                        Text(entry.detail).font(.subheadline).foregroundStyle(.secondary)
                        HStack {
                            Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                            if let ms = entry.milliseconds { Text("· \(ms) ms") }
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("History")
        .toolbar {
            if !state.history.isEmpty {
                Button("Clear", role: .destructive) { state.clearHistory() }
            }
        }
    }
}

extension HistoryEntry.Kind {
    var symbol: String {
        switch self {
        case .verified: return "checkmark.seal.fill"
        case .failed: return "xmark.octagon.fill"
        case .paired: return "link.circle.fill"
        case .removed: return "trash.circle.fill"
        }
    }
    var color: Color {
        switch self {
        case .verified, .paired: return .blue
        case .failed: return .red
        case .removed: return .gray
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var state: AppState
    @State private var confirmRemove: PairedComputer?

    var body: some View {
        Form {
            Section {
                LabeledContent("Unlock with", value: DeviceKeys.biometryName)
                LabeledContent("Status", value: DeviceKeys.biometryAvailable ? "Enrolled" : "Not set up")
                LabeledContent("Key storage", value: "Secure Enclave, this iPhone only")
            } header: {
                Text("Biometrics")
            } footer: {
                Text("Keys require \(DeviceKeys.biometryName) on every use and are destroyed if you add or remove a face or fingerprint. You'd then pair again.")
            }

            Section {
                if state.computers.isEmpty {
                    Text("No computers paired.").foregroundStyle(.secondary)
                }
                ForEach(state.computers) { computer in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(computer.name).font(.headline)
                        Text("Account \(computer.account) · paired \(computer.pairedAt.formatted(date: .abbreviated, time: .omitted))")
                            .font(.caption).foregroundStyle(.secondary)
                        Text("Mac key \(computer.fingerprint)").font(.caption2.monospaced()).foregroundStyle(.secondary)
                        if !DeviceKeys.exists(for: computer.id) {
                            Label("Key missing. Remove and pair again.", systemImage: "exclamationmark.triangle")
                                .font(.caption).foregroundStyle(.orange)
                        }
                    }
                    .swipeActions {
                        Button("Remove", role: .destructive) { confirmRemove = computer }
                    }
                }
            } header: {
                Text("Paired computers")
            } footer: {
                Text("Removing deletes this phone's key for that computer. Also revoke the phone on the Mac (Registered Devices) if it was lost.")
            }

            Section("Lost phone") {
                Text("On each Mac, open TapLogin › Registered Devices and choose Revoke. A revoked phone is refused immediately, even mid-tap.")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            Section("About this prototype") {
                Text("TapLogin Phase 1 proves who you are to the Mac companion and logs it. It does not unlock macOS. See the project docs for the supported smart-card route.")
                    .font(.footnote).foregroundStyle(.secondary)
                LabeledContent("Tag domain", value: AppConfig.universalLinkHost)
            }
        }
        .navigationTitle("Security & Devices")
        .confirmationDialog("Remove \(confirmRemove?.name ?? "")?", isPresented: Binding(
            get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } }), titleVisibility: .visible) {
            Button("Remove and Delete Key", role: .destructive) {
                if let computer = confirmRemove { state.remove(computer) }
                confirmRemove = nil
            }
        }
    }
}
