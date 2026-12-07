import SwiftUI

@main
struct TapLoginMacApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            MenuView()
                .injecting(model)
        } label: {
            Image(systemName: model.devices.isEmpty ? "wave.3.right.circle" : "wave.3.right.circle.fill")
        }
        .menuBarExtraStyle(.window)

        Window("Pair New Phone", id: WindowID.pair) {
            PairPhoneView().injecting(model)
        }
        .windowResizability(.contentSize)

        Window("Registered Devices", id: WindowID.devices) {
            DevicesView().injecting(model)
        }

        Window("Configure NFC Tag", id: WindowID.tag) {
            TagConfigView().injecting(model)
        }
        .windowResizability(.contentSize)

        Window("Authentication History", id: WindowID.history) {
            HistoryView().injecting(model)
        }

        Window("Security Settings", id: WindowID.settings) {
            SecuritySettingsView().injecting(model)
        }
        .windowResizability(.contentSize)
    }
}

enum WindowID {
    static let pair = "pair"
    static let devices = "devices"
    static let tag = "tag"
    static let history = "history"
    static let settings = "settings"
}

extension View {
    /// Shares the model and its observable parts with a window's views.
    @MainActor func injecting(_ model: AppModel) -> some View {
        environmentObject(model)
            .environmentObject(model.settings)
            .environmentObject(model.log)
    }
}
