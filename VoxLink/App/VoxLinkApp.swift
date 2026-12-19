import SwiftUI

@main
struct VoxLinkApp: App {
    init() {
        // Also runs when the Talk action starts the app in the background: it logs the launch and sets the hooks.
        _ = VoiceSession.shared
    }

    var body: some Scene {
        WindowGroup {
            TestView().environmentObject(VoiceSession.shared)
        }
    }
}
