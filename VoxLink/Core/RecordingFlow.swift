import Foundation

enum FlowPhase: Equatable { case idle, recording, waiting }

enum FlowEvent: Equatable {
    case press(micAllowed: Bool), ended(SilenceDetector.End), cancel, interrupted, allPlayed, keepAliveExpired
}

enum FlowAction: Equatable {
    case askToOpenApp, dropPlaybacks, startRecording, keepAndSchedule, discard, showNothingHeard, finish
}

/// What each press or event does. An event that doesn't fit the phase does nothing, so a late
/// "silence" after a second press, or a press while nothing is listening, can't start a second recording.
struct RecordingFlow {
    private(set) var phase: FlowPhase = .idle

    mutating func handle(_ event: FlowEvent) -> [FlowAction] {
        switch (phase, event) {
        case (.idle, .press(micAllowed: true)):
            phase = .recording
            return [.startRecording]
        case (.idle, .press(micAllowed: false)):
            return [.askToOpenApp]

        case (.recording, .press), (.recording, .ended(.silence)), (.recording, .ended(.timeLimit)),
             (.recording, .interrupted):
            phase = .waiting
            return [.keepAndSchedule]
        case (.recording, .ended(.nothingHeard)):
            phase = .idle
            return [.discard, .showNothingHeard, .finish]
        case (.recording, .cancel):
            phase = .idle
            return [.discard, .finish]

        case (.waiting, .press(micAllowed: true)):
            phase = .recording
            return [.dropPlaybacks, .startRecording]
        case (.waiting, .cancel), (.waiting, .allPlayed), (.waiting, .keepAliveExpired):
            phase = .idle
            return [.dropPlaybacks, .finish]

        default:
            return []
        }
    }
}
