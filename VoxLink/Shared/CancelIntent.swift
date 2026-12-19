import AppIntents
import Foundation

/// What the Live Activity's Cancel button calls. The app sets it at launch; in the widget it does nothing.
enum VoiceHooks {
    @MainActor static var cancel: () -> Void = {}
}

/// The Cancel button on the Live Activity. Live Activity intents run in the app's process.
struct CancelIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Cancel"

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        VoiceHooks.cancel()
        return .result()
    }
}
