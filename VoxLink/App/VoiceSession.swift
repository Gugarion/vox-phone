import ActivityKit
import AVFoundation
import UIKit
import UserNotifications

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
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            Task { @MainActor in self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// Carries out what `RecordingFlow` decides: the recorder, the playbacks that stand in for answers, and the
/// Live Activity. Everything worth knowing goes to the test log.
@MainActor
final class VoiceSession: ObservableObject {
    static let shared = VoiceSession()

    @Published private(set) var phase: FlowPhase = .idle
    @Published private(set) var screenshot: UIImage?
    @Published private(set) var logLines: [String] = []

    let logFile: URL
    private let log: TestLog
    private let stayAlive = StayAlive()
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

    private var activity: Activity<VoiceActivityAttributes>?
    private var finalState: VoiceActivityAttributes.ContentState?
    private var staleDate: Date?

    private var playbacks: [Task<Void, Never>] = []
    private var keepAlive: Task<Void, Never>?
    private var answerPlayer: AVAudioPlayer?
    private var answering: Int?

    private let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    private var recordingURL: URL { documents.appendingPathComponent("recording.wav") }
    private var screenshotURL: URL { documents.appendingPathComponent("screenshot") }
    private static let notificationIDs = TestPlan.delays.indices.map { "playback-\($0 + 1)" }

    // Settings from the test screen.
    static let speechLevelKey = "speechLevel", lowerGameSoundKey = "lowerGameSound", pcAddressKey = "pcAddress"
    private var speechLevel: Float {
        Float(UserDefaults.standard.object(forKey: Self.speechLevelKey) as? Double ?? -40)
    }

    private init() {
        logFile = documents.appendingPathComponent("vox-link-log.txt")
        log = TestLog(file: logFile)
        if let data = try? Data(contentsOf: screenshotURL) { screenshot = UIImage(data: data) }
        stayAlive.log = { [weak self] in self?.note($0) }
        stayAlive.lowerOthers = { UserDefaults.standard.object(forKey: VoiceSession.lowerGameSoundKey) as? Bool ?? true }
        stayAlive.onInterruption = { [weak self] in self?.handle(.interrupted, reason: "interruption") }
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
        if actions.contains(.startRecording), let data { keepScreenshot(data) }
        try apply(actions)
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
            case .dropPlaybacks:
                dropPlaybacks()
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
            case .keepAndSchedule:
                keepAndSchedule()
            case .discard:
                stopRecorder()
                try? FileManager.default.removeItem(at: recordingURL)
                note("recording discarded (\(reason))")
            case .showNothingHeard:
                note("nothing heard")
                finalState = .init(phase: .nothingHeard, since: Date())
            case .finish:
                endActivity()
                stayAlive.stop()
                note("finished")
            }
        }
    }

    // MARK: Recording

    private func startRecording() throws {
        // The Live Activity comes first: iOS stops a background recording that has none.
        endActivity()
        finalState = nil
        staleDate = nil
        activity = try Activity.request(
            attributes: VoiceActivityAttributes(sessionName: "Test session"),
            content: ActivityContent(state: .init(phase: .recording, since: Date()), staleDate: nil),
            pushType: nil)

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

        detector = SilenceDetector(speechLevel: speechLevel)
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
        note("recording started (speech level \(Int(speechLevel)) dB)")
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

    // MARK: Waiting and playing

    private func keepAndSchedule() {
        stopRecorder()
        stayAlive.endRecording()
        let stopped = Date()
        staleDate = stopped.addingTimeInterval(TestPlan.keepAliveLimit)
        updateActivity(.thinking)

        let center = UNUserNotificationCenter.current()
        for (index, delay) in TestPlan.delays.enumerated() {
            let number = index + 1
            let content = UNMutableNotificationContent()
            content.title = "Vox Link"
            content.body = "Playback \(number) should have played"
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: delay + 10, repeats: false)
            center.add(UNNotificationRequest(identifier: Self.notificationIDs[index], content: content, trigger: trigger))

            playbacks.append(Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                self?.play(number, due: stopped.addingTimeInterval(delay))
            })
        }
        keepAlive = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(TestPlan.keepAliveLimit))
            guard !Task.isCancelled else { return }
            self?.handle(.keepAliveExpired, reason: "keep-alive limit")
        }
        note("waiting: \(TestPlan.delays.count) playbacks scheduled")
        checkPC()
    }

    private func play(_ number: Int, due: Date) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Self.notificationIDs[number - 1]])
        let late = Date().timeIntervalSince(due)
        answerPlayer?.stop()
        answering = number
        stayAlive.beginAnswer()
        updateActivity(.answering)
        do {
            let p = try AVAudioPlayer(contentsOf: recordingURL)
            p.prepareToPlay()
            p.play()
            answerPlayer = p
            note(String(format: "playback %d started, %.1f s late", number, late))
            let length = p.duration
            playbacks.append(Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(length + 0.3))
                guard !Task.isCancelled else { return }
                self?.answerEnded(number)
            })
        } catch {
            note("audio error, playback \(number): \(error.localizedDescription)")
            answerEnded(number)
        }
    }

    /// A long recording can still be playing when the next one is due; only the one playing now counts.
    private func answerEnded(_ number: Int) {
        guard answering == number else { return }
        answering = nil
        answerPlayer = nil
        stayAlive.endAnswer()
        if number == TestPlan.delays.count {
            handle(.allPlayed, reason: "all played")
        } else {
            updateActivity(.thinking)
        }
    }

    private func dropPlaybacks() {
        playbacks.forEach { $0.cancel() }
        playbacks = []
        keepAlive?.cancel()
        keepAlive = nil
        answerPlayer?.stop()
        answerPlayer = nil
        answering = nil
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: Self.notificationIDs)
        note("playbacks dropped")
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
                // "Nothing heard" stays on screen for a moment.
                await a.end(ActivityContent(state: final, staleDate: nil),
                            dismissalPolicy: .after(Date().addingTimeInterval(5)))
            } else {
                await a.end(nil, dismissalPolicy: .immediate)
            }
            grace.end()
        }
    }

    // MARK: Screenshot, PC check, log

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

    /// Asks the address saved on the phone, to see whether the PC can be reached from the background.
    private func checkPC() {
        let address = (UserDefaults.standard.string(forKey: Self.pcAddressKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { return }
        guard let url = URL(string: address) else {
            note("PC check: not an address")
            return
        }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        Task { @MainActor [weak self] in
            do {
                let (_, response) = try await URLSession.shared.data(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                self?.note("PC check: \(code)")
            } catch {
                self?.note("PC check: \(error.localizedDescription)")
            }
        }
    }

    /// Adds a line to the log, with whether the app is on screen.
    private func note(_ text: String) {
        let where_ = UIApplication.shared.applicationState == .active ? "screen" : "background"
        log.add("[\(where_)] \(text)")
        logLines = log.lines
    }
}
