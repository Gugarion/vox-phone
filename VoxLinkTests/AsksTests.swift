import XCTest

final class AsksTests: XCTestCase {
    private let api = AskAPI(base: URL(string: "https://pc.example.ts.net:8445/")!, key: "secret", device: "phone")

    private func json(_ s: String) -> Data { Data(s.utf8) }

    private func body(_ r: URLRequest) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: r.httpBody ?? Data())) as? [String: Any] ?? [:]
    }

    private let askJSON = """
    {"id": "k3f9a2", "state": "open", "project": "vox", "machine": "pc1", "session_id": "s1",
     "session_name": "voice-links", "question": "Ship it?", "context": "Tests pass.",
     "options": [{"label": "Yes", "description": "go", "recommended": true}, {"label": "No"}],
     "created_at": "2026-12-18T22:44:00Z", "waiter_seen_at": "2026-12-18T22:45:00Z", "waiting": true,
     "answer": null, "closed_at": null, "closed_by": null}
    """

    func testCardsDecodeBothKindsAndSkipUnknown() throws {
        let data = json("""
        {"waiting": [
          {"kind": "ask", "ask": \(askJSON)},
          {"kind": "permission", "permission": {"id": "abc.req1", "session": "lane", "tool": "Bash",
            "description": "run tests", "input_preview": "", "created_at": "2026-12-18T22:46:00.123Z"}},
          {"kind": "something-new", "x": 1}
        ], "recent": []}
        """)
        let cards = try AskAPI.decode(CardsResponse.self, status: 200, data: data).get()
        XCTAssertEqual(cards.waiting.count, 3)
        XCTAssertEqual(cards.shownWaiting.count, 2)
        guard case .ask(let ask) = cards.waiting[0] else { return XCTFail("first card is not an ask") }
        XCTAssertEqual(ask.sessionName, "voice-links")
        XCTAssertEqual(ask.options.count, 2)
        XCTAssertEqual(ask.options[0].recommended, true)
        XCTAssertNil(ask.options[1].recommended)
        XCTAssertTrue(ask.waiting)
        guard case .permission(let p) = cards.waiting[1] else { return XCTFail("second card is not a permission") }
        XCTAssertEqual(p.id, "abc.req1")
        XCTAssertEqual(p.tool, "Bash")
    }

    func testAnsweredAskDecodes() throws {
        let data = json("""
        {"id": "a1b2c3", "state": "answered", "question": "Q", "options": [],
         "answer": {"text": "Yes", "option": 0, "device": "phone", "spoken": false, "at": "2026-12-18T22:50:00Z"},
         "closed_at": "2026-12-18T22:50:00Z", "closed_by": "phone"}
        """)
        let ask = try AskAPI.decode(Ask.self, status: 200, data: data).get()
        XCTAssertEqual(ask.answer?.option, 0)
        XCTAssertEqual(ask.closedBy, "phone")
        XCTAssertEqual(ask.project, "")
    }

    func testErrorsMap() {
        XCTAssertEqual(AskAPI.decode(Ask.self, status: 401, data: json(#"{"error":"unauthorized"}"#)).failure,
                       .unauthorized)
        XCTAssertEqual(AskAPI.decode(Ask.self, status: 409,
                                     data: json(#"{"error":"already_closed","state":"answered","by":"pc","at":"x"}"#))
                           .failure, .alreadyClosed(state: "answered", by: "pc", at: "x"))
        XCTAssertEqual(AskAPI.decode(Ask.self, status: 409, data: json(#"{"error":"session_unreachable"}"#)).failure,
                       .sessionUnreachable)
        XCTAssertEqual(AskAPI.decode(Ask.self, status: 400, data: json(#"{"error":"bad_request","detail":"label"}"#))
                           .failure, .badRequest("label"))
        XCTAssertEqual(AskAPI.decode(Ask.self, status: 500, data: Data()).failure, .server(500))
        XCTAssertEqual(AskAPI.decode(Ask.self, status: 200, data: json("not json")).failure, .badReply)
    }

    func testAnswerWithOptionAlwaysSendsLabel() {
        let r = api.answerRequest(askID: "k3f9a2", text: nil, option: 1, label: "No", spoken: false)
        XCTAssertEqual(r.httpMethod, "POST")
        XCTAssertEqual(r.url?.absoluteString, "https://pc.example.ts.net:8445/v1/asks/k3f9a2/answer")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer secret")
        let b = body(r)
        XCTAssertEqual(b["option"] as? Int, 1)
        XCTAssertEqual(b["label"] as? String, "No")
        XCTAssertEqual(b["device"] as? String, "phone")
        XCTAssertNil(b["text"])
    }

    func testAnswerWithTextOnly() {
        let b = body(api.answerRequest(askID: "k3f9a2", text: "Do the second", option: nil, label: nil, spoken: true))
        XCTAssertEqual(b["text"] as? String, "Do the second")
        XCTAssertEqual(b["spoken"] as? Bool, true)
        XCTAssertNil(b["option"])
        XCTAssertNil(b["label"])
    }

    func testVerdictAndDropAndHealth() {
        let v = api.verdictRequest(permissionID: "abc.req/1", allow: true)
        XCTAssertEqual(v.url?.absoluteString, "https://pc.example.ts.net:8445/v1/permissions/abc.req%2F1/verdict")
        XCTAssertEqual(body(v)["behavior"] as? String, "allow")
        XCTAssertEqual(body(api.verdictRequest(permissionID: "x", allow: false))["behavior"] as? String, "deny")
        XCTAssertEqual(body(api.dropRequest(askID: "k3f9a2"))["device"] as? String, "phone")
        let h = api.healthRequest()
        XCTAssertNil(h.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(api.cardsRequest().url?.absoluteString, "https://pc.example.ts.net:8445/v1/cards")
    }

    func testPairingFromQRLink() throws {
        let p = try Pairing.parse(" https://pc1.example.ts.net:8445/#k=AbC-_x9&d=phone \n").get()
        XCTAssertEqual(p.base.absoluteString, "https://pc1.example.ts.net:8445/")
        XCTAssertEqual(p.key, "AbC-_x9")
        XCTAssertEqual(p.device, "phone")
        XCTAssertEqual(try Pairing.parse("https://pc.ts.net/#k=abc").get().device, "phone")
    }

    func testPairingRefusals() {
        XCTAssertEqual(Pairing.parse("hello").failure, .notALink)
        XCTAssertEqual(Pairing.parse("http://pc.ts.net:8766/#k=abc").failure, .notHTTPS)
        XCTAssertEqual(Pairing.parse("https://pc.ts.net:8445/").failure, .noKey)
        XCTAssertEqual(Pairing.parse("https://pc.ts.net:8445/#k=abc&d=Phone!").failure, .badDevice)
    }

    func testLocalTimes() {
        let saved = LocalTime.zone
        LocalTime.zone = TimeZone(secondsFromGMT: -7 * 3600)!
        defer { LocalTime.zone = saved }
        let now = LocalTime.date("2026-12-18T23:00:00Z")!
        XCTAssertEqual(LocalTime.clock("2026-12-18T22:44:00Z", now: now), "3:44 PM")
        XCTAssertEqual(LocalTime.clock("2026-12-17T22:44:00.5Z", now: now), "Dec 17, 3:44 PM")
        XCTAssertEqual(LocalTime.age("2026-12-18T22:59:30Z", now: now), "just now")
        XCTAssertEqual(LocalTime.age("2026-12-18T22:44:00Z", now: now), "16 min")
        XCTAssertEqual(LocalTime.age("2026-12-16T22:00:00Z", now: now), "2 days")
        XCTAssertNil(LocalTime.clock("yesterday", now: now))
    }
}

private extension Result {
    var failure: Failure? {
        if case .failure(let e) = self { return e }
        return nil
    }
}
