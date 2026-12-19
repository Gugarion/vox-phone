import Foundation

enum FlowPhase: Equatable { case idle, recording, waiting }

enum FlowEvent: Equatable {
    case press(micAllowed: Bool), ended(SilenceDetector.End), cancel, interrupted
    /// The PC has the recording (202 or 200).
    case uploaded
    /// The upload failed; the recording stays in the outbox.
    case uploadFailed
    /// One or more new answers are ready to play.
    case answerArrived
    /// Three minutes and still no answer.
    case stillWaiting
    /// The question is settled and every answer has played. `failed`: it ended without an answer.
    case settled(failed: Bool)
    case keepAliveExpired
    /// Send again, from the app: a recording kept in the outbox goes up once more with its own message ID.
    case resend
    /// Hold to talk, in the app: the finger went down. The recording runs until it comes up; silence doesn't end it.
    case hold(micAllowed: Bool)
    /// The finger came up after holding this long.
    case release(heldFor: TimeInterval)
}

enum FlowAction: Equatable {
    case askToOpenApp, startRecording, upload, resendUpload, discard, showNothingHeard, finish
    /// Stop following the question and stop any answer playing. The question goes on on the PC.
    case stopAnswers
    case showThinking, playAnswers, showStillWaiting, showFailure
}

/// What each press or event does. An event that doesn't fit the phase does nothing, so a late
/// "silence" after a second press can't start a second recording. A press that comes just after the
/// recording ended by itself is taken as the same "stop" racing the silence, and ignored too.
struct RecordingFlow {
    /// A press this soon after a recording ended by itself is ignored.
    static let pressGrace: TimeInterval = 1
    /// "Still waiting" after this long without an answer.
    static let stillWaitingAfter: TimeInterval = 3 * 60
    /// The app stops keeping itself running this long after a recording ended.
    static let keepAliveLimit: TimeInterval = 15 * 60
    /// A hold shorter than this is a slip of the finger: nothing heard, nothing sent.
    static let minimumHold: TimeInterval = 0.6

    private(set) var phase: FlowPhase = .idle
    /// The recording was started by Hold to talk: only the release, the time limit or a press ends it.
    private(set) var holding = false
    private var endedByItselfAt: Date?

    mutating func handle(_ event: FlowEvent, at now: Date = Date()) -> [FlowAction] {
        if case .press = event, let ended = endedByItselfAt, now.timeIntervalSince(ended) < Self.pressGrace {
            return []
        }
        defer { if phase != .recording { holding = false } }
        switch (phase, event) {
        // Hold to talk.
        case (.idle, .hold(micAllowed: true)):
            phase = .recording
            holding = true
            return [.startRecording]
        case (.waiting, .hold(micAllowed: true)):
            phase = .recording
            holding = true
            return [.stopAnswers, .startRecording]
        case (.idle, .hold(micAllowed: false)), (.waiting, .hold(micAllowed: false)):
            return [.askToOpenApp]
        // A hold during a recording the Talk action started takes it over: letting go sends it.
        case (.recording, .hold):
            holding = true
            return []
        case (.recording, .release(let heldFor)) where holding:
            if heldFor < Self.minimumHold {
                phase = .idle
                return [.discard, .showNothingHeard, .finish]
            }
            phase = .waiting
            return [.upload]
        // Silence doesn't end a held recording.
        case (.recording, .ended(.silence)) where holding, (.recording, .ended(.nothingHeard)) where holding:
            return []

        case (.idle, .press(micAllowed: true)):
            phase = .recording
            return [.startRecording]
        case (.idle, .press(micAllowed: false)):
            return [.askToOpenApp]
        // Send again only from rest: while recording or waiting the button is off.
        case (.idle, .resend):
            phase = .waiting
            return [.resendUpload]

        case (.recording, .ended(.silence)), (.recording, .ended(.timeLimit)):
            endedByItselfAt = now
            phase = .waiting
            return [.upload]
        case (.recording, .press), (.recording, .interrupted):
            phase = .waiting
            return [.upload]
        case (.recording, .ended(.nothingHeard)):
            endedByItselfAt = now
            phase = .idle
            return [.discard, .showNothingHeard, .finish]
        case (.recording, .cancel):
            phase = .idle
            return [.discard, .finish]

        // A press while waiting starts the next question at once, even over an answer that is playing.
        case (.waiting, .press(micAllowed: true)):
            phase = .recording
            return [.stopAnswers, .startRecording]
        case (.waiting, .press(micAllowed: false)):
            return [.askToOpenApp]
        case (.waiting, .uploaded):
            return [.showThinking]
        case (.waiting, .uploadFailed):
            phase = .idle
            return [.stopAnswers, .showFailure, .finish]
        case (.waiting, .answerArrived):
            return [.playAnswers]
        case (.waiting, .stillWaiting):
            return [.showStillWaiting]
        case (.waiting, .settled(failed: false)):
            phase = .idle
            return [.stopAnswers, .finish]
        case (.waiting, .settled(failed: true)):
            phase = .idle
            return [.stopAnswers, .showFailure, .finish]
        case (.waiting, .cancel), (.waiting, .keepAliveExpired):
            phase = .idle
            return [.stopAnswers, .finish]

        default:
            return []
        }
    }
}
