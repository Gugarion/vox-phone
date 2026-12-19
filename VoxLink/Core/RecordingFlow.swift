import Foundation

enum FlowPhase: Equatable { case idle, recording, waiting }

enum FlowEvent: Equatable {
    case press(micAllowed: Bool), ended(SilenceDetector.End), cancel, interrupted, allPlayed, keepAliveExpired
}

enum FlowAction: Equatable {
    case askToOpenApp, dropPlaybacks, startRecording, keepAndSchedule, discard, showNothingHeard, finish
}

/// What each press or event does. An event that doesn't fit the phase does nothing, so a late
/// "silence" after a second press can't start a second recording. A press that comes just after the
/// recording ended by itself is taken as the same "stop" racing the silence, and ignored too.
struct RecordingFlow {
    /// A press this soon after a recording ended by itself is ignored.
    static let pressGrace: TimeInterval = 1

    private(set) var phase: FlowPhase = .idle
    private var endedByItselfAt: Date?

    mutating func handle(_ event: FlowEvent, at now: Date = Date()) -> [FlowAction] {
        if case .press = event, let ended = endedByItselfAt, now.timeIntervalSince(ended) < Self.pressGrace {
            return []
        }
        switch (phase, event) {
        case (.idle, .press(micAllowed: true)):
            phase = .recording
            return [.startRecording]
        case (.idle, .press(micAllowed: false)):
            return [.askToOpenApp]

        case (.recording, .ended(.silence)), (.recording, .ended(.timeLimit)):
            endedByItselfAt = now
            phase = .waiting
            return [.keepAndSchedule]
        case (.recording, .press), (.recording, .interrupted):
            phase = .waiting
            return [.keepAndSchedule]
        case (.recording, .ended(.nothingHeard)):
            endedByItselfAt = now
            phase = .idle
            return [.discard, .showNothingHeard, .finish]
        case (.recording, .cancel):
            phase = .idle
            return [.discard, .finish]

        case (.waiting, .press(micAllowed: true)):
            phase = .recording
            return [.dropPlaybacks, .startRecording]
        case (.waiting, .press(micAllowed: false)):
            return [.askToOpenApp]
        case (.waiting, .cancel), (.waiting, .allPlayed), (.waiting, .keepAliveExpired):
            phase = .idle
            return [.dropPlaybacks, .finish]

        default:
            return []
        }
    }
}
