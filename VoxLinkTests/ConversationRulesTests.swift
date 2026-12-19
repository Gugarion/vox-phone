import XCTest

/// The conversation screen's rules (A4 to A6): the session row, failures and their actions, still waiting,
/// arrivals and the screenshots that go with a message.
final class ConversationRulesTests: XCTestCase {
    private func message(_ json: String) -> PhoneMessage {
        try! JSONDecoder().decode(PhoneMessage.self, from: Data(json.utf8))
    }

    private func conversation(_ messages: [String]) -> Conversation {
        let json = #"{"rev": "r", "session": null, "messages": ["# + messages.joined(separator: ",") + #"], "permissions": []}"#
        return try! JSONDecoder().decode(Conversation.self, from: Data(json.utf8))
    }

    private func s(_ id: String, _ name: String, started: String, state: String = "live", named: Bool = false)
        -> PhoneSession {
        PhoneSession(id: id, name: name, named: named, startedAt: started, state: state)
    }

    // MARK: The session row

    func testRowOrder() {
        let list = [
            s("ended", "old", started: "2026-12-19T08:00:00Z", state: "ended"),
            s("b", "gta", started: "2026-12-19T10:00:00Z"),
            s("a", "valheim", started: "2026-12-19T09:00:00Z"),
            s("c", "swrd", started: "2026-12-19T11:00:00Z", state: "reconnecting"),
        ]
        XCTAssertEqual(SessionRules.ordered(list).map(\.id), ["a", "b", "c", "ended"])
    }

    func testSameNamesShowTheirStartTime() {
        let saved = LocalTime.zone
        LocalTime.zone = TimeZone(secondsFromGMT: -7 * 3600)!
        defer { LocalTime.zone = saved }
        let now = LocalTime.date("2026-12-19T20:00:00Z")!
        let one = s("1", "valheim", started: "2026-12-19T16:05:00Z")
        let two = s("2", "Valheim", started: "2026-12-19T17:30:00Z")
        let gta = s("3", "gta", started: "2026-12-19T16:00:00Z")
        let all = [one, two, gta]
        XCTAssertEqual(SessionRules.label(one, among: all, now: now), "valheim · 9:05 AM")
        XCTAssertEqual(SessionRules.label(two, among: all, now: now), "Valheim · 10:30 AM")
        XCTAssertEqual(SessionRules.label(gta, among: all, now: now), "gta")
        XCTAssertEqual(SessionRules.label(PhoneSession(id: "4", key: "vox-4", name: ""), among: all), "vox-4")
    }

    func testThePickFollowsARelaunchByName() {
        let relaunched = s("new", "valheim", started: "t", named: true)
        let other = s("x", "gta", started: "t", named: true)
        XCTAssertEqual(SessionRules.follow(selectedID: "old", name: "valheim", named: true,
                                           in: [relaunched, other])?.id, "new")
        // Still listed, not named, or two candidates: the pick stays.
        XCTAssertNil(SessionRules.follow(selectedID: "new", name: "valheim", named: true, in: [relaunched]))
        XCTAssertNil(SessionRules.follow(selectedID: "old", name: "valheim", named: false, in: [relaunched]))
        let twin = s("new2", "valheim", started: "t", named: true)
        XCTAssertNil(SessionRules.follow(selectedID: "old", name: "valheim", named: true, in: [relaunched, twin]))
        // An ended or unnamed session with the name doesn't count.
        let ended = s("e", "valheim", started: "t", state: "ended", named: true)
        let unnamed = s("u", "valheim", started: "t")
        XCTAssertNil(SessionRules.follow(selectedID: "old", name: "valheim", named: true, in: [ended, unnamed]))
    }

    // MARK: Failures

    private let recognitionFailed = #"{"message_id": "m1", "state": "failed", "failure": "recognition_failed"}"#

    func testDidntCatchThatOffersSendAgain() {
        let m = message(recognitionFailed)
        var item = PendingMessage(messageID: "m1", session: PhoneSession(id: "s", name: "v"), screenshots: 0)
        item.record(.success(m))
        XCTAssertTrue(item.note(m))
        let line = MessageRules.failure(m, pending: item)
        XCTAssertEqual(line, FailureLine(label: "Didn't catch that", hint: "Send it again.", action: .sendAgain))
    }

    func testSessionClosedOffersTheList() {
        let m = message(#"{"message_id": "m1", "state": "failed", "failure": "session_closed"}"#)
        var item = PendingMessage(messageID: "m1", session: PhoneSession(id: "s", name: "v"), screenshots: 0)
        item.record(.success(m))
        XCTAssertTrue(item.note(m))
        XCTAssertEqual(MessageRules.failure(m, pending: item)?.action, .chooseSession)
        XCTAssertEqual(MessageRules.failure(m, pending: item)?.label, "Session closed")
    }

    func testWithoutTheRecordingOnlyAskAgain() {
        XCTAssertEqual(MessageRules.failure(message(recognitionFailed), pending: nil)?.action, .askAgain)
        let interrupted = message(#"{"message_id": "m2", "state": "failed", "failure": "interrupted", "#
            + #""delivered_at": "2026-12-19T10:00:00Z"}"#)
        let line = MessageRules.failure(interrupted, pending: nil)
        XCTAssertEqual(line?.label, "Stopped on the PC")
        XCTAssertEqual(line?.action, .askAgain)
        XCTAssertNil(MessageRules.failure(message(#"{"message_id": "m3", "state": "answered"}"#), pending: nil))
    }

    func testAnotherMessagesOutboxItemDoesNotCount() {
        var item = PendingMessage(messageID: "other", session: PhoneSession(id: "s", name: "v"), screenshots: 0)
        item.status = .sendAgain
        XCTAssertEqual(MessageRules.failure(message(recognitionFailed), pending: item)?.action, .askAgain)
    }

    // MARK: Still waiting

    func testStillWaitingAfterThreeMinutes() {
        let created = "2026-12-19T10:00:00Z"
        let start = LocalTime.date(created)!
        let delivered = message(#"{"message_id": "m", "state": "delivered", "created_at": "\#(created)", "#
            + #""recognized_at": "2026-12-19T10:00:02Z"}"#)
        XCTAssertEqual(MessageRules.progress(delivered, now: start.addingTimeInterval(60)), "Thinking")
        XCTAssertEqual(MessageRules.progress(delivered, now: start.addingTimeInterval(180)), "Still waiting")
        let received = message(#"{"message_id": "m", "state": "received", "created_at": "\#(created)"}"#)
        XCTAssertEqual(MessageRules.progress(received, now: start), "Listening on the PC")
        let answering = message(#"{"message_id": "m", "state": "delivered", "created_at": "\#(created)", "#
            + #""answers": [{"n": 1, "text": "a"}]}"#)
        XCTAssertEqual(MessageRules.progress(answering, now: start.addingTimeInterval(600)), "Still answering")
        let done = message(#"{"message_id": "m", "state": "answered", "created_at": "\#(created)"}"#)
        XCTAssertNil(MessageRules.progress(done, now: start.addingTimeInterval(600)))
    }

    func testCutShort() {
        let cut = message(#"{"message_id": "m", "state": "answered", "cut_short": "interrupted"}"#)
        XCTAssertEqual(MessageRules.cutShort(cut), "Cut short: stopped on the PC.")
        XCTAssertNil(MessageRules.cutShort(message(#"{"message_id": "m", "state": "answered"}"#)))
    }

    // MARK: Arrivals

    func testArrivals() {
        let first = conversation([#"{"message_id": "m1", "state": "delivered", "answers": [{"n": 1, "text": "a"}]}"#])
        // The first read after launch brings nothing new.
        XCTAssertEqual(Arrival.between(nil, first), [])
        let second = conversation([
            #"{"message_id": "m1", "state": "answered", "answers": [{"n": 1, "text": "a"}, {"n": 2, "text": "b"}]}"#,
            #"{"message_id": "m2", "state": "failed", "failure": "recognition_failed"}"#,
        ])
        XCTAssertEqual(Arrival.between(first, second), [
            .answer(messageID: "m1", n: 2),
            .failed(messageID: "m2", failure: "recognition_failed"),
        ])
        // The same read again: nothing.
        XCTAssertEqual(Arrival.between(second, second), [])
    }

    // MARK: Screenshots

    func testScreenshotsForAMessage() {
        let shot = Data([1]), tray = (2 ... 7).map { Data([UInt8($0)]) }
        XCTAssertEqual(Screenshots.forMessage(intent: shot, tray: Array(tray.prefix(2))), [shot, tray[0], tray[1]])
        XCTAssertEqual(Screenshots.forMessage(intent: nil, tray: tray).count, 5)
        XCTAssertEqual(Screenshots.forMessage(intent: shot, tray: tray).first, shot)
        XCTAssertEqual(Screenshots.forMessage(intent: nil, tray: []), [])
    }
}
