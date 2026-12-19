import ActivityKit
import AVFoundation
import UIKit

/// "Open Vox Link once and allow the microphone." Shown by Shortcuts when the button is pressed without permission.
struct OpenAppError: Error, CustomLocalizedStringResourceConvertible, LocalizedError {
    var localizedStringResource: LocalizedStringResource { "Open Vox Link once and allow the microphone." }
    var errorDescription: String? { "Open Vox Link once and allow the microphone." }
}

private struct RecorderError: Error, LocalizedError {
    let errorDescription: String?
}

/// A little background time from iOS, ended once (by `end()` or when the time runs out).
@MainActor
private final class BackgroundGrace {
    private var id: UIBackgroundTaskIdentifier = .invalid

    init(name: String) {
        // iOS calls this on the main thread and wants the task ended before it returns.
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// Tells the session when an answer finished playing (or failed to decode midway).
private final class AnswerPlayerDelegate: NSObject, AVAudioPlayerDelegate {
    private let done: @MainActor (Bool) -> Void

    init(done: @escaping @MainActor (Bool) -> Void) { self.done = done }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let done = done
        Task { @MainActor in done(flag) }
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        let done = done
        Task { @MainActor in done(false) }
    }
}

/// Carries out what `RecordingFlow` decides: the recorder, the upload to the picked session, following the
/// question and playing each answer as it comes, and the Live Activity. Everything worth knowing goes to the log
/// (ids and states only, never what was said or answered).
@MainActor
final class VoiceSession: ObservableObject {
    static let shared = VoiceSession()

    @Published private(set) var phase: FlowPhase = .idle
    @Published private(set) var screenshot: UIImage?
    @Published private(set) var logLines: [String] = []
    /// What the last question came to, for the screen.
    @Published private(set) var lastOutcome: String?

    let logFile: URL
    private let log: TestLog
    private let stayAlive = StayAlive()
    private let store = PhoneStore.shared
    private var flow = RecordingFlow()
    private var detector = SilenceDetector()

    private var recorder: AVAudioRecorder?
    private var meterTimer: Timer?
    private var loudest: Float = -160
    private var quietest: Float = 0
    private var recordingStarted = Date()
    private var lastMeter = Date()
    /// Why the recording is ending, for the log.
    private var reason = ""
    /// The screenshot taken with the press that started this recording.
    private var pendingShot: Data?

    private var activity: Activity<VoiceActivityAttributes>?
    private var finalState: VoiceActivityAttributes.ContentState?
    private var staleDate: Date?
    /// Why the question failed, in a few words, for the Dynamic Island.
    private var failureReason: String?

    /// Counts questions, so the work of an old one (its upload, its reads, its audio) can't touch the next.
    private var turn = 0
    private var queue: AnswerQueue?
    private var following: Task<Void, Never>?
    private var timers: [Task<Void, Never>] = []
    private var answerPlayer: AVAudioPlayer?
    /// The answer being fetched or played now.
    private var playing: Int?
    /// The player keeps only a weak reference to its delegate.
    private var answerDelegate: AnswerPlayerDelegate?

    private let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    private var recordingURL: URL { documents.appendingPathComponent("recording.wav") }
    private var screenshotURL: URL { documents.appendingPathComponent("screenshot") }

    // Settings from the settings screen.
    static let speechLevelKey = "speechLevel", lowerGameSoundKey = "lowerGameSound"
    private var speechLevel: Float {
        Float(UserDefaults.standard.object(forKey: Self.speechLevelKey) as? Double ?? -40)
    }

    private init() {
        logFile = documents.appendingPathComponent("vox-link-log.txt")
        log = TestLog(file: logFile)
        if let data = try? Data(contentsOf: screenshotURL) { screenshot = UIImage(data: data) }
        stayAlive.log = { [weak self] in self?.note($0) }
        stayAlive.lowerOthers = { UserDefaults.standard.object(forKey: VoiceSession.lowerGameSoundKey) as? Bool ?? true }
        stayAlive.onInterruption = { [weak self] in
            guard let self else { return }
            // A paused replay never reports its end: stop it, so it doesn't hang and the sound goes back to others.
            self.stopReplay()
            if self.phase == .waiting { self.answerCutOff() }
            self.handle(.interrupted, reason: "interruption")
        }
        stayAlive.onInterruptionEnded = { [weak self] in self?.interruptionEnded() }
        sweepFinished()
        store.log = { [weak self] in self?.note($0) }
        VoiceHooks.cancel = { [weak self] in self?.cancel() }
        // An activity left over from before the app was stopped would never end otherwise.
        for leftover in Activity<VoiceActivityAttributes>.activities {
            Task { await leftover.end(nil, dismissalPolicy: .immediate) }
        }
        note("app launch")
    }

    // MARK: Entry points

    /// A press of the button (the Talk action or the button on screen).
    func press(screenshot data: Data?) async throws {
        let allowed = AVAudioApplication.shared.recordPermission == .granted
        note("press (microphone \(allowed ? "allowed" : "not allowed"), screenshot \(data == nil ? "no" : "yes"))")
        reason = "second press"
        // Talk wins over an answer being spoken on the Waiting screen: the two share the audio session.
        if Dictation.shared.isActive {
            note("press: spoken answer cancelled")
            Dictation.shared.cancel()
        }
        let actions = flow.handle(.press(micAllowed: allowed))
        if actions.isEmpty { note("press ignored (\(phase == .recording ? "recording" : "just ended by itself"))") }
        // Only the press that starts a recording keeps its screenshot.
        if actions.contains(.startRecording) {
            pendingShot = data
            if let data { keepScreenshot(data) }
        }
        try apply(actions)
    }

    /// Hold to talk, in the app: the finger went down. The recording runs until `holdEnded`; silence doesn't end it.
    /// Returns a problem to show, or nil. Synchronous, so a quick release can't overtake it.
    func holdBegan() -> String? {
        switch AVAudioApplication.shared.recordPermission {
        case .undetermined:
            // The first hold asks; this hold records nothing.
            Task { _ = await AVAudioApplication.requestRecordPermission() }
            return "Allow the microphone, then hold to talk again."
        case .denied:
            return "Allow the microphone for Vox Link in Settings."
        default:
            break
        }
        note("hold")
        reason = "release"
        if Dictation.shared.isActive {
            note("hold: spoken answer cancelled")
            Dictation.shared.cancel()
        }
        let actions = flow.handle(.hold(micAllowed: true))
        if actions.contains(.startRecording) { pendingShot = nil }
        do {
            try apply(actions)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// The finger came up (or the press was cancelled: the list scrolled, the app left the screen).
    func holdEnded() {
        guard flow.holding, phase == .recording else { return }
        let held = Date().timeIntervalSince(recordingStarted)
        note(String(format: "release after %.1f s", held))
        handle(.release(heldFor: held), reason: held < RecordingFlow.minimumHold ? "release too soon" : "release")
    }

    func cancel() {
        note("cancel")
        handle(.cancel, reason: "cancel")
    }

    func clearLog() {
        log.clear()
        logLines = []
    }

    // MARK: The flow

    private func handle(_ event: FlowEvent, reason: String) {
        self.reason = reason
        do {
            try apply(flow.handle(event))
        } catch {
            note("error: \(error.localizedDescription)")
        }
    }

    private func apply(_ actions: [FlowAction]) throws {
        defer { phase = flow.phase }
        for action in actions {
            switch action {
            case .askToOpenApp:
                note("asked to open the app once")
                throw OpenAppError()
            case .stopAnswers:
                stopAnswers()
            case .startRecording:
                do {
                    try startRecording()
                } catch {
                    note("recording failed to start: \(error.localizedDescription)")
                    stopRecorder()
                    endActivity()
                    stayAlive.stop()
                    flow = RecordingFlow()
                    throw error
                }
            case .upload:
                beginUpload()
            case .resendUpload:
                beginResend()
            case .discard:
                stopRecorder()
                try? FileManager.default.removeItem(at: recordingURL)
                pendingShot = nil
                note("recording discarded (\(reason))")
            case .showNothingHeard:
                note("nothing heard")
                lastOutcome = "Nothing heard"
                // A slip of the finger on Hold to talk ends the activity at once, without a "Nothing heard" card.
                if reason != "release too soon" { finalState = .init(phase: .nothingHeard, since: Date()) }
            case .showThinking:
                updateActivity(.thinking)
            case .playAnswers:
                playNext()
            case .showStillWaiting:
                if playing == nil { updateActivity(.stillWaiting) }
            case .showFailure:
                let why = failureReason ?? "Failed"
                note("failed: \(why)")
                lastOutcome = why
                finalState = .init(phase: .failed, since: Date(), reason: why)
            case .finish:
                endActivity()
                stayAlive.stop()
                note("finished")
            }
        }
    }

    // MARK: Recording

    private func startRecording() throws {
        stopReplay()
        turn += 1
        failureReason = nil
        // The Live Activity comes first: iOS stops a background recording that has none.
        endActivity()
        finalState = nil
        staleDate = nil
        do {
            activity = try Activity.request(
                attributes: VoiceActivityAttributes(sessionName: store.selected?.name ?? "Vox Link"),
                content: ActivityContent(state: .init(phase: .recording, since: Date()), staleDate: nil),
                pushType: nil)
        } catch {
            // Hold to talk is in the app, on screen: it records without one (Live Activities may be off).
            guard flow.holding else { throw error }
            note("no Live Activity for the hold: \(error.localizedDescription)")
        }

        // A press while waiting finds the playback session active with the keep-alive loop running; iOS then refuses to
        // switch it to recording from the background ('!int'). A press from rest works, so the session is first put back
        // to rest the same way.
        stayAlive.stop()
        try stayAlive.beginRecording()
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        let r = try AVAudioRecorder(url: recordingURL, settings: settings)
        r.isMeteringEnabled = true
        guard r.record() else { throw RecorderError(errorDescription: "the recorder refused to start") }
        recorder = r
        stayAlive.start()

        // A held recording ends only by the release or the time limit.
        detector = flow.holding
            ? SilenceDetector(speechLevel: speechLevel, quietSeconds: .infinity, noSpeechSeconds: .infinity)
            : SilenceDetector(speechLevel: speechLevel)
        loudest = -160
        quietest = 0
        recordingStarted = Date()
        lastMeter = recordingStarted
        // Common mode, so metering goes on while the log on screen is scrolled.
        let timer = Timer(timeInterval: 0.1, repeats: true) { _ in
            Task { @MainActor in VoiceSession.shared.meter() }
        }
        RunLoop.main.add(timer, forMode: .common)
        meterTimer = timer
        note("recording started (\(flow.holding ? "held" : "speech level \(Int(speechLevel)) dB"))")
    }

    private func meter() {
        guard let recorder else { return }
        guard recorder.isRecording else {
            // Stopped by something else (iOS reset its audio): keep what was said rather than wait forever.
            handle(.interrupted, reason: "recorder stopped")
            return
        }
        recorder.updateMeters()
        let level = recorder.averagePower(forChannel: 0)
        loudest = max(loudest, level)
        quietest = min(quietest, level)
        // The real time since the last tick, so slow ticks don't stretch the 2.5 s and 120 s limits.
        let now = Date()
        let elapsed = min(max(now.timeIntervalSince(lastMeter), 0), 1)
        lastMeter = now
        guard let end = detector.add(level: level, seconds: elapsed) else { return }
        let why: String
        switch end {
        case .silence: why = "silence"
        case .nothingHeard: why = "nothing heard"
        case .timeLimit: why = "time limit"
        }
        handle(.ended(end), reason: why)
    }

    private func stopRecorder() {
        meterTimer?.invalidate()
        meterTimer = nil
        guard let r = recorder else { return }
        r.stop()
        recorder = nil
        let seconds = Date().timeIntervalSince(recordingStarted)
        note(String(format: "recording stopped (%@) after %.1f s, loudest %.0f dB, quietest %.0f dB",
                    reason, seconds, loudest, quietest))
    }

    // MARK: Sending

    /// The recording ended: it goes into the outbox and up to the PC. The app stays alive until the question
    /// settles or the keep-alive limit runs out.
    private func beginUpload() {
        stopRecorder()
        stayAlive.endRecording()
        staleDate = Date().addingTimeInterval(RecordingFlow.keepAliveLimit)
        updateActivity(.sending)
        let mine = turn
        timers.append(Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(RecordingFlow.keepAliveLimit))
            guard !Task.isCancelled, self?.turn == mine else { return }
            self?.handle(.keepAliveExpired, reason: "keep-alive limit")
        })
        let intent = pendingShot
        pendingShot = nil
        let finished = documents.appendingPathComponent("finished-\(UUID().uuidString).wav")
        do {
            try FileManager.default.moveItem(at: recordingURL, to: finished)
        } catch {
            note("couldn't set the recording aside: \(error.localizedDescription)")
            failureReason = "Recording lost"
            handle(.uploadFailed, reason: "no recording")
            return
        }
        // The Talk action's screenshot first, then as many of the tray's as fit; the rest stay for the next message.
        let room = Screenshots.limit - (intent == nil ? 0 : 1)
        let shots = Screenshots.forMessage(intent: intent, tray: store.takeTray(max: room))
        let grace = BackgroundGrace(name: "upload")
        Task { @MainActor [weak self] in
            await self?.upload(recording: finished, shots: shots, turn: mine)
            grace.end()
        }
    }

    /// Recordings set aside for an upload that never reached the outbox (the app stopped in between).
    private func sweepFinished() {
        let files = (try? FileManager.default.contentsOfDirectory(at: documents, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.lastPathComponent.hasPrefix("finished-") {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// `recording` is the finished WAV, already moved off the recorder's path so a quick next press can't overwrite it.
    /// A newer press doesn't stop this one going up; only the following and the Live Activity belong to the newest.
    private func upload(recording: URL, shots: [Data], turn mine: Int) async {
        let target = await store.target()
        let item: PendingMessage
        do {
            item = try store.enqueue(recording: recording, screenshots: shots,
                                     to: target ?? PhoneSession(id: "", name: ""))
        } catch {
            note("outbox: couldn't keep the recording: \(error.localizedDescription)")
            try? FileManager.default.removeItem(at: recording)
            guard turn == mine else { return }
            failureReason = "Couldn't keep it"
            handle(.uploadFailed, reason: "outbox")
            return
        }
        guard target != nil else {
            store.needsSession(item.messageID)
            guard turn == mine else { return }
            failureReason = "Pick a session in the app"
            handle(.uploadFailed, reason: "no session")
            return
        }
        await send(item.messageID, turn: mine)
    }

    /// Send again, from the app, for a recording kept in the outbox. Only from rest.
    func sendAgain(_ messageID: String) {
        guard phase == .idle, let item = store.outbox.first(where: { $0.messageID == messageID }),
              !item.sessionID.isEmpty else { return }
        stopReplay()
        pendingResend = messageID
        handle(.resend, reason: "send again")
    }

    private var pendingResend: String?

    private func beginResend() {
        guard let id = pendingResend else {
            // The flow is already waiting; without this it would wait for nothing.
            handle(.uploadFailed, reason: "nothing to send")
            return
        }
        pendingResend = nil
        turn += 1
        let mine = turn
        failureReason = nil
        endActivity()
        finalState = nil
        staleDate = Date().addingTimeInterval(RecordingFlow.keepAliveLimit)
        let name = store.outbox.first { $0.messageID == id }?.sessionName ?? "Vox Link"
        activity = try? Activity.request(
            attributes: VoiceActivityAttributes(sessionName: name),
            content: ActivityContent(state: .init(phase: .sending, since: Date()), staleDate: staleDate),
            pushType: nil)
        stayAlive.endRecording()
        stayAlive.start()
        timers.append(Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(RecordingFlow.keepAliveLimit))
            guard !Task.isCancelled, self?.turn == mine else { return }
            self?.handle(.keepAliveExpired, reason: "keep-alive limit")
        })
        Task { @MainActor [weak self] in await self?.send(id, turn: mine) }
    }

    private func send(_ messageID: String, turn mine: Int) async {
        let shots = store.outbox.first { $0.messageID == messageID }?.screenshots ?? 0
        note("upload \(messageID.prefix(8)): \(shots) screenshot(s)")
        let result = await store.send(messageID)
        guard turn == mine else {
            note("upload \(messageID.prefix(8)) done after a newer press; not followed here")
            return
        }
        switch result {
        case .success(let message):
            note("upload \(messageID.prefix(8)): \(message.stateText), question \(message.questionID)")
            queue = AnswerQueue(messageID: message.messageID)
            handle(.uploaded, reason: "uploaded")
            startStillWaitingTimer(turn: mine)
            follow(sessionID: message.sessionID, turn: mine)
            consider(message)
        case .failure(let e):
            note("upload \(messageID.prefix(8)) failed: \(e.short)")
            failureReason = e.short
            handle(.uploadFailed, reason: "upload failed")
        }
    }

    // MARK: Following the question

    private func startStillWaitingTimer(turn mine: Int) {
        timers.append(Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(RecordingFlow.stillWaitingAfter))
            guard !Task.isCancelled, let self, self.turn == mine, (self.queue?.seen ?? 0) == 0 else { return }
            self.handle(.stillWaiting, reason: "still waiting")
        })
    }

    /// Held reads of the session's conversation, for as long as this question is followed.
    private func follow(sessionID: String, turn mine: Int) {
        following?.cancel()
        following = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.turn == mine else { return }
                switch await self.store.readConversation(sessionID, wait: PhoneAPI.holdSeconds) {
                case .success(let c):
                    guard !Task.isCancelled, self.turn == mine, let id = self.queue?.messageID else { return }
                    if let m = c.message(id) {
                        self.consider(m)
                    } else {
                        try? await Task.sleep(for: .seconds(1))
                    }
                case .failure(let e):
                    self.note("conversation read failed: \(e.short)")
                    try? await Task.sleep(for: .seconds(3))
                }
            }
        }
    }

    /// The newest copy of the followed message: new answers play, a settled question ends the wait.
    private func consider(_ message: PhoneMessage) {
        guard var q = queue, message.messageID == q.messageID else { return }
        let fresh = q.update(message)
        queue = q
        if fresh {
            note("answers to \(message.questionID): \(message.answers.count)")
            handle(.answerArrived, reason: "answer")
        } else {
            settleIfDone()
        }
    }

    private func settleIfDone() {
        guard let q = queue, q.isDone, playing == nil else { return }
        if let failure = q.failure {
            failureReason = PhoneMessage.failureLabel(failure)
            handle(.settled(failed: true), reason: "failed \(failure)")
        } else {
            lastOutcome = "Answered"
            handle(.settled(failed: false), reason: "answered")
        }
    }

    // MARK: Playing answers

    private func playNext() {
        guard playing == nil, var q = queue, let n = q.next() else { return }
        queue = q
        playing = n
        let id = q.messageID
        let mine = turn
        Task { @MainActor [weak self] in
            guard let self else { return }
            var result = await self.store.answerAudio(messageID: id, n: n)
            // A brief drop or a busy voice worker gets one more try.
            if case .failure(let e) = result, e.worthOneMoreTry {
                guard self.turn == mine, self.playing == n else { return }
                try? await Task.sleep(for: .seconds(3))
                guard self.turn == mine, self.playing == n else { return }
                result = await self.store.answerAudio(messageID: id, n: n)
            }
            guard self.turn == mine, self.playing == n, self.queue?.messageID == id else { return }
            switch result {
            case .success(let data):
                self.play(data, n: n, messageID: id)
            case .failure(let e):
                self.note("answer \(n) audio failed: \(e.short)")
                self.answerEnded(n, messageID: id, heard: false)
            }
        }
    }

    private func play(_ data: Data, n: Int, messageID: String) {
        do {
            let p = try AVAudioPlayer(data: data)
            stayAlive.beginAnswer()
            // The player says when it is done; a call pausing it is handled by `answerCutOff`.
            let delegate = AnswerPlayerDelegate { [weak self, weak p] finished in
                guard let self, let p, self.answerPlayer === p else { return }
                self.answerEnded(n, messageID: messageID, heard: finished)
            }
            p.delegate = delegate
            answerDelegate = delegate
            p.prepareToPlay()
            answerPlayer = p
            guard p.play() else {
                note("answer \(n) wouldn't start")
                answerEnded(n, messageID: messageID, heard: false)
                return
            }
            updateActivity(.answering)
            note(String(format: "answer %d playing, %.1f s", n, p.duration))
        } catch {
            note("answer \(n) unplayable: \(error.localizedDescription)")
            answerEnded(n, messageID: messageID, heard: false)
        }
    }

    // MARK: Play again

    /// The answer being played again from the conversation ("<message id>#<n>"), or being fetched for that.
    @Published private(set) var replaying: String?
    private var replayPlayer: AVAudioPlayer?
    private var replayDelegate: AnswerPlayerDelegate?

    /// Play again, from the conversation: the PC speaks the answer once more. Only at rest; a press or a hold
    /// stops it. Returns a problem to show, or nil.
    func playAgain(messageID: String, n: Int) async -> String? {
        guard phase == .idle else { return "Busy with a question." }
        guard !Dictation.shared.isActive else { return "Busy with a spoken answer." }
        stopReplay()
        let key = "\(messageID)#\(n)"
        replaying = key
        let result = await store.answerAudio(messageID: messageID, n: n)
        guard replaying == key, phase == .idle, !Dictation.shared.isActive else {
            if replaying == key { replaying = nil }
            return nil
        }
        switch result {
        case .failure(let e):
            replaying = nil
            note("play again \(n) failed: \(e.short)")
            return e.localizedDescription
        case .success(let data):
            do {
                let p = try AVAudioPlayer(data: data)
                stayAlive.beginAnswer()
                let delegate = AnswerPlayerDelegate { [weak self, weak p] finished in
                    guard let self, let p, self.replayPlayer === p else { return }
                    self.stopReplay()
                    if finished { Task { await self.store.markHeard(messageID: messageID, n: n) } }
                }
                p.delegate = delegate
                replayDelegate = delegate
                replayPlayer = p
                guard p.play() else {
                    stopReplay()
                    return "The answer wouldn't play."
                }
                note(String(format: "play again %d, %.1f s", n, p.duration))
                return nil
            } catch {
                stopReplay()
                return "The answer couldn't be played."
            }
        }
    }

    func stopReplay() {
        replaying = nil
        replayDelegate = nil
        guard let p = replayPlayer else { return }
        replayPlayer = nil
        p.stop()
        // At rest nothing else uses the audio session: hand the sound back to other apps.
        if phase == .idle { stayAlive.stop() }
    }

    /// A call began while an answer played: iOS paused it. The answer goes back to the front of the queue, unheard,
    /// and plays again from the start when the call ends.
    private func answerCutOff() {
        guard let n = playing, var q = queue else { return }
        note("answer \(n) cut off by an interruption")
        answerPlayer?.stop()
        answerPlayer = nil
        answerDelegate = nil
        stayAlive.endAnswer()
        playing = nil
        q.putBack(n)
        queue = q
        updateActivity(.thinking)
    }

    /// The call ended: what was waiting plays now.
    private func interruptionEnded() {
        guard phase == .waiting, playing == nil, let q = queue, !q.waiting.isEmpty else { return }
        playNext()
    }

    private func answerEnded(_ n: Int, messageID: String, heard: Bool) {
        guard playing == n else { return }
        playing = nil
        answerDelegate = nil
        if answerPlayer != nil {
            answerPlayer = nil
            stayAlive.endAnswer()
        }
        if heard { Task { await store.markHeard(messageID: messageID, n: n) } }
        if let q = queue, !q.waiting.isEmpty {
            playNext()
        } else {
            updateActivity(.thinking)
            settleIfDone()
        }
    }

    private func stopAnswers() {
        following?.cancel()
        following = nil
        timers.forEach { $0.cancel() }
        timers = []
        answerDelegate = nil
        if answerPlayer != nil {
            answerPlayer?.stop()
            answerPlayer = nil
            stayAlive.endAnswer()
        }
        playing = nil
        queue = nil
    }

    // MARK: Live Activity

    private func updateActivity(_ phase: VoiceActivityAttributes.Phase) {
        guard let activity else { return }
        let content = ActivityContent(state: VoiceActivityAttributes.ContentState(phase: phase, since: Date()),
                                      staleDate: staleDate)
        Task { await activity.update(content) }
    }

    private func endActivity() {
        guard let a = activity else { return }
        activity = nil
        // The keep-alive stops right after this, so ask for a little time or iOS may suspend the app
        // before the end reaches the Lock Screen.
        let grace = BackgroundGrace(name: "end live activity")
        let final = finalState
        finalState = nil
        Task { @MainActor in
            if let final {
                // "Nothing heard" stays on screen for a moment; a failure longer, so it can be read.
                let seconds: TimeInterval = final.phase == .failed ? 30 : 5
                await a.end(ActivityContent(state: final, staleDate: nil),
                            dismissalPolicy: .after(Date().addingTimeInterval(seconds)))
            } else {
                await a.end(nil, dismissalPolicy: .immediate)
            }
            grace.end()
        }
    }

    // MARK: Screenshot, log

    private func keepScreenshot(_ data: Data) {
        try? data.write(to: screenshotURL, options: .atomic)
        let image = UIImage(data: data)
        screenshot = image
        if let cg = image?.cgImage {
            note("screenshot \(cg.width) x \(cg.height) px")
        } else {
            note("screenshot unreadable (\(data.count) bytes)")
        }
    }

    /// Adds a line to the log, with whether the app is on screen.
    private func note(_ text: String) {
        let where_ = UIApplication.shared.applicationState == .active ? "screen" : "background"
        log.add("[\(where_)] \(text)")
        logLines = log.lines
    }
}
