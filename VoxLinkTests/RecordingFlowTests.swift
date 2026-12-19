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

    func testSecondPressSends() {
        check(.recording, .press(micAllowed: true), [.upload], .waiting)
        check(.recording, .press(micAllowed: false), [.upload], .waiting)
    }

    func testSilenceSends() {
        check(.recording, .ended(.silence), [.upload], .waiting)
        check(.recording, .ended(.timeLimit), [.upload], .waiting)
    }

    func testNothingHeardSendsNothing() {
        check(.recording, .ended(.nothingHeard), [.discard, .showNothingHeard, .finish], .idle)
    }

    func testCancel() { check(.recording, .cancel, [.discard, .finish], .idle) }

    func testCallKeepsWhatWasSaid() { check(.recording, .interrupted, [.upload], .waiting) }

    func testUploadedShowsThinking() { check(.waiting, .uploaded, [.showThinking], .waiting) }

    func testUploadFailedShowsWhy() {
        check(.waiting, .uploadFailed, [.stopAnswers, .showFailure, .finish], .idle)
    }

    func testAnswerPlays() { check(.waiting, .answerArrived, [.playAnswers], .waiting) }

    func testStillWaiting() { check(.waiting, .stillWaiting, [.showStillWaiting], .waiting) }

    func testSettled() {
        check(.waiting, .settled(failed: false), [.stopAnswers, .finish], .idle)
        check(.waiting, .settled(failed: true), [.stopAnswers, .showFailure, .finish], .idle)
    }

    /// A press while an answer plays starts the next question at once; the answer stops.
    func testPressWhileWaitingWinsOverAnAnswer() {
        var f = flow(in: .waiting)
        XCTAssertEqual(f.handle(.answerArrived), [.playAnswers])
        XCTAssertEqual(f.handle(.press(micAllowed: true)), [.stopAnswers, .startRecording])
        XCTAssertEqual(f.phase, .recording)
    }

    func testCancelWhileWaiting() { check(.waiting, .cancel, [.stopAnswers, .finish], .idle) }

    func testKeepAliveRunsOut() { check(.waiting, .keepAliveExpired, [.stopAnswers, .finish], .idle) }

    func testSendAgainOnlyFromRest() {
        check(.idle, .resend, [.resendUpload], .waiting)
        check(.recording, .resend, [], .recording)
        check(.waiting, .resend, [], .waiting)
    }

    func testSendAgainThenAnswered() {
        var f = RecordingFlow()
        XCTAssertEqual(f.handle(.resend), [.resendUpload])
        XCTAssertEqual(f.handle(.uploaded), [.showThinking])
        XCTAssertEqual(f.handle(.answerArrived), [.playAnswers])
        XCTAssertEqual(f.handle(.settled(failed: false)), [.stopAnswers, .finish])
        XCTAssertEqual(f.phase, .idle)
    }

    func testLateSilenceAfterPressIsIgnored() {
        var f = flow(in: .recording)
        XCTAssertEqual(f.handle(.press(micAllowed: true)), [.upload])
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
        XCTAssertEqual(f.handle(.ended(.silence), at: t0), [.upload])
        XCTAssertEqual(f.handle(.press(micAllowed: true), at: t0.addingTimeInterval(0.3)), [])
        XCTAssertEqual(f.phase, .waiting)
        XCTAssertEqual(f.handle(.press(micAllowed: true), at: t0.addingTimeInterval(1.5)),
                       [.stopAnswers, .startRecording])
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
        XCTAssertEqual(f.handle(.press(micAllowed: true), at: t0.addingTimeInterval(0.3)), [.upload])
    }

    func testLimits() {
        XCTAssertEqual(RecordingFlow.stillWaitingAfter, 180)
        XCTAssertEqual(RecordingFlow.keepAliveLimit, 900)
        XCTAssertEqual(RecordingFlow.minimumHold, 0.6)
    }

    // MARK: Hold to talk

    private func held() -> RecordingFlow {
        var f = RecordingFlow()
        XCTAssertEqual(f.handle(.hold(micAllowed: true)), [.startRecording])
        XCTAssertEqual(f.phase, .recording)
        XCTAssertTrue(f.holding)
        return f
    }

    func testHoldAndReleaseSends() {
        var f = held()
        XCTAssertEqual(f.handle(.release(heldFor: 3)), [.upload])
        XCTAssertEqual(f.phase, .waiting)
        XCTAssertFalse(f.holding)
    }

    func testAShortHoldIsNothingHeard() {
        var f = held()
        XCTAssertEqual(f.handle(.release(heldFor: 0.3)), [.discard, .showNothingHeard, .finish])
        XCTAssertEqual(f.phase, .idle)
        XCTAssertFalse(f.holding)
    }

    func testSilenceDoesNotEndAHold() {
        var f = held()
        XCTAssertEqual(f.handle(.ended(.silence)), [])
        XCTAssertEqual(f.handle(.ended(.nothingHeard)), [])
        XCTAssertEqual(f.phase, .recording)
        XCTAssertEqual(f.handle(.release(heldFor: 5)), [.upload])
    }

    func testTheTimeLimitEndsAHold() {
        var f = held()
        XCTAssertEqual(f.handle(.ended(.timeLimit)), [.upload])
        XCTAssertFalse(f.holding)
        // The finger comes up later: nothing more happens.
        XCTAssertEqual(f.handle(.release(heldFor: 121)), [])
        XCTAssertEqual(f.phase, .waiting)
    }

    func testHoldWhileWaitingWinsOverAnAnswer() {
        var f = flow(in: .waiting)
        XCTAssertEqual(f.handle(.hold(micAllowed: true)), [.stopAnswers, .startRecording])
        XCTAssertTrue(f.holding)
    }

    func testHoldWithoutMic() {
        check(.idle, .hold(micAllowed: false), [.askToOpenApp], .idle)
        check(.waiting, .hold(micAllowed: false), [.askToOpenApp], .waiting)
    }

    func testAPressAfterAHoldStartsAnOrdinaryRecording() {
        var f = held()
        _ = f.handle(.release(heldFor: 2))
        _ = f.handle(.press(micAllowed: true))
        XCTAssertEqual(f.phase, .recording)
        XCTAssertFalse(f.holding)
        // Silence ends it as usual.
        XCTAssertEqual(f.handle(.ended(.silence)), [.upload])
    }

    func testAHoldTakesOverAPressedRecording() {
        var f = RecordingFlow()
        _ = f.handle(.press(micAllowed: true))
        XCTAssertFalse(f.holding)
        XCTAssertEqual(f.handle(.hold(micAllowed: true)), [])
        XCTAssertTrue(f.holding)
        XCTAssertEqual(f.handle(.ended(.silence)), [])
        XCTAssertEqual(f.handle(.release(heldFor: 3)), [.upload])
        XCTAssertEqual(f.phase, .waiting)
    }

    func testUnlistedEventsDoNothing() {
        let all: [FlowEvent] = [
            .press(micAllowed: true), .press(micAllowed: false), .ended(.silence), .ended(.nothingHeard),
            .ended(.timeLimit), .cancel, .interrupted, .uploaded, .uploadFailed, .answerArrived, .stillWaiting,
            .settled(failed: false), .settled(failed: true), .keepAliveExpired, .resend,
            .hold(micAllowed: true), .hold(micAllowed: false), .release(heldFor: 2),
        ]
        let listed: [FlowPhase: [FlowEvent]] = [
            .idle: [.press(micAllowed: true), .press(micAllowed: false), .resend, .hold(micAllowed: true),
                    .hold(micAllowed: false)],
            // A release ends only a held recording; this one was started by a press.
            .recording: [.press(micAllowed: true), .press(micAllowed: false), .ended(.silence),
                         .ended(.nothingHeard), .ended(.timeLimit), .cancel, .interrupted],
            .waiting: [.press(micAllowed: true), .press(micAllowed: false), .uploaded, .uploadFailed, .answerArrived,
                       .stillWaiting, .settled(failed: false), .settled(failed: true), .cancel, .keepAliveExpired,
                       .hold(micAllowed: true), .hold(micAllowed: false)],
        ]
        for phase in [FlowPhase.idle, .recording, .waiting] {
            for event in all where !listed[phase]!.contains(event) {
                check(phase, event, [], phase)
            }
        }
    }
}
