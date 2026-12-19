import AVFoundation
import Speech

/// Hold-to-speak for an answer, recognized on the phone itself (no server, no cost). One at a time for the whole app:
/// `owner` says which card is listening. The words go into that card's text field; the "Spoken answers" setting decides
/// whether they are sent at once or wait for Send.
///
/// Every start gets a new generation number. Anything that finishes late (permission prompts, the recognizer's last
/// result, the stop timeout) checks its generation and does nothing if a newer start or a stop came since.
@MainActor
final class Dictation: ObservableObject {
    static let shared = Dictation()

    @Published private(set) var owner: String?
    @Published private(set) var listening = false
    @Published private(set) var text = ""
    @Published private(set) var problem: String?

    /// True from the press until the audio is put away, including while permissions are asked.
    var isActive: Bool { owner != nil }

    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var generation = 0
    private var finished: CheckedContinuation<String, Never>?
    private var stopTimer: Task<Void, Never>?
    private var audioOn = false
    private var lastOwner: String?

    /// The finger went down on `owner`'s microphone.
    func start(owner id: String) async {
        cancel()
        // A Play again would speak into the microphone, and its end would close the audio session under this one.
        VoiceSession.shared.stopReplay()
        generation += 1
        let mine = generation
        owner = id
        problem = nil
        text = ""

        guard await Self.allowed() else {
            if mine == generation { problem = "Allow Speech Recognition and the microphone for Vox Link in Settings." }
            if mine == generation { owner = nil }
            return
        }
        // The finger may have come up, or Talk been pressed, while iOS asked.
        guard mine == generation, owner == id else { return }
        guard VoiceSession.shared.phase == .idle else {
            problem = "Talk is busy; try again when it's done."
            owner = nil
            return
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")), recognizer.isAvailable,
              recognizer.supportsOnDeviceRecognition else {
            problem = "Speech recognition on this phone isn't available right now. Use the keyboard's microphone."
            owner = nil
            return
        }
        do {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playAndRecord, mode: .measurement, options: [.mixWithOthers, .defaultToSpeaker])
            try audio.setActive(true)
            audioOn = true

            let req = SFSpeechAudioBufferRecognitionRequest()
            req.requiresOnDeviceRecognition = true
            req.shouldReportPartialResults = true
            request = req

            let input = engine.inputNode
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in
                req.append(buffer)
            }
            engine.prepare()
            try engine.start()
            listening = true

            task = recognizer.recognitionTask(with: req) { [weak self] result, error in
                let words = result?.bestTranscription.formattedString
                let done = (result?.isFinal ?? false) || error != nil
                Task { @MainActor in
                    guard let self, self.generation == mine else { return }
                    if let words { self.text = words }
                    if done { self.finish() }
                }
            }
        } catch {
            problem = "Couldn't start listening: \(error.localizedDescription)"
            teardown()
        }
    }

    /// The finger came up (or the press was cancelled). Returns what was heard, waiting up to 2 s for the last words;
    /// "" if `owner` isn't the one listening.
    func stop(owner id: String) async -> String {
        // The recognizer may have ended by itself (an error, or its time limit) while the finger was still down.
        guard owner == id else { return lastOwner == id ? text.trimmingCharacters(in: .whitespacesAndNewlines) : "" }
        guard listening else {
            // Still asking for permission or starting: drop it; start() sees the new generation and backs out.
            generation += 1
            teardown()
            return ""
        }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        let mine = generation
        let words = await withCheckedContinuation { (c: CheckedContinuation<String, Never>) in
            finished = c
            stopTimer = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self, self.generation == mine else { return }
                self.finish()
            }
        }
        return words.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Ends whatever is under way and gives nothing back (Talk was pressed, or the card went away).
    func cancel() {
        generation += 1
        if let c = finished {
            finished = nil
            c.resume(returning: "")
        }
        teardown()
        lastOwner = nil
        text = ""
    }

    /// The card is leaving the screen: only its own dictation is ended.
    func cancel(owner id: String) {
        if owner == id { cancel() }
    }

    private func finish() {
        stopTimer?.cancel()
        stopTimer = nil
        if let c = finished {
            finished = nil
            c.resume(returning: text)
        }
        teardown()
    }

    private func teardown() {
        stopTimer?.cancel()
        stopTimer = nil
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        task?.cancel()
        task = nil
        request?.endAudio()
        request = nil
        listening = false
        lastOwner = owner
        owner = nil
        // Leave the audio session alone if Talk has taken it over meanwhile.
        if audioOn {
            audioOn = false
            if VoiceSession.shared.phase == .idle {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
    }

    private static func allowed() async -> Bool {
        let speech: Bool = await withCheckedContinuation { c in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
        }
        guard speech else { return false }
        return await AVAudioApplication.requestRecordPermission()
    }
}
