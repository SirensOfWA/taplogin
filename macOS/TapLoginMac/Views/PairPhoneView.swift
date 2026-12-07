import SwiftUI
import TapLoginCore

struct PairPhoneView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: MacSettings

    var body: some View {
        VStack(spacing: 18) {
            if let pending = model.pendingPairing {
                approval(pending)
            } else if let qr = model.pairingQRCode, let window = model.pairingWindow {
                qrStep(qr, expires: Date(timeIntervalSince1970: TimeInterval(window.invitation.expiresAt)))
            } else {
                idle
            }
        }
        .padding(28)
        .frame(width: 420)
        .onDisappear { if model.pendingPairing == nil { model.cancelPairing() } }
    }

    private func qrStep(_ qr: NSImage, expires: Date) -> some View {
        VStack(spacing: 16) {
            Text("Pair New Phone").font(.title2.bold())
            Text("In TapLogin on your iPhone or Android phone, tap **Add Computer** and scan this code.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Image(nsImage: qr)
                .interpolation(.none)
                .resizable()
                .frame(width: 240, height: 240)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 16).fill(.white))
                .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
            Text("Code expires \(expires.formatted(.relative(presentation: .named))). It works once.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Card {
                Label("Enrolls account **\(NSUserName())** on **\(settings.computerName)**", systemImage: "person.crop.circle")
                Label("This Mac's key: \(model.identityFingerprint)", systemImage: "key")
                    .font(.caption.monospaced())
            }
            Button("Cancel") { model.cancelPairing() }
        }
    }

    private func approval(_ pending: PendingPairing) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "iphone.radiowaves.left.and.right")
                .font(.system(size: 44))
                .foregroundStyle(Color.accentColor)
            Text("Approve \(pending.device.name)?").font(.title2.bold())
            Text("Check that your phone shows the same code.")
                .foregroundStyle(.secondary)
            Text(pending.confirmationCode.chunked())
                .font(.system(size: 40, weight: .semibold, design: .rounded).monospacedDigit())
                .padding(.vertical, 8)
            Card {
                Label("Account: \(pending.device.account)", systemImage: "person")
                Label("Phone key: \(pending.device.fingerprint)", systemImage: "key").font(.caption.monospaced())
            }
            HStack {
                Button("Reject", role: .destructive) { model.rejectPending() }
                    .keyboardShortcut(.cancelAction)
                Button("Codes Match, Approve") { model.approvePending() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private var idle: some View {
        VStack(spacing: 16) {
            Image(systemName: "qrcode").font(.system(size: 44)).foregroundStyle(Color.accentColor)
            Text("Pair New Phone").font(.title2.bold())
            if let message = model.pairingMessage {
                Text(message).foregroundStyle(.secondary)
            }
            Button("Show Pairing Code") { model.openPairing() }
                .buttonStyle(.borderedProminent)
        }
    }
}

extension String {
    /// "123456" → "123 456"
    func chunked() -> String {
        guard count == 6 else { return self }
        return "\(prefix(3)) \(suffix(3))"
    }
}
