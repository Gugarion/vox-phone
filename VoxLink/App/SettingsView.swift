import SwiftUI

/// Settings: how recording and answers behave, the last screenshot the Talk action took, and the log.
struct SettingsView: View {
    @EnvironmentObject private var session: VoiceSession
    @EnvironmentObject private var waiting: WaitingStore
    @EnvironmentObject private var notifications: Notifications
    @AppStorage(VoiceSession.lowerGameSoundKey) private var lowerGameSound = true
    @AppStorage(VoiceSession.speechLevelKey) private var speechLevel = -40.0

    var body: some View {
        NavigationStack {
            Form {
                if waiting.pairing != nil {
                    Section("Notifications") {
                        Text(notifications.status.line)
                        if notifications.status == .offInSettings,
                           let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                            Link("Open iOS Settings", destination: url)
                        }
                    }
                }

                Section("Settings") {
                    Toggle("Lower the game's sound", isOn: $lowerGameSound)
                    VStack(alignment: .leading) {
                        Text("Speech level: \(Int(speechLevel)) dB")
                        Slider(value: $speechLevel, in: -60 ... -20, step: 1)
                    }
                }

                Section("Last screenshot") {
                    if let image = session.screenshot {
                        Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 240)
                    } else {
                        Text("None yet").foregroundStyle(.secondary)
                    }
                }

                Section("Log") {
                    HStack {
                        ShareLink("Share log", item: session.logFile)
                        Spacer()
                        Button("Clear log", role: .destructive) { session.clearLog() }
                            .buttonStyle(.borderless)
                    }
                    ForEach(Array(session.logLines.enumerated().reversed()), id: \.offset) { _, line in
                        Text(line).font(.caption.monospaced())
                    }
                }
            }
            .navigationTitle("Settings")
        }
    }
}
