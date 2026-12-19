import ActivityKit
import Foundation

/// The Live Activity shown while Vox Link records, sends and waits for an answer, shared by the app (which starts
/// and updates it) and the widget extension (which draws it). Updated locally only: no push server.
struct VoiceActivityAttributes: ActivityAttributes {
    enum Phase: String, Codable, Hashable {
        case recording, sending, thinking, stillWaiting, answering, nothingHeard, failed
    }

    struct ContentState: Codable, Hashable {
        var phase: Phase
        var since: Date
        /// A few words on why it failed (PC unreachable, Session closed, Didn't catch that).
        var reason: String? = nil
    }

    /// The session the recording goes to.
    var sessionName: String
}
