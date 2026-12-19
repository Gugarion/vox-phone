import SwiftUI

@main
struct VoxLinkApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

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
                .environmentObject(Notifications.shared)
        }
    }
}

private struct RootView: View {
    @EnvironmentObject private var store: WaitingStore
    @EnvironmentObject private var phone: PhoneStore
    @EnvironmentObject private var notifications: Notifications
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        // A notification tap picks the tab.
        TabView(selection: $notifications.tab) {
            ConversationView()
                .tabItem { Label("Talk", systemImage: "waveform") }
                .badge(phone.sessions.reduce(0) { $0 + $1.unheard })
                .tag(AppTab.talk)
            WaitingView()
                .tabItem { Label("Waiting", systemImage: "questionmark.bubble") }
                .badge(store.waiting.count)
                .tag(AppTab.waiting)
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(AppTab.settings)
        }
        // Each time the app comes to the front: notifications are checked (and the token given to the PC), and
        // recordings the PC no longer needs leave the phone.
        .task(id: scenePhase == .active && store.pairing != nil) {
            guard scenePhase == .active, store.pairing != nil else { return }
            notifications.start()
            await phone.tidyOutbox()
        }
    }
}
