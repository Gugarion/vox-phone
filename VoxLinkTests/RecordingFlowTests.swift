import XCTest

final class RecordingFlowTests: XCTestCase {
    private func flow(in phase: FlowPhase) -> RecordingFlow {
        var flow = RecordingFlow()
        switch phase {
        case .idle: break
        case .recording: _ = flow.handle(.press(micAllowed: true))
        case .waiting:
            _ = flow.handle(.press(micAllowed: true))
            _ = flow.handle(.press(micAllowed: true))
        }
        XCTAssertEqual(flow.phase, phase)
        return flow
    }

    private func check(_ phase: FlowPhase, _ event: FlowEvent, _ actions: [FlowAction], _ next: FlowPhase,
                       file: StaticString = #filePath, line: UInt = #line) {
        var f = flow(in: phase)
        XCTAssertEqual(f.handle(event), actions, "\(phase) + \(event)", file: file, line: line)
        XCTAssertEqual(f.phase, next, "\(phase) + \(event)", file: file, line: line)
    }

    func testStartsIdle() { XCTAssertEqual(RecordingFlow().phase, .idle) }

    func testFirstPressRecords() { check(.idle, .press(micAllowed: true), [.startRecording], .recording) }

    func testPressWithoutMic() { check(.idle, .press(micAllowed: false), [.askToOpenApp], .idle) }

    func testSecondPressStops() {
        check(.recording, .press(micAllowed: true), [.keepAndSchedule], .waiting)
        check(.recording, .press(micAllowed: false), [.keepAndSchedule], .waiting)
    }

    func testSilenceStops() {
        check(.recording, .ended(.silence), [.keepAndSchedule], .waiting)
        check(.recording, .ended(.timeLimit), [.keepAndSchedule], .waiting)
    }

    func testNothingHeardPlaysNothing() {
        check(.recording, .ended(.nothingHeard), [.discard, .showNothingHeard, .finish], .idle)
    }

    func testCancel() { check(.recording, .cancel, [.discard, .finish], .idle) }

    func testCallKeepsWhatWasSaid() { check(.recording, .interrupted, [.keepAndSchedule], .waiting) }

    func testPressWhileWaiting() {
        check(.waiting, .press(micAllowed: true), [.dropPlaybacks, .startRecording], .recording)
    }

    func testCancelWhileWaiting() { check(.waiting, .cancel, [.dropPlaybacks, .finish], .idle) }

    func testDone() {
        check(.waiting, .allPlayed, [.dropPlaybacks, .finish], .idle)
        check(.waiting, .keepAliveExpired, [.dropPlaybacks, .finish], .idle)
    }

    func testLateSilenceAfterPressIsIgnored() {
        var f = flow(in: .recording)
        XCTAssertEqual(f.handle(.press(micAllowed: true)), [.keepAndSchedule])
        XCTAssertEqual(f.handle(.ended(.silence)), [])
        XCTAssertEqual(f.phase, .waiting)
    }

    func testPressWhileWaitingWithoutMic() {
        check(.waiting, .press(micAllowed: false), [.askToOpenApp], .waiting)
    }

    /// He presses Stop just as the silence ended it: the press is the same "stop", not a new recording.
    func testPressJustAfterSilenceIsIgnored() {
        let t0 = Date()
        var f = flow(in: .recording)
        XCTAssertEqual(f.handle(.ended(.silence), at: t0), [.keepAndSchedule])
        XCTAssertEqual(f.handle(.press(micAllowed: true), at: t0.addingTimeInterval(0.3)), [])
        XCTAssertEqual(f.phase, .waiting)
        XCTAssertEqual(f.handle(.press(micAllowed: true), at: t0.addingTimeInterval(1.5)),
                       [.dropPlaybacks, .startRecording])
        XCTAssertEqual(f.phase, .recording)
    }

    func testPressJustAfterNothingHeardIsIgnored() {
        let t0 = Date()
        var f = flow(in: .recording)
        XCTAssertEqual(f.handle(.ended(.nothingHeard), at: t0), [.discard, .showNothingHeard, .finish])
        XCTAssertEqual(f.handle(.press(micAllowed: true), at: t0.addingTimeInterval(0.3)), [])
        XCTAssertEqual(f.phase, .idle)
    }

    func testPressRightAfterAPressStillCounts() {
        let t0 = Date()
        var f = RecordingFlow()
        XCTAssertEqual(f.handle(.press(micAllowed: true), at: t0), [.startRecording])
        XCTAssertEqual(f.handle(.press(micAllowed: true), at: t0.addingTimeInterval(0.3)), [.keepAndSchedule])
    }

    func testUnlistedEventsDoNothing() {
        let all: [FlowEvent] = [
            .press(micAllowed: true), .press(micAllowed: false), .ended(.silence), .ended(.nothingHeard),
            .ended(.timeLimit), .cancel, .interrupted, .allPlayed, .keepAliveExpired,
        ]
        let listed: [FlowPhase: [FlowEvent]] = [
            .idle: [.press(micAllowed: true), .press(micAllowed: false)],
            .recording: [.press(micAllowed: true), .press(micAllowed: false), .ended(.silence),
                         .ended(.nothingHeard), .ended(.timeLimit), .cancel, .interrupted],
            .waiting: [.press(micAllowed: true), .press(micAllowed: false), .cancel, .allPlayed, .keepAliveExpired],
        ]
        for phase in [FlowPhase.idle, .recording, .waiting] {
            for event in all where !listed[phase]!.contains(event) {
                check(phase, event, [], phase)
            }
        }
    }
}
