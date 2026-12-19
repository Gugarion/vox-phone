import Foundation
import SwiftUI

/// A screenshot in the tray. The file name starts with the time it was added, so the tray keeps its order.
struct TrayShot: Identifiable, Equatable {
    let fileName: String
    let data: Data
    var id: String { fileName }

    init(data: Data, at now: Date = Date()) {
        fileName = String(format: "%013.0f-", now.timeIntervalSince1970 * 1000) + UUID().uuidString + "."
            + ImageKind(data).ext
        self.data = data
    }

    init(fileName: String, data: Data) {
        self.fileName = fileName
        self.data = data
    }
}

/// The phone's side of talking to sessions: the session list and the one picked, the outbox of recordings on
/// their way, and the conversations read from the router. Conversations and answer audio stay in memory only;
/// recordings and screenshots stay on disk (excluded from backup) only until the PC can't ask for them again.
@MainActor
final class PhoneStore: ObservableObject {
    static let shared = PhoneStore()

    @Published private(set) var sessions: [PhoneSession] = []
    @Published private(set) var conversations: [String: Conversation] = [:]
    @Published private(set) var outbox: [PendingMessage] = []
    /// Why the last list read failed.
    @Published private(set) var problem: String?
    /// The picked session; the Talk action sends there. Kept across launches.
    @Published private(set) var selectedID: String?

    /// Screenshots picked in the app, waiting to go with the next message (whatever starts it). On disk, so they
    /// survive the app being stopped; at most `Screenshots.limit`.
    @Published private(set) var tray: [TrayShot] = []

    /// The one place where answers and failures arrive: every conversation read is compared with the one before, and
    /// what is new is handed here (step 8's notifications start from this).
    var onArrival: [(Arrival, Conversation) -> Void] = []
    var log: (String) -> Void = { _ in }

    private var sessionsRev: String?
    /// No disk cache: questions and answers stay off the phone's storage.
    private let http = URLSession(configuration: .ephemeral)
    private let folder: URL
    private let trayFolder: URL
    private let defaults = UserDefaults.standard
    private static let selectedKey = "phone.selected.id", selectedNameKey = "phone.selected.name",
                       selectedNamedKey = "phone.selected.named"

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        folder = support.appendingPathComponent("outbox", isDirectory: true)
        trayFolder = support.appendingPathComponent("tray", isDirectory: true)
        for dir in [folder, trayFolder] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var d = dir
            try? d.setResourceValues(values)
        }
        selectedID = defaults.string(forKey: Self.selectedKey)
        outbox = loadOutbox()
        tray = loadTray()
    }

    private var api: PhoneAPI? {
        WaitingStore.shared.pairing.map { PhoneAPI(base: $0.base, key: $0.key) }
    }

    // MARK: The picked session

    /// The picked session as last listed, or as it was when picked if the list hasn't been read yet.
    var selected: PhoneSession? {
        guard let id = selectedID else { return nil }
        if let s = sessions.first(where: { $0.id == id }) { return s }
        return PhoneSession(id: id, name: defaults.string(forKey: Self.selectedNameKey) ?? "",
                            named: defaults.bool(forKey: Self.selectedNamedKey))
    }

    /// A message the conversation scrolls to once it shows it, set by a notification tap.
    @Published var focusMessage: String?

    /// A notification tap: picks the session and shows its conversation at that message.
    func open(sessionID: String, messageID: String?) async {
        if !sessions.contains(where: { $0.id == sessionID }) { await refreshSessions() }
        if let s = sessions.first(where: { $0.id == sessionID }) {
            select(s)
        } else if selectedID != sessionID {
            select(PhoneSession(id: sessionID, name: ""))
        }
        focusMessage = messageID?.lowercased()
    }

    func select(_ session: PhoneSession) {
        selectedID = session.id
        defaults.set(session.id, forKey: Self.selectedKey)
        defaults.set(session.name, forKey: Self.selectedNameKey)
        defaults.set(session.named, forKey: Self.selectedNamedKey)
    }

    /// Where a new recording goes: the picked session, or the only open one when none is picked.
    func target() async -> PhoneSession? {
        if let s = selected { return s }
        await refreshSessions()
        let open = sessions.filter(\.isOpen)
        guard open.count == 1 else { return nil }
        select(open[0])
        return open[0]
    }

    // MARK: Session list

    func refreshSessions(wait: Int = 0) async {
        guard let api else { return }
        let result = await call(api.sessionsRequest(since: wait > 0 ? sessionsRev : nil, wait: wait),
                                as: SessionList.self)
        switch result {
        case .success(let list):
            sessionsRev = list.rev
            sessions = list.sessions
            problem = nil
            // The picked session was relaunched under its name: follow it.
            if let id = selectedID,
               let next = SessionRules.follow(selectedID: id, name: defaults.string(forKey: Self.selectedNameKey) ?? "",
                                              named: defaults.bool(forKey: Self.selectedNamedKey), in: list.sessions) {
                log("pick follows a relaunch to \(next.id.prefix(8))")
                select(next)
            }
        case .failure(let e):
            problem = e.localizedDescription
        }
    }

    /// Keeps the list current with held reads until the task is cancelled.
    func followSessions() async {
        await refreshSessions()
        while !Task.isCancelled {
            let before = sessionsRev
            await refreshSessions(wait: PhoneAPI.holdSeconds)
            // A failed read (or a router that ignores `wait`) mustn't spin.
            if problem != nil || sessionsRev == before { try? await Task.sleep(for: .seconds(problem != nil ? 5 : 1)) }
        }
    }

    // MARK: Conversations

    /// One read of a conversation; a `since` with `wait` holds until it changes. The result lands in `conversations`.
    @discardableResult
    func readConversation(_ sessionID: String, wait: Int = 0) async -> Result<Conversation, PhoneError> {
        guard let api else { return .failure(.unauthorized) }
        let since = wait > 0 ? conversations[sessionID]?.rev : nil
        let result = await call(api.conversationRequest(sessionID: sessionID, since: since, wait: wait),
                                as: Conversation.self)
        if case .success(let c) = result { arrived(c, for: sessionID) }
        return result
    }

    /// Keeps one conversation current with held reads while the screen shows it, until the task is cancelled.
    func followConversation(_ sessionID: String) async {
        await readConversation(sessionID)
        while !Task.isCancelled {
            let before = conversations[sessionID]?.rev
            let result = await readConversation(sessionID, wait: PhoneAPI.holdSeconds)
            var failed = false
            if case .failure = result { failed = true }
            if failed || conversations[sessionID]?.rev == before {
                try? await Task.sleep(for: .seconds(failed ? 5 : 1))
            }
        }
    }

    private func arrived(_ c: Conversation, for sessionID: String) {
        let old = conversations[sessionID]
        guard old != c else { return }
        conversations[sessionID] = c
        for message in c.messages { settleOutbox(message) }
        for arrival in Arrival.between(old, c) {
            if case .failed(let id, let failure) = arrival { log("failed \(id.prefix(8)): \(failure)") }
            onArrival.forEach { $0(arrival, c) }
        }
    }

    /// Looks up every recording that went up but hasn't been seen settled: once per session, without holding.
    /// Run at launch and when the app comes to the front, so files don't stay on the phone when no question was
    /// being followed (a newer press, a keep-alive that ran out, the app stopped).
    func tidyOutbox() async {
        let now = Date()
        for item in outbox where item.isForgotten(message: nil, checked: false, now: now) { remove(item.messageID) }
        let sessionIDs = Set(outbox.filter { $0.status == .sent && !$0.sessionID.isEmpty }.map(\.sessionID))
        for sessionID in sessionIDs {
            let result = await readConversation(sessionID)
            let conversation: Conversation?
            switch result {
            case .success(let c): conversation = c
            case .failure(.notFound): conversation = nil
            case .failure: continue
            }
            for item in outbox where item.sessionID == sessionID && item.status == .sent {
                let message = conversation?.message(item.messageID)
                if item.isForgotten(message: message, checked: true, now: now) { remove(item.messageID) }
            }
        }
    }

    // MARK: Answers

    func answerAudio(messageID: String, n: Int) async -> Result<Data, PhoneError> {
        guard let api else { return .failure(.unauthorized) }
        do {
            let (data, response) = try await http.data(for: api.audioRequest(messageID: messageID, n: n))
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            return status == 200 ? .success(data) : .failure(PhoneAPI.error(status: status, data: data))
        } catch {
            return .failure(.unreachable((error as? URLError)?.localizedDescription ?? "no reply"))
        }
    }

    func markHeard(messageID: String, n: Int) async {
        guard let api else { return }
        if case .failure(let e) = await call(api.heardRequest(messageID: messageID, n: n), as: PhoneMessage.self) {
            log("heard \(n) not recorded: \(e.short)")
        }
    }

    // MARK: Outbox

    /// Moves a finished recording and its screenshots into the outbox, for `session`.
    func enqueue(recording: URL, screenshots: [Data], to session: PhoneSession) throws -> PendingMessage {
        let item = PendingMessage(session: session, screenshots: screenshots.count)
        let dir = folder.appendingPathComponent(item.messageID, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: recording, to: dir.appendingPathComponent("audio.wav"))
        for (i, shot) in screenshots.enumerated() {
            try shot.write(to: dir.appendingPathComponent("shot-\(i + 1)"), options: .atomic)
        }
        save(item)
        outbox.append(item)
        return item
    }

    /// Sends (or sends again) a recording from the outbox, with its own message ID.
    func send(_ messageID: String) async -> Result<PhoneMessage, PhoneError> {
        guard let item = outbox.first(where: { $0.messageID == messageID }) else { return .failure(.notFound) }
        guard let api else { return .failure(.unauthorized) }
        let dir = folder.appendingPathComponent(messageID, isDirectory: true)
        guard let audio = try? Data(contentsOf: dir.appendingPathComponent("audio.wav")) else {
            remove(messageID)
            return .failure(.badAudio)
        }
        let shots = (0 ..< item.screenshots).compactMap {
            try? Data(contentsOf: dir.appendingPathComponent("shot-\($0 + 1)"))
        }
        let original = item.sessionID
        let request = api.uploadRequest(messageID: messageID, sessionID: item.sessionID, followName: item.followName,
                                        audio: audio, screenshots: shots)
        let result = await call(request, as: PhoneMessage.self)
        // Taken again after the wait: a retarget or delete made during the upload stands.
        guard var current = outbox.first(where: { $0.messageID == messageID }) else { return result }
        current.record(result)
        update(current)
        if current.status == .refused { dropRecording(messageID) }
        if case .success(let message) = result {
            // The router followed a relaunched session by its name: the pick follows too.
            if message.sessionID != original, selectedID == original {
                select(sessions.first { $0.id == message.sessionID }
                    ?? PhoneSession(id: message.sessionID, name: item.sessionName, named: item.followName != nil))
            }
            settleOutbox(message)
        }
        return result
    }

    /// After a 409: the same recording goes to another session.
    func retarget(_ messageID: String, to session: PhoneSession) {
        guard var item = outbox.first(where: { $0.messageID == messageID }) else { return }
        item.retarget(to: session)
        update(item)
    }

    /// No session was picked when it was recorded: it waits for one.
    func needsSession(_ messageID: String) {
        guard var item = outbox.first(where: { $0.messageID == messageID }) else { return }
        item.status = .chooseSession
        item.lastError = "No session was picked."
        update(item)
    }

    /// The user gave up on it.
    func discard(_ messageID: String) { remove(messageID) }

    /// The PC's copy of a message from the outbox: its files go once they can't be needed again, and one that failed
    /// before it reached a session turns into Send again.
    private func settleOutbox(_ message: PhoneMessage) {
        guard var item = outbox.first(where: { $0.messageID == message.messageID }) else { return }
        if !PendingMessage.filesStillNeeded(for: message) {
            remove(message.messageID)
        } else if item.note(message) {
            update(item)
            log("outbox: \(message.messageID.prefix(8)) can go again (\(message.failure ?? "failed"))")
        }
    }

    /// The PC refused it for good: the voice and screenshots go now; the entry stays so the user sees why.
    private func dropRecording(_ messageID: String) {
        let dir = folder.appendingPathComponent(messageID, isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.lastPathComponent != "item.json" { try? FileManager.default.removeItem(at: file) }
    }

    private func update(_ item: PendingMessage) {
        guard let i = outbox.firstIndex(where: { $0.messageID == item.messageID }) else { return }
        outbox[i] = item
        save(item)
    }

    private func save(_ item: PendingMessage) {
        let url = folder.appendingPathComponent(item.messageID, isDirectory: true).appendingPathComponent("item.json")
        if let data = try? JSONEncoder().encode(item) { try? data.write(to: url, options: .atomic) }
    }

    private func remove(_ messageID: String) {
        outbox.removeAll { $0.messageID == messageID }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(messageID, isDirectory: true))
        log("outbox: \(messageID.prefix(8)) removed")
    }

    private func loadOutbox() -> [PendingMessage] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { dir in
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("item.json")) else {
                try? FileManager.default.removeItem(at: dir)
                return nil
            }
            guard var item = try? JSONDecoder().decode(PendingMessage.self, from: data) else { return nil }
            // "Sending" when the app stopped: that send was cut off, so it can go again or be deleted.
            if item.status == .ready {
                item.status = .sendAgain
                item.lastError = "The send was cut off."
            }
            return item
        }.sorted { $0.createdAt < $1.createdAt }
    }

    // MARK: Screenshot tray

    /// Adds screenshots (already PNG or JPEG) to the tray, up to the limit. Returns how many didn't fit.
    @discardableResult
    func addToTray(_ shots: [Data]) -> Int {
        var left = 0
        for data in shots {
            guard tray.count < Screenshots.limit else { left += 1; continue }
            let shot = TrayShot(data: data)
            do {
                try data.write(to: trayFolder.appendingPathComponent(shot.fileName), options: .atomic)
                tray.append(shot)
            } catch {
                log("tray: couldn't keep a screenshot: \(error.localizedDescription)")
            }
        }
        log("tray: \(tray.count) screenshot(s)")
        return left
    }

    func removeFromTray(_ id: String) {
        guard let shot = tray.first(where: { $0.id == id }) else { return }
        tray.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: trayFolder.appendingPathComponent(shot.fileName))
    }

    /// The tray's first `max` screenshots, for the message being sent; they leave the tray, the rest stay.
    func takeTray(max: Int = Screenshots.limit) -> [Data] {
        let taken = Array(tray.prefix(Swift.max(0, max)))
        for shot in taken { try? FileManager.default.removeItem(at: trayFolder.appendingPathComponent(shot.fileName)) }
        tray.removeFirst(taken.count)
        return taken.map(\.data)
    }

    private func loadTray() -> [TrayShot] {
        let files = (try? FileManager.default.contentsOfDirectory(at: trayFolder, includingPropertiesForKeys: nil)) ?? []
        return files.map(\.lastPathComponent).sorted().compactMap { name in
            guard let data = try? Data(contentsOf: trayFolder.appendingPathComponent(name)) else { return nil }
            return TrayShot(fileName: name, data: data)
        }
    }

    // MARK: Calls

    private func call<T: Decodable>(_ request: URLRequest, as: T.Type) async -> Result<T, PhoneError> {
        do {
            let (data, response) = try await http.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            return PhoneAPI.decode(T.self, status: status, data: data)
        } catch {
            return .failure(.unreachable((error as? URLError)?.localizedDescription ?? "no reply"))
        }
    }
}
