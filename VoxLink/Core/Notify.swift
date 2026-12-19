import Foundation

// Notifications (vox record 0010). A push carries only an item ID; the notification extension reads the text from the
// PC, and the app uses the same read when the extension couldn't. The contract is the vox repo's protocol/http.md,
// section Notifications. Shared by the app and the extension, so it imports only Foundation.

enum NotifyKind: String, Equatable, Sendable {
    case ask, permission, answer, failed

    /// What shows when the PC can't be read: the push's own title.
    var fallbackTitle: String {
        switch self {
        case .ask, .permission: return "Question waiting"
        case .answer: return "New answer"
        case .failed: return "Question failed"
        }
    }

    /// Asks and permission requests wait for Jason; answers and failures are news.
    var waitsForAnswer: Bool { self == .ask || self == .permission }
}

/// Item IDs, which are also the push's collapse ID and so the notification's identifier on the phone.
enum NotifyIDs {
    static func ask(_ askID: String) -> String { "a-" + askID.lowercased() }
    static func answer(messageID: String, n: Int) -> String { "m-\(messageID.lowercased())-\(n)" }
    static func failed(messageID: String) -> String { "f-" + messageID.lowercased() }

    /// The router's shapes: a known prefix, then a-z, 0-9 and -, at most 64 bytes. Anything else isn't read.
    static func isValid(_ id: String) -> Bool {
        guard id.utf8.count <= 64, id.count > 2, ["a-", "p-", "m-", "f-"].contains(String(id.prefix(2))) else {
            return false
        }
        return id.allSatisfy { ("a" ... "z").contains($0) || ("0" ... "9").contains($0) || $0 == "-" }
    }
}

/// Where a tap goes: a card on the Waiting tab, or a message in a session's conversation.
struct NotifyGo: Codable, Equatable, Sendable {
    var tab: String
    var card: String?
    var session: String?
    var message: String?

    var isWaiting: Bool { tab == "waiting" }
    var isTalk: Bool { tab == "talk" }

    /// As kept in a notification's userInfo (property-list values only).
    var userInfo: [String: String] {
        var d = ["tab": tab]
        if let card { d["card"] = card }
        if let session { d["session"] = session }
        if let message { d["message"] = message }
        return d
    }

    init(tab: String, card: String? = nil, session: String? = nil, message: String? = nil) {
        self.tab = tab
        self.card = card
        self.session = session
        self.message = message
    }

    init?(userInfo value: Any?) {
        guard let d = value as? [String: Any], let tab = d["tab"] as? String else { return nil }
        self.init(tab: tab, card: d["card"] as? String, session: d["session"] as? String,
                  message: d["message"] as? String)
    }
}

/// What a notification's userInfo says, read once so it can cross to the main actor.
struct NotifyPayload: Equatable, Sendable {
    var kind: NotifyKind?
    var itemID: String?
    /// Set by the extension when it could read the item.
    var go: NotifyGo?

    init(kind: NotifyKind?, itemID: String?, go: NotifyGo? = nil) {
        self.kind = kind
        self.itemID = itemID
        self.go = go
    }

    /// `{"aps": ..., "vox": {"k": kind, "id": item}, "go": {...}}`.
    init(userInfo: [AnyHashable: Any]) {
        let vox = userInfo["vox"] as? [String: Any]
        kind = (vox?["k"] as? String).flatMap(NotifyKind.init(rawValue:))
        itemID = (vox?["id"] as? String).flatMap { NotifyIDs.isValid($0) ? $0 : nil }
        go = NotifyGo(userInfo: userInfo["go"])
    }

    var isVox: Bool { itemID != nil }
}

/// The item read's reply.
struct NotifyItem: Decodable, Equatable {
    var id: String
    var kind: NotifyKind
    var open: Bool
    var title: String
    var body: String
    var thread: String
    var go: NotifyGo

    enum CodingKeys: String, CodingKey { case id, kind, open, title, body, thread, go }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        guard let k = NotifyKind(rawValue: try c.decode(String.self, forKey: .kind)) else {
            throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "unknown kind")
        }
        kind = k
        open = try c.decodeIfPresent(Bool.self, forKey: .open) ?? true
        title = try c.decode(String.self, forKey: .title)
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        thread = try c.decodeIfPresent(String.self, forKey: .thread) ?? ""
        go = try c.decode(NotifyGo.self, forKey: .go)
    }
}

/// The line Settings shows.
enum PushStatus: Equatable {
    case unknown, on, offInSettings, pcCantSend, unreachable

    var line: String {
        switch self {
        case .unknown: return "Checking…"
        case .on: return "Notifications on"
        case .offInSettings: return "Off in iOS Settings"
        case .pcCantSend: return "The PC can't send yet"
        case .unreachable: return "Can't reach the PC to turn them on"
        }
    }
}

enum NotifyRules {
    /// The Waiting list's card ID for a tap: asks are `ask:<id>`, permission requests `perm:<session key>.<request id>`.
    static func cardID(kind: NotifyKind?, card: String) -> String {
        kind == .permission ? "perm:" + card : "ask:" + card
    }

    /// The tab when the extension couldn't read the item and neither can the app.
    static func fallbackTab(_ kind: NotifyKind?) -> String {
        switch kind {
        case .answer, .failed: return "talk"
        default: return "waiting"
        }
    }

    enum Show: Equatable { case none, banner, bannerWithSound }

    /// How a notification shows while the app is in front: answers and failures of the conversation on screen show
    /// nothing, since the screen shows them; asks and permissions always sound.
    static func inFront(_ p: NotifyPayload, talkOnScreen: Bool, selectedSession: String?) -> Show {
        guard p.isVox else { return .banner }
        if let kind = p.kind, kind.waitsForAnswer { return .bannerWithSound }
        if talkOnScreen, let s = p.go?.session, s == selectedSession { return .none }
        return .banner
    }

    /// Hex of the APNs device token, lowercase as the router wants it.
    static func hex(_ token: Data) -> String { token.map { String(format: "%02x", $0) }.joined() }

    /// The router answers `{"push": bool}`; an older router has no such route (404) and can't send either.
    static func status(registerStatus status: Int, data: Data) -> PushStatus {
        struct Reply: Decodable { var push: Bool }
        if status == 404 { return .pcCantSend }
        guard (200 ..< 300).contains(status), let r = try? JSONDecoder().decode(Reply.self, from: data) else {
            return .unreachable
        }
        return r.push ? .on : .pcCantSend
    }

    /// The item read's reply, or nil for anything that isn't a 200 with the item asked for.
    static func item(status: Int, data: Data, asked id: String) -> NotifyItem? {
        guard status == 200, let item = try? JSONDecoder().decode(NotifyItem.self, from: data), item.id == id else {
            return nil
        }
        return item
    }
}

/// Builds the notification requests. Pure, so the tests can check them without a network.
struct NotifyAPI {
    let base: URL
    let key: String

    /// The extension has about 30 s in all; the read gets 8.
    static let itemTimeout: TimeInterval = 8
    /// The router takes at most 20 IDs per "seen".
    static let seenLimit = 20

    func registerRequest(token: Data, env: String, device: String) -> URLRequest {
        request("POST", "v1/notify/device",
                body: ["token": NotifyRules.hex(token), "env": env == "sandbox" ? "sandbox" : "production",
                       "device": device])
    }

    func unregisterRequest() -> URLRequest { request("DELETE", "v1/notify/device") }

    /// One request per 20 IDs.
    func seenRequests(_ items: [String]) -> [URLRequest] {
        let valid = items.filter(NotifyIDs.isValid)
        return stride(from: 0, to: valid.count, by: Self.seenLimit).map {
            request("POST", "v1/notify/seen", body: ["items": Array(valid[$0 ..< min($0 + Self.seenLimit, valid.count)])])
        }
    }

    func itemRequest(_ id: String) -> URLRequest {
        request("GET", "v1/notify/items/" + id, timeout: Self.itemTimeout)
    }

    private func request(_ method: String, _ path: String, body: [String: Any]? = nil,
                         timeout: TimeInterval = 10) -> URLRequest {
        var root = base.absoluteString
        while root.hasSuffix("/") { root.removeLast() }
        let url = URL(string: root + "/" + path) ?? base
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        r.httpMethod = method
        r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        }
        return r
    }
}
