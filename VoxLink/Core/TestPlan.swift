import Foundation

/// When the test app plays a recording back, in seconds after the recording ended.
enum TestPlan {
    static let delays: [TimeInterval] = [15, 60, 300, 600]
    /// The app stops keeping itself running this long after a recording ended.
    static let keepAliveLimit: TimeInterval = 15 * 60
}
