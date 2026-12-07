import SwiftUI
import TapLoginCore

/// The sheet shown after a tag tap: connect, Face ID, verify, success.
struct TapToUnlockView: View {
    let computer: PairedComputer
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss

    enum Phase: Equatable {
        case working
        case success(String, Int)
        case failure(String)
    }
    @State private var phase: Phase = .working

    init(computer: PairedComputer) {
        self.computer = computer
    }

    var body: some View {
        VStack(spacing: 20) {
            Capsule().fill(.secondary.opacity(0.4)).frame(width: 36, height: 5).padding(.top, 8)
            Spacer(minLength: 0)
            switch phase {
            case .working:
                ProgressRing()
                Text("Verifying with \(computer.name)…").font(.headline)
                Text("Confirm with \(DeviceKeys.biometryName).").foregroundStyle(.secondary)
            case .success(let message, let ms):
                SuccessCheckmark()
                Text(message).font(.headline).multilineTextAlignment(.center)
                Text("\(ms) ms · Prototype: the Mac logged this verification. Sign in to macOS as usual.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            case .failure(let message):
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 54)).foregroundStyle(.orange)
                Text("Couldn't verify").font(.headline)
                Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center)
                HStack {
                    Button("Close") { dismiss() }.buttonStyle(.bordered)
                    Button("Try Again") { Task { await run() } }.buttonStyle(.borderedProminent)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .task { await run() }
    }

    private func run() async {
        phase = .working
        do {
            let outcome = try await TapLoginClient.verify(computer: computer)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            phase = .success(outcome.result.message, outcome.milliseconds)
            state.markUnlocked(computer)
            state.record(.verified, computer.name, outcome.result.message, milliseconds: outcome.milliseconds)
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            dismiss()
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            let message = Self.describe(error)
            phase = .failure(message)
            state.record(.failed, computer.name, message)
        }
    }

    static func describe(_ error: Error) -> String {
        if let error = error as? TapLoginError {
            if error == .badSignature {
                return "The computer couldn't prove its identity. It may be an impostor or its identity was reset. Pair again if you reset it."
            }
            return error.description
        }
        let text = error.localizedDescription
        if text.contains("-65555") || text.localizedCaseInsensitiveContains("NoAuth") {
            return "Local Network access is off for TapLogin. Turn it on in Settings › Privacy & Security › Local Network."
        }
        return "Couldn't reach the computer. Make sure both are on the same network and TapLogin is running on the Mac. (\(text))"
    }
}

struct ProgressRing: View {
    @State private var spin = false
    var body: some View {
        Circle()
            .trim(from: 0.1, to: 0.9)
            .stroke(Color.blue, style: StrokeStyle(lineWidth: 6, lineCap: .round))
            .frame(width: 64, height: 64)
            .rotationEffect(.degrees(spin ? 360 : 0))
            .animation(.linear(duration: 1).repeatForever(autoreverses: false), value: spin)
            .onAppear { spin = true }
    }
}

/// Authentication success animation.
struct SuccessCheckmark: View {
    @State private var drawn = false
    var body: some View {
        ZStack {
            Circle().fill(Color.blue.gradient).frame(width: 84, height: 84)
                .scaleEffect(drawn ? 1 : 0.6)
            CheckShape()
                .trim(from: 0, to: drawn ? 1 : 0)
                .stroke(.white, style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
                .frame(width: 38, height: 30)
        }
        .onAppear { withAnimation(.spring(response: 0.45, dampingFraction: 0.6)) { drawn = true } }
    }
}

struct CheckShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.width * 0.38, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        return path
    }
}
