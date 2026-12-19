import Foundation

/// Decides when a recording ends by itself, from the microphone level fed in small steps.
struct SilenceDetector {
    enum End: Equatable { case silence, nothingHeard, timeLimit }

    let speechLevel: Float
    let quietSeconds: TimeInterval
    let noSpeechSeconds: TimeInterval
    let maxSeconds: TimeInterval

    private var total: TimeInterval = 0
    private var quiet: TimeInterval = 0
    private var heardSpeech = false
    private var ended: End?

    /// Sums of 0.1 s steps drift a little below the true value; this keeps 25 steps equal to 2.5 s.
    private static let slack: TimeInterval = 1e-6

    init(speechLevel: Float = -40, quietSeconds: TimeInterval = 2.5,
         noSpeechSeconds: TimeInterval = 8, maxSeconds: TimeInterval = 120) {
        self.speechLevel = speechLevel
        self.quietSeconds = quietSeconds
        self.noSpeechSeconds = noSpeechSeconds
        self.maxSeconds = maxSeconds
    }

    /// `level` in dBFS, `seconds` the length of this step. Returns the end once reached, and again on later calls.
    mutating func add(level: Float, seconds: TimeInterval) -> End? {
        if let ended { return ended }
        total += seconds
        if level >= speechLevel {
            heardSpeech = true
            quiet = 0
        } else {
            quiet += seconds
        }
        if heardSpeech, quiet + Self.slack >= quietSeconds {
            ended = .silence
        } else if !heardSpeech, total + Self.slack >= noSpeechSeconds {
            ended = .nothingHeard
        } else if total + Self.slack >= maxSeconds {
            ended = .timeLimit
        }
        return ended
    }
}
