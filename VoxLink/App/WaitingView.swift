import SwiftUI

/// "Waiting": every lane's open questions and the vox sessions' permission requests, oldest first, then the
/// answered ones of the last 14 days. Read when the app opens and every 5 s while it is on screen.
struct WaitingView: View {
    static let sendSpokenNowKey = "spokenAnswers.sendNow"

    @EnvironmentObject private var store: WaitingStore
    @EnvironmentObject private var notifications: Notifications
    @Environment(\.scenePhase) private var scenePhase
    @State private var pairing = false
    @State private var showRecent = false

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            List {
                if store.pairing == nil {
                    Section {
                        Text("Pair with the PC to see the questions waiting for you.")
                        Button("Pair") { pairing = true }
                    }
                } else {
                    if let problem = store.problem {
                        Section { Label(problem, systemImage: "wifi.exclamationmark").foregroundStyle(.orange) }
                    }
                    Section {
                        if store.waiting.isEmpty {
                            Text(store.lastRead == nil ? "Reading…" : "Nothing waiting.").foregroundStyle(.secondary)
                        }
                        ForEach(store.waiting) { card in
                            Group {
                                switch card {
                                case .ask(let ask): AskCardView(ask: ask)
                                case .permission(let p): PermissionCardView(card: p)
                                case .unknown: EmptyView()
                                }
                            }
                            .id(card.id)
                        }
                    } header: {
                        Text("Waiting")
                    } footer: {
                        if let t = store.lastRead {
                            Text("Read at \(t.formatted(date: .omitted, time: .standard))")
                        }
                    }
                    if !store.recent.isEmpty {
                        Section("Answered, last 14 days") {
                            DisclosureGroup("\(store.recent.count) recent", isExpanded: $showRecent) {
                                ForEach(store.recent) { RecentRow(ask: $0) }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Waiting")
            .refreshable { await store.refresh() }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { pairing = true } label: { Image(systemName: "gearshape") }
                }
            }
            .sheet(isPresented: $pairing) { PairView().environmentObject(store) }
            .onChange(of: notifications.openCard) { _, _ in show(proxy) }
            .onChange(of: store.lastRead) { _, _ in show(proxy) }
            .onAppear { show(proxy) }
            }
        }
        // Reads while on screen and in the foreground; the task stops when either ends.
        .task(id: scenePhase == .active && store.pairing != nil) {
            guard scenePhase == .active, store.pairing != nil else { return }
            await store.refreshWhileOpen()
        }
    }

    /// To the card a notification tap asked for. A card not in a list read after the tap was answered elsewhere:
    /// the tap just opens the tab.
    private func show(_ proxy: ScrollViewProxy) {
        guard let card = notifications.openCard else { return }
        if store.waiting.contains(where: { $0.id == card }) {
            notifications.openCard = nil
            withAnimation { proxy.scrollTo(card, anchor: .top) }
        } else if let read = store.lastRead, read > notifications.openCardAt {
            notifications.openCard = nil
        }
    }
}

private struct CardHeader: View {
    let title: String
    let detail: String
    let createdAt: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                if let age = LocalTime.age(createdAt) { Text(age).font(.caption).foregroundStyle(.secondary) }
            }
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct AskCardView: View {
    let ask: Ask
    @EnvironmentObject private var store: WaitingStore
    @AppStorage(WaitingView.sendSpokenNowKey) private var sendSpokenNow = false
    @ObservedObject private var dictation = Dictation.shared
    @State private var speakProblem: String?
    @State private var text = ""
    @State private var spoken = false
    @State private var message: String?
    @State private var confirmDrop = false

    private var busy: Bool { store.busy.contains("ask:" + ask.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardHeader(title: ask.sessionName.isEmpty ? ask.project : ask.sessionName,
                       detail: [ask.machine, ask.project].filter { !$0.isEmpty }.joined(separator: " · "),
                       createdAt: ask.createdAt)
            Text(ask.question).font(.body.weight(.semibold))
            if let context = ask.context, !context.isEmpty {
                Text(context).font(.callout).foregroundStyle(.secondary)
            }
            if !ask.waiting {
                Label(waitingWords, systemImage: "moon.zzz").font(.caption).foregroundStyle(.orange)
            }
            ForEach(Array(ask.options.enumerated()), id: \.offset) { index, option in
                Button {
                    Task { message = await store.answer(ask, text: nil, option: index, spoken: false) }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(option.label).fontWeight(.medium)
                            if option.recommended == true {
                                Text("recommended").font(.caption2).padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(.tint.opacity(0.15), in: Capsule())
                            }
                        }
                        if let d = option.description, !d.isEmpty {
                            Text(d).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .disabled(busy)
            }
            HStack(alignment: .bottom) {
                TextField(listening ? "Listening…" : "Your answer", text: $text, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1 ... 6)
                    .onChange(of: text) { _, new in if new.isEmpty { spoken = false } }
                speakButton
                Button("Send") { send(text, spoken: spoken) }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            HStack {
                if busy { ProgressView() }
                if let m = message ?? speakProblem { Text(m).font(.caption).foregroundStyle(.red) }
                Spacer()
                Button("Drop", role: .destructive) { confirmDrop = true }
                    .font(.caption)
                    .buttonStyle(.borderless)
                    .disabled(busy)
            }
        }
        .padding(.vertical, 4)
        .confirmationDialog("Drop this question? The lane is told it was dropped.", isPresented: $confirmDrop,
                            titleVisibility: .visible) {
            Button("Drop", role: .destructive) { Task { message = await store.drop(ask) } }
        }
        .onChange(of: dictation.text) { _, new in if listening { text = new } }
        // The card can leave the list mid-hold (answered elsewhere): don't leave the microphone on.
        .onDisappear { dictation.cancel(owner: ask.id) }
    }

    /// Hold to speak; let go to stop. An endless long press reports the finger going down and coming up, and also
    /// "up" when the press is cancelled (the list scrolls, an alert shows), so the microphone never stays on.
    private var speakButton: some View {
        Image(systemName: listening ? "mic.fill" : "mic")
            .font(.title3)
            .foregroundStyle(listening ? Color.red : Color.accentColor)
            .frame(width: 36, height: 36)
            .contentShape(Rectangle())
            .onLongPressGesture(minimumDuration: .infinity, maximumDistance: 60, perform: {}) { pressing in
                if pressing {
                    speakProblem = nil
                    Task {
                        await dictation.start(owner: ask.id)
                        if let p = dictation.problem { speakProblem = p }
                    }
                } else {
                    Task {
                        let words = await dictation.stop(owner: ask.id)
                        guard !words.isEmpty else { return }
                        text = words
                        spoken = true
                        if sendSpokenNow { send(words, spoken: true) }
                    }
                }
            }
            .disabled(busy)
            .accessibilityLabel("Hold to speak")
    }

    private var listening: Bool { dictation.owner == ask.id && dictation.listening }

    private var waitingWords: String {
        if let seen = ask.waiterSeenAt, let t = LocalTime.clock(seen) { return "Nobody waiting since \(t)" }
        return "Nobody waiting"
    }

    private func send(_ words: String, spoken: Bool) {
        let t = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        Task {
            message = await store.answer(ask, text: t, option: nil, spoken: spoken)
            if message == nil {
                text = ""
                self.spoken = false
            }
        }
    }
}

struct PermissionCardView: View {
    let card: PermissionCard
    @EnvironmentObject private var store: WaitingStore
    @State private var message: String?

    private var busy: Bool { store.busy.contains("perm:" + card.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardHeader(title: card.session, detail: "Permission request", createdAt: card.createdAt)
            Text(card.tool).font(.body.weight(.semibold))
            if !card.description.isEmpty { Text(card.description).font(.callout) }
            if !card.inputPreview.isEmpty {
                Text(card.inputPreview).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(8)
            }
            HStack {
                Button("Allow") { Task { message = await store.verdict(card, allow: true) } }
                    .buttonStyle(.borderedProminent)
                Button("Deny", role: .destructive) { Task { message = await store.verdict(card, allow: false) } }
                    .buttonStyle(.bordered)
                if busy { ProgressView() }
            }
            .disabled(busy)
            if let message { Text(message).font(.caption).foregroundStyle(.red) }
        }
        .padding(.vertical, 4)
    }
}

private struct RecentRow: View {
    let ask: Ask

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(ask.question).font(.callout).lineLimit(3)
            Text(summary).font(.caption).foregroundStyle(.secondary)
        }
    }

    private var summary: String {
        var parts = [ask.sessionName.isEmpty ? ask.project : ask.sessionName]
        if let a = ask.answer {
            parts.append("“\(a.text)”" + (a.spoken == true ? " (spoken)" : ""))
            parts.append("on \(a.device)" + (LocalTime.clock(a.at).map { " at \($0)" } ?? ""))
        } else {
            parts.append(ask.state + (ask.closedBy.map { " by \($0)" } ?? ""))
            if let at = ask.closedAt, let t = LocalTime.clock(at) { parts.append(t) }
        }
        return parts.joined(separator: " · ")
    }
}
