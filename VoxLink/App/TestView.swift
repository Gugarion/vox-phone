import AVFoundation
import SwiftUI
import UserNotifications

/// The test app's one screen: the Talk button, the last screenshot, the settings and the log.
struct TestView: View {
    @EnvironmentObject private var session: VoiceSession
    @AppStorage(VoiceSession.lowerGameSoundKey) private var lowerGameSound = true
    @AppStorage(VoiceSession.speechLevelKey) private var speechLevel = -40.0
    @AppStorage(VoiceSession.pcAddressKey) private var pcAddress = ""
    @AppStorage("askedPermissions") private var askedPermissions = false
    @State private var message = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button {
                        Task {
                            do {
                                try await session.press(screenshot: nil)
                                message = ""
                            } catch {
                                message = error.localizedDescription
                            }
                        }
                    } label: {
                        Label(session.phase == .recording ? "Stop" : "Talk",
                              systemImage: session.phase == .recording ? "stop.circle.fill" : "mic.circle.fill")
                            .font(.title2)
                    }
                    Text("Now: \(phaseWords)").foregroundStyle(.secondary)
                    if !message.isEmpty { Text(message).foregroundStyle(.red) }
                }

                Section("Last screenshot") {
                    if let image = session.screenshot {
                        Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 240)
                    } else {
                        Text("None yet").foregroundStyle(.secondary)
                    }
                }

                Section("Settings") {
                    Toggle("Lower the game's sound", isOn: $lowerGameSound)
                    VStack(alignment: .leading) {
                        Text("Speech level: \(Int(speechLevel)) dB")
                        Slider(value: $speechLevel, in: -60 ... -20, step: 1)
                    }
                    TextField("PC address", text: $pcAddress)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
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
            .navigationTitle("Vox Link")
        }
        .task { await askOnce() }
    }

    private var phaseWords: String {
        switch session.phase {
        case .idle: return "idle"
        case .recording: return "recording"
        case .waiting: return "waiting"
        }
    }

    /// Microphone and notifications, asked on the first open.
    private func askOnce() async {
        guard !askedPermissions else { return }
        askedPermissions = true
        _ = await AVAudioApplication.requestRecordPermission()
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }
}
