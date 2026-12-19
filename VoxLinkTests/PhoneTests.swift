import XCTest

final class PhoneTests: XCTestCase {
    private let api = PhoneAPI(base: URL(string: "https://pc.example:8445/")!, key: "k1")

    static let messageJSON = """
    {"message_id": "6f1c2d3e-0000-4000-8000-000000000001", "question_id": "a1b2c3", "session_id": "s-1",
     "session_key": "vox-1", "state": "answered", "failure": null, "error_type": null, "heard_text": "how far",
     "screenshots": 2,
     "answers": [{"n": 1, "text": "About ten metres.", "source": "reply", "heard": false, "at": "2026-12-19T10:00:05Z"},
                 {"n": 2, "text": "Turn left.", "source": "turn_end", "heard": true, "at": "2026-12-19T10:00:09Z"}],
     "with": null, "cut_short": "interrupted", "created_at": "2026-12-19T10:00:00Z",
     "recognized_at": "2026-12-19T10:00:01Z", "delivered_at": "2026-12-19T10:00:02Z",
     "settled_at": "2026-12-19T10:00:10Z", "something_new": {"x": 1}}
    """

    static let sessionJSON = """
    {"id": "s-1", "key": "vox-1", "name": "valheim", "named": true, "started_at": "2026-12-19T09:00:00Z",
     "state": "live", "unheard": 1, "later_field": true}
    """

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    // MARK: Decoding

    func testMessageDecodes() throws {
        let m = try decode(PhoneMessage.self, Self.messageJSON)
        XCTAssertEqual(m.messageID, "6f1c2d3e-0000-4000-8000-000000000001")
        XCTAssertEqual(m.questionID, "a1b2c3")
        XCTAssertEqual(m.state, .answered)
        XCTAssertTrue(m.isSettled)
        XCTAssertEqual(m.screenshots, 2)
        XCTAssertEqual(m.answers.map(\.n), [1, 2])
        XCTAssertEqual(m.answers[1].source, "turn_end")
        XCTAssertTrue(m.answers[1].heard)
        XCTAssertEqual(m.cutShort, "interrupted")
        XCTAssertNil(m.with)
    }

    func testFailedMessageDecodes() throws {
        let m = try decode(PhoneMessage.self, """
        {"message_id": "m", "question_id": "q", "session_id": "s", "session_key": "k", "state": "failed",
         "failure": "api_error", "error_type": "rate_limit", "heard_text": null, "screenshots": 0, "answers": [],
         "with": null, "cut_short": null, "created_at": "t", "recognized_at": null, "delivered_at": null,
         "settled_at": "t"}
        """)
        XCTAssertEqual(m.state, .failed)
        XCTAssertEqual(m.failure, "api_error")
        XCTAssertEqual(m.errorType, "rate_limit")
        XCTAssertNil(m.heardText)
    }

    func testUnknownStateIsKept() throws {
        let m = try decode(PhoneMessage.self, #"{"message_id": "m", "state": "pondering"}"#)
        XCTAssertEqual(m.state, .unknown)
        XCTAssertFalse(m.isSettled)
        XCTAssertEqual(m.answers, [])
    }

    func testSessionListDecodes() throws {
        let list = try decode(SessionList.self, #"{"rev": "ab12", "sessions": [\#(Self.sessionJSON)]}"#)
        XCTAssertEqual(list.rev, "ab12")
        XCTAssertEqual(list.sessions.count, 1)
        let s = list.sessions[0]
        XCTAssertEqual(s.name, "valheim")
        XCTAssertTrue(s.named)
        XCTAssertTrue(s.isOpen)
        XCTAssertEqual(s.unheard, 1)
        XCTAssertFalse(PhoneSession(id: "x", name: "y", state: "ended").isOpen)
        XCTAssertTrue(PhoneSession(id: "x", name: "y", state: "reconnecting").isOpen)
    }

    func testConversationDecodes() throws {
        let c = try decode(Conversation.self, """
        {"rev": "r1", "session": \(Self.sessionJSON), "messages": [\(Self.messageJSON)],
         "permissions": [{"id": "p1", "session": "vox-1", "tool": "Bash", "description": "run", "input_preview": "ls",
                          "created_at": "t"}]}
        """)
        XCTAssertEqual(c.session?.id, "s-1")
        XCTAssertEqual(c.messages.count, 1)
        XCTAssertEqual(c.permissions.map(\.id), ["p1"])
        XCTAssertNotNil(c.message("6F1C2D3E-0000-4000-8000-000000000001"))
    }

    func testConversationWithoutSession() throws {
        let c = try decode(Conversation.self, #"{"rev": "r", "session": null, "messages": [], "permissions": []}"#)
        XCTAssertNil(c.session)
    }

    // MARK: Requests

    func testHeldReads() {
        XCTAssertEqual(api.sessionsRequest().url?.absoluteString, "https://pc.example:8445/v1/phone/sessions")
        let held = api.sessionsRequest(since: "ab12", wait: 50)
        XCTAssertEqual(held.url?.absoluteString, "https://pc.example:8445/v1/phone/sessions?since=ab12&wait=50")
        XCTAssertGreaterThan(held.timeoutInterval, 50)
        XCTAssertEqual(held.value(forHTTPHeaderField: "Authorization"), "Bearer k1")
        let c = api.conversationRequest(sessionID: "s 1", since: "r", wait: 90)
        XCTAssertEqual(c.url?.absoluteString,
                       "https://pc.example:8445/v1/phone/sessions/s%201/conversation?since=r&wait=60")
    }

    func testAudioAndHeard() throws {
        XCTAssertEqual(api.audioRequest(messageID: "m1", n: 2).url?.absoluteString,
                       "https://pc.example:8445/v1/phone/messages/m1/answers/2/audio")
        let heard = api.heardRequest(messageID: "m1", n: 3)
        XCTAssertEqual(heard.httpMethod, "POST")
        XCTAssertEqual(heard.url?.path, "/v1/phone/messages/m1/heard")
        XCTAssertEqual(String(data: heard.httpBody!, encoding: .utf8), #"{"n":3}"#)
        XCTAssertEqual(String(data: api.heardRequest(messageID: "m1", n: nil).httpBody!, encoding: .utf8), "{}")
    }

    func testUploadWithoutScreenshots() {
        let audio = Data("RIFFwav".utf8)
        let r = api.uploadRequest(messageID: "m1", sessionID: "s1", followName: nil, audio: audio, screenshots: [],
                                  boundary: "B")
        XCTAssertEqual(r.httpMethod, "POST")
        XCTAssertEqual(r.url?.path, "/v1/phone/messages")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Content-Type"), "multipart/form-data; boundary=B")
        let expected = [
            "--B", "Content-Disposition: form-data; name=\"message_id\"", "", "m1",
            "--B", "Content-Disposition: form-data; name=\"session_id\"", "", "s1",
            "--B", "Content-Disposition: form-data; name=\"audio\"; filename=\"ask.wav\"", "Content-Type: audio/wav", "",
            "RIFFwav",
            "--B--", "",
        ].joined(separator: "\r\n")
        XCTAssertEqual(String(data: r.httpBody!, encoding: .utf8), expected)
    }

    func testUploadWithTwoScreenshots() {
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        let jpg = Data([0xFF, 0xD8, 0xFF, 0xE0])
        let body = PhoneAPI.multipart(boundary: "B", messageID: "m1", sessionID: "s1", followName: "valheim",
                                      audio: Data("A".utf8), screenshots: [png, jpg])
        var expected = Data()
        func add(_ s: String) { expected.append(Data(s.utf8)) }
        add("--B\r\nContent-Disposition: form-data; name=\"message_id\"\r\n\r\nm1\r\n")
        add("--B\r\nContent-Disposition: form-data; name=\"session_id\"\r\n\r\ns1\r\n")
        add("--B\r\nContent-Disposition: form-data; name=\"follow_name\"\r\n\r\nvalheim\r\n")
        add("--B\r\nContent-Disposition: form-data; name=\"audio\"; filename=\"ask.wav\"\r\nContent-Type: audio/wav\r\n\r\nA\r\n")
        add("--B\r\nContent-Disposition: form-data; name=\"screenshot\"; filename=\"shot-1.png\"\r\nContent-Type: image/png\r\n\r\n")
        expected.append(png)
        add("\r\n--B\r\nContent-Disposition: form-data; name=\"screenshot\"; filename=\"shot-2.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n")
        expected.append(jpg)
        add("\r\n--B--\r\n")
        XCTAssertEqual(body, expected)
    }

    // MARK: Errors

    private func err(_ status: Int, _ json: String = "{}") -> PhoneError? {
        if case .failure(let e) = PhoneAPI.decode(PhoneMessage.self, status: status, data: Data(json.utf8)) { return e }
        return nil
    }

    func testErrorMapping() {
        XCTAssertEqual(err(409, #"{"error": "session_closed"}"#), .sessionClosed)
        XCTAssertEqual(err(413, #"{"error": "too_large"}"#), .tooLarge)
        XCTAssertEqual(err(503, #"{"error": "voice_off"}"#), .voiceOff)
        XCTAssertEqual(err(503, #"{"error": "speech_failed"}"#), .speechFailed)
        XCTAssertEqual(err(400, #"{"error": "bad_audio"}"#), .badAudio)
        XCTAssertEqual(err(400, #"{"error": "bad_request", "detail": "no audio"}"#), .badRequest("no audio"))
        XCTAssertEqual(err(500, #"{"error": "save_failed"}"#), .saveFailed)
        XCTAssertEqual(err(401), .unauthorized)
        XCTAssertEqual(err(403), .forbidden)
        XCTAssertEqual(err(404), .notFound)
        XCTAssertEqual(err(502, "not json"), .server(502))
        XCTAssertEqual(err(200, "not json"), .badReply)
    }

    func testBothSuccessCodesDecode() {
        for status in [200, 202] {
            guard case .success(let m) = PhoneAPI.decode(PhoneMessage.self, status: status,
                                                        data: Data(Self.messageJSON.utf8)) else {
                return XCTFail("\(status)")
            }
            XCTAssertEqual(m.questionID, "a1b2c3")
        }
    }

    func testWhichErrorsOfferSendAgain() {
        XCTAssertTrue(PhoneError.unreachable("x").offersSendAgain)
        XCTAssertTrue(PhoneError.voiceOff.offersSendAgain)
        XCTAssertTrue(PhoneError.server(502).offersSendAgain)
        XCTAssertFalse(PhoneError.sessionClosed.offersSendAgain)
        XCTAssertFalse(PhoneError.tooLarge.offersSendAgain)
        XCTAssertFalse(PhoneError.badAudio.offersSendAgain)
        XCTAssertFalse(PhoneError.unauthorized.offersSendAgain)
    }

    // MARK: Colors and images

    func testColorsAreStable() {
        XCTAssertEqual(SessionColor.fnv1a(""), 2_166_136_261)
        XCTAssertEqual(SessionColor.fnv1a("a"), 0xE40C_292C)
        XCTAssertEqual(SessionColor.index(for: "Valheim"), SessionColor.index(for: "valheim"))
        XCTAssertEqual(SessionColor.index(for: "gta"), SessionColor.index(for: "gta"))
    }

    func testColorsSpreadOverThePalette() {
        let names = (1 ... 64).map { "session-\($0)" }
        let used = Set(names.map { SessionColor.index(for: $0) })
        XCTAssertGreaterThanOrEqual(used.count, SessionColor.count - 1)
        XCTAssertTrue(names.allSatisfy { (0 ..< SessionColor.count).contains(SessionColor.index(for: $0)) })
    }

    func testImageKinds() {
        XCTAssertEqual(ImageKind(Data([0xFF, 0xD8, 0xFF, 0xDB])), .jpeg)
        XCTAssertEqual(ImageKind(Data([0x89, 0x50])), .png)
        XCTAssertEqual(ImageKind(Data()), .png)
    }

    // MARK: Following a question

    private func message(_ state: String, answers: [Int], failure: String? = nil) -> PhoneMessage {
        let list = answers.map { #"{"n": \#($0), "text": "t"}"# }.joined(separator: ",")
        let f = failure.map { "\"\($0)\"" } ?? "null"
        return try! decode(PhoneMessage.self,
                           #"{"message_id": "m1", "state": "\#(state)", "failure": \#(f), "answers": [\#(list)]}"#)
    }

    func testAnswersQueueOnceInOrder() {
        var q = AnswerQueue(messageID: "M1")
        XCTAssertFalse(q.update(message("delivered", answers: [])))
        XCTAssertTrue(q.update(message("delivered", answers: [1])))
        XCTAssertFalse(q.update(message("delivered", answers: [1])))
        XCTAssertEqual(q.next(), 1)
        XCTAssertTrue(q.update(message("delivered", answers: [1, 2, 3])))
        XCTAssertEqual(q.waiting, [2, 3])
        XCTAssertFalse(q.isDone)
        XCTAssertFalse(q.update(message("answered", answers: [1, 2, 3])))
        XCTAssertFalse(q.isDone)
        XCTAssertEqual(q.next(), 2)
        XCTAssertEqual(q.next(), 3)
        XCTAssertNil(q.next())
        XCTAssertTrue(q.isDone)
        XCTAssertNil(q.failure)
    }

    func testFailureSettles() {
        var q = AnswerQueue(messageID: "m1")
        _ = q.update(message("failed", answers: [], failure: "recognition_failed"))
        XCTAssertTrue(q.isDone)
        XCTAssertEqual(q.failure, "recognition_failed")
        XCTAssertEqual(PhoneMessage.failureLabel(q.failure), "Didn't catch that")
    }

    func testACutOffAnswerPlaysAgainFirst() {
        var q = AnswerQueue(messageID: "m1")
        _ = q.update(message("delivered", answers: [1, 2]))
        XCTAssertEqual(q.next(), 1)
        q.putBack(1)
        q.putBack(1)
        XCTAssertEqual(q.waiting, [1, 2])
        _ = q.update(message("delivered", answers: [1, 2, 3]))
        XCTAssertEqual(q.waiting, [1, 2, 3])
    }

    func testPassingProblemsGetOneMoreTry() {
        XCTAssertTrue(PhoneError.unreachable("x").worthOneMoreTry)
        XCTAssertTrue(PhoneError.speechFailed.worthOneMoreTry)
        XCTAssertFalse(PhoneError.voiceOff.worthOneMoreTry)
        XCTAssertFalse(PhoneError.notFound.worthOneMoreTry)
    }

    func testOtherMessagesAreIgnored() {
        var q = AnswerQueue(messageID: "other")
        XCTAssertFalse(q.update(message("answered", answers: [1])))
        XCTAssertFalse(q.isDone)
    }
}
