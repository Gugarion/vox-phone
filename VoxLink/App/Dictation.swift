import AVFoundation
import Speech

/// Hold-to-speak for an answer, recognized on the phone itself (no server, no cost). The words go into the text field;
/// the "Spoken answers" setting decides whether they are sent at once or wait for Send.
@MainActor
final class Dictation: ObservableObject {
    @Published private(set) var listening = false
    @Published private(set) var text = ""
    @Published private(set) var problem: String?

    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var finished: CheckedContinuation<String, Never>?

    func start() async {
        guard !listening else { return }
        problem = nil
        text = ""
        guard await Self.allowed() else {
            problem = "Allow Speech Recognition and the microphone for Vox Link in Settings."
            return
        }
        guard VoiceSession.shared.phase == .idle else {
            problem = "Talk is busy; try again when it's done."
            return
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")), recognizer.isAvailable,
              recognizer.supportsOnDeviceRecognition else {
            problem = "Speech recognition on this phone isn't available right now. Use the keyboard's microphone."
            return
        }
        do {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playAndRecord, mode: .measurement, options: [.mixWithOthers, .defaultToSpeaker])
            try audio.setActive(true)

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
                    guard let self else { return }
                    if let words { self.text = words }
                    if done { self.finish() }
                }
            }
        } catch {
            problem = "Couldn't start listening: \(error.localizedDescription)"
            teardown()
        }
    }

    /// Stops listening and returns what was heard (waits briefly for the last words).
    func stop() async -> String {
        guard listening else { return text }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        let words = await withCheckedContinuation { (c: CheckedContinuation<String, Never>) in
            finished = c
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                self.finish()
            }
        }
        return words.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func finish() {
        if let c = finished {
            finished = nil
            c.resume(returning: text)
        }
        if listening { teardown() }
    }

    private func teardown() {
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        task?.cancel()
        task = nil
        request = nil
        listening = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private static func allowed() async -> Bool {
        let speech: Bool = await withCheckedContinuation { c in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
        }
        guard speech else { return false }
        return await AVAudioApplication.requestRecordPermission()
    }
}
