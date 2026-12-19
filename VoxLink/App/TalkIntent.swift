import AppIntents
import Foundation

/// The action Shortcuts runs from the floating button: the first press starts a recording, the next one stops it.
/// It doesn't open the app, and it returns as soon as the recording has started.
struct TalkIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Talk"
    static let description = IntentDescription("Starts or stops a Vox Link recording without opening the app.")
    static let openAppWhenRun = false

    /// Taken just before the press. Only the press that starts a recording keeps it.
    @Parameter(title: "Screenshot")
    var screenshot: IntentFile?

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        try await VoiceSession.shared.press(screenshot: screenshot?.data)
        return .result()
    }
}
