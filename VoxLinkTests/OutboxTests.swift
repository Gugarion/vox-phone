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

    func testItSurvivesARelaunch() throws {
        var item = PendingMessage(messageID: "m1", session: valheim, screenshots: 1)
        item.record(.failure(.voiceOff))
        let back = try JSONDecoder().decode(PendingMessage.self, from: JSONEncoder().encode(item))
        XCTAssertEqual(back, item)
    }
}
