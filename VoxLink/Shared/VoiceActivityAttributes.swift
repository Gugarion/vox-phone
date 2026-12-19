import ActivityKit
import Foundation

/// The Live Activity shown while Vox Link records or waits, shared by the app (which starts and updates it)
/// and the widget extension (which draws it). Updated locally only: no push server.
struct VoiceActivityAttributes: ActivityAttributes {
    enum Phase: String, Codable, Hashable { case recording, thinking, answering, nothingHeard }

    struct ContentState: Codable, Hashable {
        var phase: Phase
        var since: Date
    }

    /// Who is listening. "Test session" in the test app.
    var sessionName: String
}
