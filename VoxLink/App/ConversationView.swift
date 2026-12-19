import AVFoundation
import SwiftUI

/// The first tab (layout A): the sessions in a row, the picked session's conversation (what the PC heard, the
/// answers with Play again, failures with what to do, permission requests), and at the bottom the screenshot tray
/// and Hold to talk. The pick is the one the Talk action sends to.
struct ConversationView: View {
    @EnvironmentObject private var session: VoiceSession
    @EnvironmentObject private var phone: PhoneStore
    @EnvironmentObject private var waiting: WaitingStore
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("askedPermissions") private var askedPermissions = false

    private var active: Bool { scenePhase == .active && waiting.pairing != nil }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                SessionRow()
                Divider()
                if waiting.pairing == nil {
                    ContentUnavailableView("Not paired", systemImage: "link",
                                           description: Text("Pair with the PC on the Waiting tab."))
                } else {
                    ConversationList()
                }
                Divider()
                Composer().padding()
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
        }
        .task { await askOnce() }
        // Held reads while on screen: the session list, and the picked session's conversation.
        .task(id: active) {
            guard active else { return }
            await phone.followSessions()
        }
        .task(id: "\(phone.selectedID ?? "")|\(active)") {
            guard active, let id = phone.selectedID else { return }
            await phone.followConversation(id)
        }
    }

    private var title: String {
        guard let s = phone.selected else { return "Talk" }
        return SessionRules.label(s, among: phone.sessions)
    }

    /// The microphone, asked on the first open. Notifications are asked once paired (`Notifications.start`).
    private func askOnce() async {
        guard !askedPermissions else { return }
        askedPermissions = true
        _ = await AVAudioApplication.requestRecordPermission()
    }
}

/// The picked session's messages and permission requests, then the recordings still on the phone.
private struct ConversationList: View {
    @EnvironmentObject private var phone: PhoneStore

    var body: some View {
        let conversation = phone.selectedID.flatMap { phone.conversations[$0] }
        let shown = Set(conversation?.messages.map(\.messageID) ?? [])
        // Recordings that didn't make it into this conversation: not sent yet, refused, or waiting for a session.
        let notSent = phone.outbox.filter { $0.status != .sent && !shown.contains($0.messageID) }
        ScrollViewReader { proxy in
            List {
                if phone.selectedID == nil {
                    Text("Pick a session above. The Talk action sends there too.").foregroundStyle(.secondary)
                } else if let conversation {
                    if conversation.messages.isEmpty && conversation.permissions.isEmpty {
                        Text("Nothing asked yet. Hold to talk below.").foregroundStyle(.secondary)
                    }
                    ForEach(conversation.messages) { m in
                        MessageView(message: m, pending: phone.outbox.first { $0.messageID == m.messageID })
                            .id(m.messageID)
                            .listRowSeparator(.hidden)
                    }
                    if !conversation.permissions.isEmpty {
                        Section("Permission requests") {
                            ForEach(conversation.permissions) { PermissionCardView(card: $0) }
                        }
                    }
                } else {
                    Text("Reading…").foregroundStyle(.secondary)
                }
                if !notSent.isEmpty {
                    Section("Not sent") {
                        ForEach(notSent, id: \.messageID) { OutboxRow(item: $0) }
                    }
                }
                Color.clear.frame(height: 1).id("end").listRowSeparator(.hidden)
            }
            .listStyle(.plain)
            .refreshable {
                await phone.refreshSessions()
                if let id = phone.selectedID { _ = await phone.readConversation(id) }
            }
            .onChange(of: conversation?.messages.count) { _, _ in scroll(proxy, conversation) }
            .onChange(of: conversation?.messages.last?.answers.count) { _, _ in scroll(proxy, conversation) }
            .onChange(of: phone.focusMessage) { _, new in if new != nil { scroll(proxy, conversation) } }
            .onAppear { scroll(proxy, conversation, animated: false) }
        }
    }

    /// To the message a notification tap asked for, once the conversation has it; otherwise to the end.
    private func scroll(_ proxy: ScrollViewProxy, _ conversation: Conversation?, animated: Bool = true) {
        if let focus = phone.focusMessage {
            guard let conversation else { return }  // not read yet: wait for it
            phone.focusMessage = nil
            if conversation.message(focus) != nil {
                withAnimation { proxy.scrollTo(focus, anchor: .top) }
                return
            }
        }
        if animated { withAnimation { proxy.scrollTo("end") } } else { proxy.scrollTo("end") }
    }
}

/// One question: what the PC heard, then each answer, then where it stands or why it failed.
private struct MessageView: View {
    @EnvironmentObject private var session: VoiceSession
    let message: PhoneMessage
    let pending: PendingMessage?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Spacer(minLength: 40)
                VStack(alignment: .trailing, spacing: 4) {
                    Text(heard).italic(message.heardText == nil)
                    HStack(spacing: 8) {
                        if message.screenshots > 0 {
                            Label("\(message.screenshots)", systemImage: "photo").labelStyle(.titleAndIcon)
                        }
                        if let t = LocalTime.clock(message.createdAt) { Text(t) }
                    }
                    .font(.caption2).foregroundStyle(.secondary)
                }
                .padding(10)
                .background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
            }
            ForEach(message.answers, id: \.n) { AnswerView(message: message, answer: $0) }
            if let cut = MessageRules.cutShort(message) {
                Label(cut, systemImage: "scissors").font(.caption).foregroundStyle(.orange)
            }
            // Ticks once a minute, so "Still waiting" shows without a new read.
            TimelineView(.periodic(from: .now, by: 30)) { context in
                if let progress = MessageRules.progress(message, now: context.date) {
                    HStack(spacing: 6) {
                        if progress == "Still waiting" {
                            Image(systemName: "hourglass")
                        } else {
                            ProgressView().controlSize(.small)
                        }
                        Text(progress)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let line = MessageRules.failure(message, pending: pending) {
                FailureView(line: line, item: pending)
            }
        }
        .padding(.vertical, 4)
    }

    private var heard: String {
        if let text = message.heardText, !text.isEmpty { return text }
        if message.failure == "nothing_heard" { return "Nothing heard" }
        if message.failure == "recognition_failed" { return "Not understood" }
        return message.recognizedAt == nil && !message.isSettled ? "Listening…" : "…"
    }
}

private struct AnswerView: View {
    @EnvironmentObject private var session: VoiceSession
    let message: PhoneMessage
    let answer: PhoneAnswer
    @State private var problem: String?

    private var key: String { "\(message.messageID)#\(answer.n)" }

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(answer.text).textSelection(.enabled)
                if let problem { Text(problem).font(.caption).foregroundStyle(.red) }
            }
            .padding(10)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
            Button {
                if session.replaying == key {
                    session.stopReplay()
                } else {
                    Task { problem = await session.playAgain(messageID: message.messageID, n: answer.n) }
                }
            } label: {
                Image(systemName: session.replaying == key ? "stop.circle.fill" : "play.circle")
                    .font(.title2)
            }
            .buttonStyle(.borderless)
            .disabled(session.phase != .idle)
            .accessibilityLabel(session.replaying == key ? "Stop" : "Play again")
            Spacer(minLength: 24)
        }
    }
}

/// A failed question: what happened, what to do, and the button for it when there is one.
private struct FailureView: View {
    let line: FailureLine
    let item: PendingMessage?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(line.label, systemImage: "exclamationmark.triangle").font(.callout.weight(.semibold))
                .foregroundStyle(.orange)
            Text(line.hint).font(.caption).foregroundStyle(.secondary)
            if let item, line.action != .askAgain { ResendControls(item: item) }
        }
    }
}

/// A recording kept on the phone that didn't reach a session.
private struct OutboxRow: View {
    @EnvironmentObject private var phone: PhoneStore
    let item: PendingMessage

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(item.sessionName.isEmpty ? "No session" : "To \(item.sessionName)")
            if let error = item.lastError { Text(error).font(.caption).foregroundStyle(.secondary) }
            if item.status == .ready {
                HStack { ProgressView().controlSize(.small); Text("Sending").font(.caption) }
            }
            ResendControls(item: item)
        }
    }
}

/// Send again (same session), Send to… (another open session, after a 409 or when none was picked) and Delete.
/// Every resend keeps the message ID, so the PC sees the same message.
private struct ResendControls: View {
    @EnvironmentObject private var session: VoiceSession
    @EnvironmentObject private var phone: PhoneStore
    let item: PendingMessage

    var body: some View {
        let others = SessionRules.ordered(phone.sessions).filter { $0.isOpen && $0.id != item.sessionID }
        HStack {
            if item.offersSendAgain {
                Button("Send again") { session.sendAgain(item.messageID) }
                    .buttonStyle(.borderedProminent)
            }
            if item.status == .chooseSession || item.status == .sendAgain, !others.isEmpty {
                Menu("Send to…") {
                    ForEach(others) { s in
                        Button(SessionRules.label(s, among: phone.sessions)) {
                            // After a closed session, the next questions go to the new one too.
                            if item.sessionID == phone.selectedID { phone.select(s) }
                            phone.retarget(item.messageID, to: s)
                            session.sendAgain(item.messageID)
                        }
                    }
                }
                .buttonStyle(.bordered)
            } else if item.status == .chooseSession {
                Text("No other session is open.").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if item.status != .ready {
                Button("Delete", role: .destructive) { phone.discard(item.messageID) }
            }
        }
        .buttonStyle(.borderless)
        .disabled(session.phase != .idle)
    }
}

/// The bottom of the screen: the screenshot tray and Hold to talk.
private struct Composer: View {
    @EnvironmentObject private var session: VoiceSession
    @EnvironmentObject private var phone: PhoneStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 10) {
            ScreenshotTray()
            holdButton
            Text(status).font(.caption).foregroundStyle(problem == nil ? Color.secondary : Color.red)
                .multilineTextAlignment(.center)
        }
        // The microphone never outlives the screen: leaving the app ends a hold as if the finger came up.
        .onChange(of: scenePhase) { _, now in if now != .active { session.holdEnded() } }
    }

    private var recording: Bool { session.phase == .recording }

    /// Press to record, let go to send. An endless long press reports the finger going down and coming up, and
    /// also "up" when the press is cancelled (the list scrolls, an alert shows), so the microphone never stays on.
    private var holdButton: some View {
        HStack(spacing: 10) {
            Image(systemName: recording ? "waveform" : "mic.fill")
                .symbolEffect(.variableColor.iterative, isActive: recording)
            Text(recording ? "Let go to send" : "Hold to talk")
        }
        .font(.title3.weight(.semibold))
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, minHeight: 56)
        .background(recording ? Color.red : Color.accentColor, in: Capsule())
        .contentShape(Capsule())
        .onLongPressGesture(minimumDuration: .infinity, maximumDistance: 80, perform: {}) { pressing in
            if pressing {
                // Set after the hold, so a failure that resets the phase still shows.
                problem = session.holdBegan()
            } else {
                session.holdEnded()
            }
        }
        .onDisappear { session.holdEnded() }
        .accessibilityLabel("Hold to talk")
        .accessibilityHint("Press and hold, speak, then let go to send.")
    }

    private var status: String {
        if let problem { return problem }
        switch session.phase {
        case .recording: return "Recording. Silence doesn't stop it; let go when you're done."
        case .waiting: return "Waiting for the answer. A new hold asks something else."
        case .idle:
            if let s = phone.selected {
                if !s.isOpen || !phone.sessions.contains(where: { $0.id == s.id }) {
                    return "\(s.name.isEmpty ? "That session" : s.name) has ended. Pick another."
                }
            } else if phone.sessions.filter(\.isOpen).count != 1 {
                return "Pick a session first."
            }
            return session.lastOutcome.map { "Last: \($0)" } ?? "The answer plays as soon as it comes."
        }
    }
}
