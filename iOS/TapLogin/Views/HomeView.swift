import SwiftUI
import TapLoginCore

struct HomeView: View {
    @EnvironmentObject private var state: AppState
    @State private var showAddComputer = false
    @State private var scanError: String?
    @State private var nfc = NFCService()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    tapCard
                    if state.computers.isEmpty {
                        emptyCard
                    } else {
                        ForEach(state.computers) { computer in
                            ComputerCard(computer: computer) {
                                state.unlockRequest = .init(computer: computer)
                            }
                        }
                    }
                    linksCard
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("TapLogin")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showAddComputer = true } label: { Image(systemName: "plus.circle.fill") }
                        .accessibilityLabel("Add Computer")
                }
            }
            .sheet(isPresented: $showAddComputer) { AddComputerView() }
            .sheet(item: $state.unlockRequest) { request in
                TapToUnlockView(computer: request.computer)
                    .presentationDetents([.medium])
                    .interactiveDismissDisabled()
            }
            .alert("Tag not recognised", isPresented: Binding(
                get: { state.unknownTagMessage != nil }, set: { if !$0 { state.unknownTagMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(state.unknownTagMessage ?? "") }
            .alert("Couldn't read the tag", isPresented: Binding(
                get: { scanError != nil }, set: { if !$0 { scanError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(scanError ?? "") }
        }
    }

    private var tapCard: some View {
        Button {
            Task {
                do { state.handle(url: try await nfc.scanForURL()) }
                catch NFCService.NFCError.cancelled {}
                catch { scanError = error.localizedDescription }
            }
        } label: {
            VStack(spacing: 14) {
                ZStack {
                    Circle().fill(.white.opacity(0.18)).frame(width: 96, height: 96)
                    Image(systemName: "wave.3.right")
                        .font(.system(size: 40, weight: .semibold))
                        .symbolEffect(.variableColor.iterative, options: .repeating)
                }
                Text("Tap to Unlock").font(.title2.bold())
                Text("Hold your iPhone near the tag on your Mac. You can also just tap the tag with the app closed.")
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .opacity(0.85)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(24)
            .background(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(LinearGradient(colors: [.blue, Color(red: 0.25, green: 0.5, blue: 1)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing)))
            .shadow(color: .blue.opacity(0.3), radius: 12, y: 6)
        }
        .buttonStyle(.plain)
        .disabled(!NFCService.isAvailable)
    }

    private var emptyCard: some View {
        CardView {
            Label("No computers yet", systemImage: "desktopcomputer").font(.headline)
            Text("On your Mac, open TapLogin in the menu bar and choose **Pair New Phone**, then tap **Add Computer** here.")
                .font(.subheadline).foregroundStyle(.secondary)
            Button("Add Computer") { showAddComputer = true }
                .buttonStyle(.borderedProminent)
        }
    }

    private var linksCard: some View {
        CardView(padding: 0) {
            NavigationLink { TagSetupView() } label: { RowLabel("NFC Tag Setup", "wave.3.right.circle") }
            Divider().padding(.leading, 52)
            NavigationLink { HistoryView() } label: { RowLabel("Authentication History", "clock.arrow.circlepath") }
            Divider().padding(.leading, 52)
            NavigationLink { SettingsView() } label: { RowLabel("Security & Devices", "lock.shield") }
        }
    }
}

struct ComputerCard: View {
    let computer: PairedComputer
    let unlock: () -> Void

    var body: some View {
        CardView {
            HStack(spacing: 14) {
                Image(systemName: "desktopcomputer")
                    .font(.title2)
                    .foregroundStyle(.blue)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(Color.blue.opacity(0.12)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(computer.name).font(.headline)
                    Text(computer.account).font(.subheadline).foregroundStyle(.secondary)
                    if let last = computer.lastUnlockAt {
                        Text("Last verified \(last.formatted(.relative(presentation: .named)))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("Verify", action: unlock)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
            }
        }
    }
}

struct CardView<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
    }
}

struct RowLabel: View {
    let title: String
    let symbol: String
    init(_ title: String, _ symbol: String) { self.title = title; self.symbol = symbol }

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).foregroundStyle(.blue).frame(width: 24)
            Text(title).foregroundStyle(.primary)
            Spacer()
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .contentShape(Rectangle())
    }
}
