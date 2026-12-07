import SwiftUI
import TapLoginCore

/// Add Computer → scan the Mac's QR code → compare codes → paired.
struct AddComputerView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss

    enum Step {
        case scanning
        case confirm(PairingInvitation)
        case waiting(TapLoginClient.PairingDraft)
        case done(PairedComputer)
        case failed(String)
    }
    @State private var step: Step = .scanning
    @State private var deviceName = "My iPhone"

    var body: some View {
        NavigationStack {
            Group {
                switch step {
                case .scanning: scanning
                case .confirm(let invitation): confirm(invitation)
                case .waiting(let draft): waiting(draft)
                case .done(let computer): done(computer)
                case .failed(let message): failed(message)
                }
            }
            .navigationTitle("Add Computer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }

    private var scanning: some View {
        VStack(spacing: 0) {
            QRScannerView { code in
                do {
                    step = .confirm(try PairingInvitation.parse(code))
                } catch {
                    step = .failed(TapToUnlockView.describe(error))
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(.white.opacity(0.9), lineWidth: 3).padding(60))
            VStack(spacing: 6) {
                Text("Scan the pairing code").font(.headline)
                Text("On your Mac: TapLogin menu bar icon › Pair New Phone.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            .padding()
        }
    }

    private func confirm(_ invitation: PairingInvitation) -> some View {
        Form {
            Section {
                LabeledContent("Name", value: invitation.computerName)
                LabeledContent("Key", value: Signatures.fingerprint(invitation.computerPublicKey))
                    .font(.footnote.monospaced())
            } header: {
                Text("Computer")
            } footer: {
                Text("This key fingerprint also appears in the Mac's pairing window.")
            }
            Section {
                TextField("Name for this phone", text: $deviceName)
            } header: {
                Text("This phone")
            } footer: {
                Text("TapLogin creates a key for this computer in the Secure Enclave. \(DeviceKeys.biometryName) confirms it's you.")
            }
            Section {
                Button("Pair with \(DeviceKeys.biometryName)") {
                    do {
                        let draft = try TapLoginClient.preparePairing(invitation: invitation, deviceName: deviceName)
                        step = .waiting(draft)
                        Task { await pair(draft) }
                    } catch {
                        step = .failed(TapToUnlockView.describe(error))
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func waiting(_ draft: TapLoginClient.PairingDraft) -> some View {
        VStack(spacing: 18) {
            ProgressRing()
            Text("Approve on your Mac").font(.title3.bold())
            Text(verbatim: "\(draft.confirmationCode.prefix(3)) \(draft.confirmationCode.suffix(3))")
                .font(.system(size: 40, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.blue)
            Text("Check that the Mac shows the same code, then click Approve there. If the codes differ, reject it on the Mac.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
        }
        .padding(32)
    }

    private func done(_ computer: PairedComputer) -> some View {
        VStack(spacing: 18) {
            SuccessCheckmark()
            Text("\(computer.name) is paired").font(.title3.bold())
            Text("Next, write an NFC tag for it in NFC Tag Setup, or try Verify from the home screen.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button("Done") { dismiss() }.buttonStyle(.borderedProminent)
        }
        .padding(32)
    }

    private func failed(_ message: String) -> some View {
        VStack(spacing: 18) {
            Image(systemName: "xmark.octagon.fill").font(.system(size: 50)).foregroundStyle(.red)
            Text("Pairing didn't finish").font(.title3.bold())
            Text(message).multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button("Scan Again") { step = .scanning }.buttonStyle(.borderedProminent)
        }
        .padding(32)
    }

    private func pair(_ draft: TapLoginClient.PairingDraft) async {
        do {
            let computer = try await TapLoginClient.completePairing(draft)
            state.add(computer)
            step = .done(computer)
        } catch {
            step = .failed(TapToUnlockView.describe(error))
        }
    }
}

/// Administrator screen: write a computer's link to a blank tag.
struct TagSetupView: View {
    @EnvironmentObject private var state: AppState
    @State private var selectedID: String?
    @State private var lock = false
    @State private var status: String?
    @State private var writing = false
    @State private var nfc = NFCService()

    private var selected: PairedComputer? {
        state.computers.first { $0.id == selectedID } ?? state.computers.first
    }

    var body: some View {
        Form {
            if state.computers.isEmpty {
                Text("Pair a computer first. The tag only names a computer, so it's useful only after pairing.")
                    .foregroundStyle(.secondary)
            } else {
                Section("Computer") {
                    Picker("Computer", selection: Binding(get: { selected?.id ?? "" }, set: { selectedID = $0 })) {
                        ForEach(state.computers) { Text($0.name).tag($0.id) }
                    }
                }
                if let computer = selected {
                    let payload = TagPayload(host: AppConfig.universalLinkHost, computerID: computer.id)
                    Section {
                        Text(payload.url.absoluteString).font(.footnote.monospaced()).textSelection(.enabled)
                        LabeledContent("Size", value: "\(payload.ndefMessageSize) bytes (NTAG213 holds 144)")
                    } header: {
                        Text("Link written to the tag")
                    } footer: {
                        Text("No password, key or personal data goes on the tag. A copied tag can't unlock anything.")
                    }
                    Section {
                        Toggle("Lock tag after writing", isOn: $lock)
                    } footer: {
                        Text("Locking is permanent. It stops anyone from overwriting the tag with a different link. Recommended once you've tested the tag.")
                    }
                    Section {
                        Button(writing ? "Hold near the tag…" : "Write Tag") {
                            Task { await write(payload) }
                        }
                        .disabled(writing || !NFCService.isAvailable)
                        if let status { Text(status).font(.footnote).foregroundStyle(.secondary) }
                    }
                }
            }
        }
        .navigationTitle("NFC Tag Setup")
    }

    private func write(_ payload: TagPayload) async {
        writing = true
        defer { writing = false }
        do {
            try await nfc.write(payload, lock: lock)
            status = lock ? "Tag written and locked." : "Tag written. Tap it with the app closed to test."
        } catch NFCService.NFCError.cancelled {
            status = nil
        } catch {
            status = error.localizedDescription
        }
    }
}
