import SwiftUI

@main
struct VoxLinkApp: App {
    init() {
        // Also runs when the Talk action starts the app in the background: it logs the launch and sets the hooks.
        _ = VoiceSession.shared
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(WaitingStore.shared)
                .environmentObject(VoiceSession.shared)
                .environmentObject(PhoneStore.shared)
        }
    }
}

private struct RootView: View {
    @EnvironmentObject private var store: WaitingStore
    @EnvironmentObject private var phone: PhoneStore
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView {
            ConversationView()
                .tabItem { Label("Talk", systemImage: "waveform") }
                .badge(phone.sessions.reduce(0) { $0 + $1.unheard })
            WaitingView()
                .tabItem { Label("Waiting", systemImage: "questionmark.bubble") }
                .badge(store.waiting.count)
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
        // Each time the app comes to the front: recordings the PC no longer needs leave the phone.
        .task(id: scenePhase == .active && store.pairing != nil) {
            guard scenePhase == .active, store.pairing != nil else { return }
            await phone.tidyOutbox()
        }
    }
}
