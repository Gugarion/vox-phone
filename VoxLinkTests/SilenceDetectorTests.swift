import XCTest

final class SilenceDetectorTests: XCTestCase {
    private let step: TimeInterval = 0.1

    /// Feeds `seconds` of one level in 0.1 s steps. Returns the end and the time it came at, if any.
    private func feed(_ detector: inout SilenceDetector, level: Float, seconds: TimeInterval,
                      clock: inout TimeInterval) -> (end: SilenceDetector.End, at: TimeInterval)? {
        let steps = Int((seconds / step).rounded())
        for _ in 0..<steps {
            clock += step
            if let end = detector.add(level: level, seconds: step) { return (end, clock) }
        }
        return nil
    }

    func testStopsAfterQuietFollowingSpeech() {
        var detector = SilenceDetector()
        var clock: TimeInterval = 0
        XCTAssertNil(feed(&detector, level: -20, seconds: 1, clock: &clock))
        guard let result = feed(&detector, level: -60, seconds: 5, clock: &clock) else {
            return XCTFail("never ended")
        }
        XCTAssertEqual(result.end, .silence)
        let quiet = result.at - 1
        XCTAssertGreaterThanOrEqual(quiet, 2.5 - step - 1e-6)
        XCTAssertLessThanOrEqual(quiet, 2.5 + step + 1e-6)
    }

    func testShortPauseDoesNotStop() {
        var detector = SilenceDetector()
        var clock: TimeInterval = 0
        XCTAssertNil(feed(&detector, level: -20, seconds: 1, clock: &clock))
        XCTAssertNil(feed(&detector, level: -60, seconds: 2, clock: &clock))
        XCTAssertNil(feed(&detector, level: -20, seconds: 1, clock: &clock))
    }

    func testNothingHeard() {
        var detector = SilenceDetector()
        var clock: TimeInterval = 0
        guard let result = feed(&detector, level: -60, seconds: 20, clock: &clock) else {
            return XCTFail("never ended")
        }
        XCTAssertEqual(result.end, .nothingHeard)
        XCTAssertEqual(result.at, 8, accuracy: step + 1e-6)
    }

    func testTimeLimit() {
        var detector = SilenceDetector()
        var clock: TimeInterval = 0
        guard let result = feed(&detector, level: -20, seconds: 200, clock: &clock) else {
            return XCTFail("never ended")
        }
        XCTAssertEqual(result.end, .timeLimit)
        XCTAssertEqual(result.at, 120, accuracy: step + 1e-6)
    }
}
