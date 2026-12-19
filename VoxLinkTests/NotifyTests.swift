import XCTest

final class NotifyTests: XCTestCase {
    private let api = NotifyAPI(base: URL(string: "https://pc.example:8445/")!, key: "k1")
    private let messageID = "6F1C2D3E-0000-4000-8000-000000000001"

    private func json(_ r: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(r.httpBody)) as? [String: Any])
    }

    // MARK: Item IDs

    func testItemIDsAreLowercaseAndFitTheCollapseID() {
        XCTAssertEqual(NotifyIDs.ask("A1B2C3"), "a-a1b2c3")
        XCTAssertEqual(NotifyIDs.answer(messageID: messageID, n: 2), "m-6f1c2d3e-0000-4000-8000-000000000001-2")
        XCTAssertEqual(NotifyIDs.failed(messageID: messageID), "f-6f1c2d3e-0000-4000-8000-000000000001")
        XCTAssertLessThanOrEqual(NotifyIDs.answer(messageID: messageID, n: 999).utf8.count, 64)
    }

    func testArrivalsMapToTheirItems() {
        XCTAssertEqual(NotifyIDs.of(.answer(messageID: messageID, n: 3)), "m-6f1c2d3e-0000-4000-8000-000000000001-3")
        XCTAssertEqual(NotifyIDs.of(.failed(messageID: messageID, failure: "interrupted")),
                       "f-6f1c2d3e-0000-4000-8000-000000000001")
    }

    func testOnlyTheRoutersShapesAreValid() {
        for good in ["a-a1b2c3", "p-0123abcd", "m-6f1c2d3e-0000-4000-8000-000000000001-12", "f-abc"] {
            XCTAssertTrue(NotifyIDs.isValid(good), good)
        }
        for bad in ["", "a-", "x-123", "a-A1B2", "a-../x", "a-1 2", "m-" + String(repeating: "a", count: 63)] {
            XCTAssertFalse(NotifyIDs.isValid(bad), bad)
        }
    }

    // MARK: Payload

    func testPayloadReadsKindIDAndGo() {
        let info: [AnyHashable: Any] = [
            "aps": ["alert": ["title": "Question waiting", "body": "Open Vox Link to see it."]],
            "vox": ["k": "permission", "id": "p-0123abcd"],
            "go": ["tab": "waiting", "card": "vox-1.req7"],
        ]
        let p = NotifyPayload(userInfo: info)
        XCTAssertEqual(p.kind, .permission)
        XCTAssertEqual(p.itemID, "p-0123abcd")
        XCTAssertEqual(p.go, NotifyGo(tab: "waiting", card: "vox-1.req7"))
        XCTAssertTrue(p.isVox)
    }

    func testPayloadWithoutVoxOrWithABadIDIsNotOurs() {
        XCTAssertFalse(NotifyPayload(userInfo: ["aps": [:]]).isVox)
        let bad = NotifyPayload(userInfo: ["vox": ["k": "ask", "id": "a-../../v1/asks"]])
        XCTAssertNil(bad.itemID)
        XCTAssertEqual(bad.kind, .ask)
        XCTAssertNil(NotifyPayload(userInfo: ["vox": ["k": "later-kind", "id": "a-abc"]]).kind)
    }

    func testGoRoundTripsThroughUserInfo() {
        let go = NotifyGo(tab: "talk", session: "s-1", message: "m1")
        XCTAssertEqual(NotifyGo(userInfo: go.userInfo), go)
        XCTAssertEqual(go.userInfo, ["tab": "talk", "session": "s-1", "message": "m1"])
        XCTAssertNil(NotifyGo(userInfo: ["card": "x"]))
        XCTAssertNil(NotifyGo(userInfo: nil))
    }

    // MARK: Item read

    static let itemJSON = """
    {"id": "a-a1b2c3", "kind": "ask", "open": false, "title": "valheim asks",
     "body": "Answered on phone at 3:44 PM. Which bow?", "thread": "valheim",
     "go": {"tab": "waiting", "card": "a1b2c3"}, "later": 1}
    """

    func testItemDecodes() throws {
        let item = try XCTUnwrap(NotifyRules.item(status: 200, data: Data(Self.itemJSON.utf8), asked: "a-a1b2c3"))
        XCTAssertEqual(item.kind, .ask)
        XCTAssertFalse(item.open)
        XCTAssertEqual(item.title, "valheim asks")
        XCTAssertEqual(item.thread, "valheim")
        XCTAssertEqual(item.go, NotifyGo(tab: "waiting", card: "a1b2c3"))
    }

    func testItemReadFallsBackOnAnythingElse() {
        let data = Data(Self.itemJSON.utf8)
        XCTAssertNil(NotifyRules.item(status: 404, data: data, asked: "a-a1b2c3"))
        XCTAssertNil(NotifyRules.item(status: -1, data: Data(), asked: "a-a1b2c3"))
        XCTAssertNil(NotifyRules.item(status: 200, data: data, asked: "a-ffffff"), "another item's text never shows")
        XCTAssertNil(NotifyRules.item(status: 200, data: Data("{}".utf8), asked: "a-a1b2c3"))
        let unknownKind = Self.itemJSON.replacingOccurrences(of: "\"ask\"", with: "\"poll\"")
        XCTAssertNil(NotifyRules.item(status: 200, data: Data(unknownKind.utf8), asked: "a-a1b2c3"))
    }

    func testFallbackTitlesMatchThePush() {
        XCTAssertEqual(NotifyKind.ask.fallbackTitle, "Question waiting")
        XCTAssertEqual(NotifyKind.permission.fallbackTitle, "Question waiting")
        XCTAssertEqual(NotifyKind.answer.fallbackTitle, "New answer")
        XCTAssertEqual(NotifyKind.failed.fallbackTitle, "Question failed")
    }

    // MARK: Requests

    func testRegisterRequest() throws {
        let r = api.registerRequest(token: Data([0x0A, 0xFF, 0x01]), env: "production", device: "phone")
        XCTAssertEqual(r.httpMethod, "POST")
        XCTAssertEqual(r.url?.absoluteString, "https://pc.example:8445/v1/notify/device")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer k1")
        let body = try json(r)
        XCTAssertEqual(body["token"] as? String, "0aff01")
        XCTAssertEqual(body["env"] as? String, "production")
        XCTAssertEqual(body["device"] as? String, "phone")
        XCTAssertEqual(try json(api.registerRequest(token: Data([1]), env: "sandbox", device: "p"))["env"] as? String,
                       "sandbox")
        XCTAssertEqual(try json(api.registerRequest(token: Data([1]), env: "odd", device: "p"))["env"] as? String,
                       "production")
    }

    func testUnregisterAndItemRequests() {
        let d = api.unregisterRequest()
        XCTAssertEqual(d.httpMethod, "DELETE")
        XCTAssertEqual(d.url?.absoluteString, "https://pc.example:8445/v1/notify/device")
        let i = api.itemRequest("m-abc-2")
        XCTAssertEqual(i.httpMethod, "GET")
        XCTAssertEqual(i.url?.absoluteString, "https://pc.example:8445/v1/notify/items/m-abc-2")
        XCTAssertEqual(i.timeoutInterval, 8)
        XCTAssertEqual(i.value(forHTTPHeaderField: "Authorization"), "Bearer k1")
    }

    func testSeenGoesInBatchesOfTwentyAndDropsBadIDs() throws {
        let ids = (1 ... 45).map { "m-abc-\($0)" } + ["bad id"]
        let requests = api.seenRequests(ids)
        XCTAssertEqual(requests.count, 3)
        XCTAssertEqual(requests[0].url?.absoluteString, "https://pc.example:8445/v1/notify/seen")
        XCTAssertEqual(try json(requests[0])["items"] as? [String], Array(ids[0 ..< 20]))
        XCTAssertEqual(try json(requests[2])["items"] as? [String], Array(ids[40 ..< 45]))
        XCTAssertTrue(api.seenRequests([]).isEmpty)
    }

    // MARK: Rules

    func testRegisterReplyGivesTheSettingsLine() {
        XCTAssertEqual(NotifyRules.status(registerStatus: 200, data: Data(#"{"push": true}"#.utf8)), .on)
        XCTAssertEqual(NotifyRules.status(registerStatus: 200, data: Data(#"{"push": false}"#.utf8)), .pcCantSend)
        XCTAssertEqual(NotifyRules.status(registerStatus: 404, data: Data()), .pcCantSend, "an older router")
        XCTAssertEqual(NotifyRules.status(registerStatus: -1, data: Data()), .unreachable)
        XCTAssertEqual(NotifyRules.status(registerStatus: 500, data: Data()), .unreachable)
        XCTAssertEqual(PushStatus.on.line, "Notifications on")
        XCTAssertEqual(PushStatus.offInSettings.line, "Off in iOS Settings")
        XCTAssertEqual(PushStatus.pcCantSend.line, "The PC can't send yet")
    }

    func testTokenHex() {
        XCTAssertEqual(NotifyRules.hex(Data([0x00, 0xAB, 0x10])), "00ab10")
    }

    func testCardIDForATap() {
        XCTAssertEqual(NotifyRules.cardID(kind: .ask, card: "a1b2c3"), "ask:a1b2c3")
        XCTAssertEqual(NotifyRules.cardID(kind: .permission, card: "vox-1.req7"), "perm:vox-1.req7")
        XCTAssertEqual(NotifyRules.fallbackTab(.answer), "talk")
        XCTAssertEqual(NotifyRules.fallbackTab(.failed), "talk")
        XCTAssertEqual(NotifyRules.fallbackTab(.ask), "waiting")
        XCTAssertEqual(NotifyRules.fallbackTab(nil), "waiting")
    }

    func testInFrontShowsAsksAlwaysAndHidesTheConversationOnScreen() {
        let ask = NotifyPayload(kind: .ask, itemID: "a-abc")
        XCTAssertEqual(NotifyRules.inFront(ask, talkOnScreen: true, selectedSession: "s-1"), .bannerWithSound)
        let answer = NotifyPayload(kind: .answer, itemID: "m-abc-1", go: NotifyGo(tab: "talk", session: "s-1"))
        XCTAssertEqual(NotifyRules.inFront(answer, talkOnScreen: true, selectedSession: "s-1"), .none)
        XCTAssertEqual(NotifyRules.inFront(answer, talkOnScreen: false, selectedSession: "s-1"), .banner)
        XCTAssertEqual(NotifyRules.inFront(answer, talkOnScreen: true, selectedSession: "s-2"), .banner)
        let unread = NotifyPayload(kind: .failed, itemID: "f-abc")
        XCTAssertEqual(NotifyRules.inFront(unread, talkOnScreen: true, selectedSession: "s-1"), .banner)
        XCTAssertEqual(NotifyRules.inFront(NotifyPayload(kind: nil, itemID: nil), talkOnScreen: true,
                                           selectedSession: nil), .banner)
    }
}
