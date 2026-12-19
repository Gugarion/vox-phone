import AVFoundation
import Foundation

/// Keeps the app running while it waits, by looping silence through the background audio mode, and owns the
/// audio session's category. While waiting it always mixes with other apps, so Safari keeps its sound. It never
/// uses a setting that interrupts other apps: iOS refuses that from the background and the keep-alive dies.
@MainActor
final class StayAlive {
    private enum Mode { case recording, waiting, answering }

    /// Called when an interruption (a phone call) begins.
    var onInterruption: () -> Void = {}
    /// Called when it ended, after the keep-alive has resumed.
    var onInterruptionEnded: () -> Void = {}
    /// The switch "Lower the game's sound".
    var lowerOthers: () -> Bool = { true }
    var log: (String) -> Void = { _ in }

    private var mode: Mode = .waiting
    private var player: AVAudioPlayer?
    private var running = false
    private var observers: [NSObjectProtocol] = []
    private var session: AVAudioSession { .sharedInstance() }

    init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil,
                                            queue: .main) { note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let began = raw.flatMap(AVAudioSession.InterruptionType.init(rawValue:)) == .began
            Task { @MainActor [weak self] in self?.interruption(began: began) }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil,
                                            queue: .main) { _ in
            Task { @MainActor [weak self] in self?.servicesReset() }
        })
    }

    /// Starts the silent loop, if it isn't running.
    func start() {
        running = true
        guard player == nil else {
            if player?.isPlaying == false { player?.play() }
            return
        }
        do {
            let p = try AVAudioPlayer(data: SilentWAV.oneSecond())
            p.numberOfLoops = -1
            p.prepareToPlay()
            p.play()
            player = p
            log("keep-alive started")
        } catch {
            log("audio error, keep-alive: \(error.localizedDescription)")
        }
    }

    func stop() {
        running = false
        player?.stop()
        player = nil
        mode = .waiting
        do {
            try session.setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            log("audio error, deactivate: \(error.localizedDescription)")
        }
        log("keep-alive stopped")
    }

    /// iOS refuses to start a ducking session from the background (OSStatus '!int', "cannot interrupt others"), so
    /// the session always starts mixed with the game, and lowering the game is tried afterwards. If iOS refuses that,
    /// the recording goes on at the game's normal volume.
    func beginRecording() throws {
        mode = .recording
        let extra: AVAudioSession.CategoryOptions = [.defaultToSpeaker, .allowBluetoothA2DP]
        try session.setCategory(.playAndRecord, mode: .default, options: extra.union(.mixWithOthers))
        try session.setActive(true)
        if wantsDucking { tryDucking(.playAndRecord, extra: extra) }
    }

    func endRecording() { mode = .waiting; usePlayback(restoringOthers: true) }
    func beginAnswer() { mode = .answering; usePlayback() }
    func endAnswer() { mode = .waiting; usePlayback(restoringOthers: true) }

    private var wantsDucking: Bool { mode != .waiting && lowerOthers() }

    private func tryDucking(_ category: AVAudioSession.Category, extra: AVAudioSession.CategoryOptions = []) {
        do {
            try session.setCategory(category, mode: .default, options: extra.union([.mixWithOthers, .duckOthers]))
            try session.setActive(true)
        } catch {
            log("couldn't lower the game's sound: \(error.localizedDescription)")
            try? session.setCategory(category, mode: .default, options: extra.union(.mixWithOthers))
        }
    }

    /// Waiting and answering use playback, so Safari gets its normal sound back. On failure the old category stays.
    /// `restoringOthers`: other apps get their volume back only when a ducking session is deactivated, so the
    /// loop pauses for a moment while the session goes off and on again.
    private func usePlayback(restoringOthers: Bool = false) {
        if restoringOthers {
            player?.pause()
            do {
                try session.setActive(false, options: .notifyOthersOnDeactivation)
            } catch {
                log("audio error, deactivate to restore the game's sound: \(error.localizedDescription)")
            }
        }
        do {
            try session.setCategory(.playback, mode: .default, options: .mixWithOthers)
            try session.setActive(true)
        } catch {
            log("audio error, playback category: \(error.localizedDescription)")
        }
        if wantsDucking { tryDucking(.playback) }
        if restoringOthers, running { player?.play() }
    }

    private func interruption(began: Bool) {
        if began {
            log("interruption began")
            onInterruption()
        } else {
            log("interruption ended")
            guard running else { return }
            do { try session.setActive(true) } catch { log("audio error, reactivate: \(error.localizedDescription)") }
            player?.play()
            onInterruptionEnded()
        }
    }

    /// iOS reset its audio services: the old player is gone.
    private func servicesReset() {
        log("audio services reset")
        player = nil
        guard running else { return }
        if mode == .recording { mode = .waiting }
        usePlayback()
        start()
    }
}
