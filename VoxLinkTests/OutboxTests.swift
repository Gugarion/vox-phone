import XCTest

final class OutboxTests: XCTestCase {
    private let valheim = PhoneSession(id: "s-1", name: "valheim", named: true)
    private let gta = PhoneSession(id: "s-2", name: "gta", named: false)

    private func reply(_ json: String) -> PhoneMessage {
        try! JSONDecoder().decode(PhoneMessage.self, from: Data(json.utf8))
    }

    func testNewMessage() {
        let item = PendingMessage(messageID: "ABC-DEF", session: valheim, screenshots: 1)
        XCTAssertEqual(item.messageID, "abc-def")
        XCTAssertEqual(item.followName, "valheim")
        XCTAssertEqual(item.status, .ready)
        XCTAssertNil(PendingMessage(session: gta, screenshots: 0).followName)
    }

    func testResendKeepsTheMessageID() {
        var item = PendingMessage(messageID: "m1", session: valheim, screenshots: 0)
        item.record(.failure(.unreachable("offline")))
        XCTAssertEqual(item.status, .sendAgain)
        XCTAssertTrue(item.offersSendAgain)
        XCTAssertEqual(item.attempts, 1)
        item.record(.success(reply(#"{"message_id": "m1", "session_id": "s-1", "state": "received"}"#)))
        XCTAssertEqual(item.messageID, "m1")
        XCTAssertEqual(item.status, .sent)
        XCTAssertEqual(item.attempts, 2)
        XCTAssertNil(item.lastError)
    }

    func testSessionClosedKeepsTheFilesAndAsksForASession() {
        var item = PendingMessage(messageID: "m1", session: valheim, screenshots: 2)
        item.record(.failure(.sessionClosed))
        XCTAssertEqual(item.status, .chooseSession)
        XCTAssertFalse(item.offersSendAgain)
        item.retarget(to: gta)
        XCTAssertEqual(item.messageID, "m1")
        XCTAssertEqual(item.sessionID, "s-2")
        XCTAssertNil(item.followName)
        XCTAssertEqual(item.screenshots, 2)
        XCTAssertEqual(item.status, .ready)
    }

    func testRefusedForGood() {
        var item = PendingMessage(messageID: "m1", session: valheim, screenshots: 0)
        item.record(.failure(.badAudio))
        XCTAssertEqual(item.status, .refused)
        XCTAssertFalse(item.offersSendAgain)
    }

    func testFollowedSessionMovesTheMessage() {
        var item = PendingMessage(messageID: "m1", session: valheim, screenshots: 0)
        item.record(.success(reply(#"{"message_id": "m1", "session_id": "s-9", "state": "received"}"#)))
        XCTAssertEqual(item.sessionID, "s-9")
    }

    func testFilesStayUntilTheMessageReachesASession() {
        let received = reply(#"{"message_id": "m1", "state": "received"}"#)
        XCTAssertTrue(PendingMessage.filesStillNeeded(for: received))
        let delivered = reply(#"{"message_id": "m1", "state": "delivered", "delivered_at": "t"}"#)
        XCTAssertFalse(PendingMessage.filesStillNeeded(for: delivered))
        let answered = reply(#"{"message_id": "m1", "state": "answered", "delivered_at": "t"}"#)
        XCTAssertFalse(PendingMessage.filesStillNeeded(for: answered))
    }

    func testFilesStayForAFailureTheRouterRestarts() {
        for failure in ["recognition_failed", "router_restarted", "session_closed"] {
            let m = reply(#"{"message_id": "m1", "state": "failed", "failure": "\#(failure)"}"#)
            XCTAssertTrue(PendingMessage.filesStillNeeded(for: m), failure)
            XCTAssertTrue(PendingMessage.canResend(m), failure)
        }
        let nothing = reply(#"{"message_id": "m1", "state": "failed", "failure": "nothing_heard"}"#)
        XCTAssertFalse(PendingMessage.filesStillNeeded(for: nothing))
        let late = reply(#"{"message_id": "m1", "state": "failed", "failure": "router_restarted", "delivered_at": "t"}"#)
        XCTAssertFalse(PendingMessage.canResend(late))
        XCTAssertFalse(PendingMessage.filesStillNeeded(for: late))
    }

    func testALaterFailureOffersSendAgain() {
        var item = PendingMessage(messageID: "m1", session: valheim, screenshots: 0)
        item.record(.success(reply(#"{"message_id": "m1", "session_id": "s-1", "state": "received"}"#)))
        XCTAssertFalse(item.note(reply(#"{"message_id": "m1", "state": "received"}"#)))
        XCTAssertTrue(item.note(reply(#"{"message_id": "m1", "state": "failed", "failure": "recognition_failed"}"#)))
        XCTAssertEqual(item.status, .sendAgain)
        XCTAssertEqual(item.lastError, "Didn't catch that")
        XCTAssertEqual(item.messageID, "m1")

        var closed = PendingMessage(messageID: "m2", session: valheim, screenshots: 0)
        closed.record(.success(reply(#"{"message_id": "m2", "state": "received"}"#)))
        XCTAssertTrue(closed.note(reply(#"{"message_id": "m2", "state": "failed", "failure": "session_closed"}"#)))
        XCTAssertEqual(closed.status, .chooseSession)
    }

    func testALaterFailureAfterDeliveryChangesNothing() {
        var item = PendingMessage(messageID: "m1", session: valheim, screenshots: 0)
        item.record(.success(reply(#"{"message_id": "m1", "state": "received"}"#)))
        XCTAssertFalse(item.note(reply(#"{"message_id": "m1", "state": "failed", "failure": "api_error", "delivered_at": "t"}"#)))
        XCTAssertEqual(item.status, .sent)
    }

    /// A6: a 409, then the same recording goes to the session picked from the list, with the same message ID.
    func testResendToAnotherSessionAfter409() {
        var item = PendingMessage(messageID: "m1", session: valheim, screenshots: 1)
        item.record(.failure(.sessionClosed))
        XCTAssertEqual(item.status, .chooseSession)
        item.retarget(to: gta)
        item.record(.success(reply(#"{"message_id": "m1", "session_id": "s-2", "state": "received"}"#)))
        XCTAssertEqual(item.messageID, "m1")
        XCTAssertEqual(item.sessionID, "s-2")
        XCTAssertEqual(item.sessionName, "gta")
        XCTAssertEqual(item.status, .sent)
        XCTAssertEqual(item.attempts, 2)
    }

    /// A6: once the message reached a session, no failure brings Send again back, and the files can go.
    func testNoResendAfterDelivery() {
        var item = PendingMessage(messageID: "m1", session: valheim, screenshots: 0)
        item.record(.success(reply(#"{"message_id": "m1", "state": "received"}"#)))
        for failure in ["recognition_failed", "session_closed", "router_restarted", "interrupted", "no_answer"] {
            let m = reply(#"{"message_id": "m1", "state": "failed", "failure": "\#(failure)", "delivered_at": "t"}"#)
            XCTAssertFalse(item.note(m), failure)
            XCTAssertFalse(item.offersSendAgain, failure)
            XCTAssertFalse(PendingMessage.filesStillNeeded(for: m), failure)
            XCTAssertEqual(MessageRules.failure(m, pending: item)?.action, .askAgain, failure)
        }
    }

    func testAKeyProblemCanGoAgainAfterPairing() {
        var item = PendingMessage(messageID: "m1", session: valheim, screenshots: 0)
        item.record(.failure(.unauthorized))
        XCTAssertEqual(item.status, .sendAgain)
        item.record(.failure(.tooLarge))
        XCTAssertEqual(item.status, .refused)
    }

    func testOldOrLostRecordingsAreForgotten() {
        let t0 = Date()
        var item = PendingMessage(messageID: "m1", session: valheim, screenshots: 0, at: t0)
        let hour: TimeInterval = 3600
        // Never sent: kept up to the router's 14 days.
        item.record(.failure(.unreachable("x")))
        XCTAssertFalse(item.isForgotten(message: nil, checked: true, now: t0 + 13 * 24 * hour))
        XCTAssertTrue(item.isForgotten(message: nil, checked: false, now: t0 + 15 * 24 * hour))
        // Sent, then missing from its conversation: gone after a day, and only once a read said so.
        item.record(.success(reply(#"{"message_id": "m1", "state": "received"}"#)))
        XCTAssertFalse(item.isForgotten(message: nil, checked: true, now: t0 + 2 * hour))
        XCTAssertFalse(item.isForgotten(message: nil, checked: false, now: t0 + 30 * hour))
        XCTAssertTrue(item.isForgotten(message: nil, checked: true, now: t0 + 30 * hour))
        // Present on the PC: the PC's state decides.
        XCTAssertFalse(item.isForgotten(message: reply(#"{"message_id": "m1", "state": "received"}"#),
                                        checked: true, now: t0 + 30 * hour))
        XCTAssertTrue(item.isForgotten(message: reply(#"{"message_id": "m1", "state": "answered", "delivered_at": "t"}"#),
                                       checked: true, now: t0 + hour))
    }

    func testItSurvivesARelaunch() throws {
        var item = PendingMessage(messageID: "m1", session: valheim, screenshots: 1)
        item.record(.failure(.voiceOff))
        let back = try JSONDecoder().decode(PendingMessage.self, from: JSONEncoder().encode(item))
        XCTAssertEqual(back, item)
    }
}
