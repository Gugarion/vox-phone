import AVFoundation
import SwiftUI
import UserNotifications

/// The Talk screen until the conversation screen comes: the session the Talk action sends to, the Talk button,
/// recordings waiting to go again, the settings and the log.
struct TestView: View {
    @EnvironmentObject private var session: VoiceSession
    @EnvironmentObject private var phone: PhoneStore
    @AppStorage(VoiceSession.lowerGameSoundKey) private var lowerGameSound = true
    @AppStorage(VoiceSession.speechLevelKey) private var speechLevel = -40.0
    @AppStorage("askedPermissions") private var askedPermissions = false
    @State private var message = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Send to") {
                    if phone.sessions.isEmpty {
                        Text(phone.problem ?? "No sessions on the PC.").foregroundStyle(.secondary)
                    }
                    ForEach(phone.sessions) { s in
                        Button {
                            phone.select(s)
                        } label: {
                            HStack {
                                Text(s.name.isEmpty ? s.key : s.name)
                                if !s.isOpen { Text("ended").font(.caption).foregroundStyle(.secondary) }
                                Spacer()
                                if s.id == phone.selectedID { Image(systemName: "checkmark") }
                            }
                        }
                    }
                }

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
                    if let outcome = session.lastOutcome { Text("Last: \(outcome)").foregroundStyle(.secondary) }
                    if !message.isEmpty { Text(message).foregroundStyle(.red) }
                }

                if !phone.outbox.isEmpty {
                    Section("Not sent") {
                        ForEach(phone.outbox, id: \.messageID) { item in
                            OutboxRow(item: item)
                        }
                    }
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
            .refreshable { await phone.refreshSessions() }
        }
        .task { await askOnce() }
        .task { await phone.followSessions() }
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

/// A recording kept on the phone: why it didn't go, and what can be done.
private struct OutboxRow: View {
    @EnvironmentObject private var session: VoiceSession
    @EnvironmentObject private var phone: PhoneStore
    let item: PendingMessage

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(item.sessionName.isEmpty ? "No session" : "To \(item.sessionName)")
            if let error = item.lastError { Text(error).font(.caption).foregroundStyle(.secondary) }
            HStack {
                if item.offersSendAgain {
                    Button("Send again") { session.sendAgain(item.messageID) }
                        .disabled(session.phase != .idle)
                }
                if item.status == .chooseSession || item.status == .sendAgain,
                   let picked = phone.selected, picked.id != item.sessionID {
                    Button("Send to \(picked.name)") {
                        phone.retarget(item.messageID, to: picked)
                        session.sendAgain(item.messageID)
                    }
                    .disabled(session.phase != .idle)
                }
                Spacer()
                Button("Delete", role: .destructive) { phone.discard(item.messageID) }
            }
            .buttonStyle(.borderless)
        }
    }
}
