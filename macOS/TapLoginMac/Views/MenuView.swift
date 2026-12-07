import SwiftUI
import TapLoginCore

/// The menu bar popover.
struct MenuView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: MacSettings
    @EnvironmentObject private var log: AuthLog
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            statusCard
            VStack(spacing: 2) {
                MenuRow(title: "Pair New Phone", systemImage: "qrcode") { open(WindowID.pair) { model.openPairing() } }
                MenuRow(title: "Registered Devices", systemImage: "iphone", badge: "\(model.devices.filter { !$0.revoked }.count)") { open(WindowID.devices) }
                MenuRow(title: "Configure NFC Tag", systemImage: "wave.3.right") { open(WindowID.tag) }
                MenuRow(title: "Authentication History", systemImage: "clock.arrow.circlepath") { open(WindowID.history) }
                MenuRow(title: "Security Settings", systemImage: "lock.shield") { open(WindowID.settings) }
            }
            Divider()
            HStack {
                Toggle("Accept taps", isOn: $settings.acceptRequests)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 300)
    }

    private var header: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().fill(Color.accentColor.gradient).frame(width: 34, height: 34)
                Image(systemName: "wave.3.right").foregroundStyle(.white).font(.system(size: 15, weight: .semibold))
            }
            VStack(alignment: .leading, spacing: 1) {
                Text("TapLogin").font(.headline)
                Text(settings.computerName).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(model.serverState, systemImage: "dot.radiowaves.left.and.right")
                .font(.caption)
            if let last = log.events.first(where: { $0.kind == .verified }) {
                Label("Last verified \(last.date.formatted(.relative(presentation: .named))) by \(last.deviceName ?? "a phone")",
                      systemImage: "checkmark.seal.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            }
            Text("Prototype: taps are verified and logged. macOS is not unlocked.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.accentColor.opacity(0.08)))
    }

    private func open(_ id: String, then action: (() -> Void)? = nil) {
        action?()
        openWindow(id: id)
        NSApp.activate(ignoringOtherApps: true)
    }
}

struct MenuRow: View {
    let title: String
    let systemImage: String
    var badge: String? = nil
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack {
                Image(systemName: systemImage).frame(width: 20).foregroundStyle(Color.accentColor)
                Text(title)
                Spacer()
                if let badge { Text(badge).font(.caption).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 7).fill(hovering ? Color.primary.opacity(0.08) : .clear))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Rounded card used across the companion's windows.
struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.06)))
    }
}
