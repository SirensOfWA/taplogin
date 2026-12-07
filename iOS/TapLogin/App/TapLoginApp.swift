import SwiftUI

@main
struct TapLoginApp: App {
    @StateObject private var state = AppState()

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environmentObject(state)
                .tint(.blue)
                // Universal links, including those delivered by background NFC tag reading.
                .onOpenURL { state.handle(url: $0) }
                .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                    // Background tag reads arrive as a browsing activity; the URL is the
                    // tag's first URI record (also available in `activity.ndefMessagePayload`).
                    if let url = activity.webpageURL { state.handle(url: url) }
                }
        }
    }
}
