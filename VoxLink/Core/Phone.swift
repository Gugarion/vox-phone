import Foundation

// The router's phone routes, as the app sees them: voice messages in, answers back as text and speech.
// The contract is the vox repo's protocol/http.md, section "Phone".

struct PhoneAnswer: Decodable, Equatable {
    var n: Int
    var text: String
    /// "reply" (the session answered this question) or "turn_end" (the turn's last message stood in).
    var source: String
    var heard: Bool
    var at: String

    enum CodingKeys: String, CodingKey { case n, text, source, heard, at }

    init(n: Int, text: String, source: String = "reply", heard: Bool = false, at: String = "") {
        self.n = n
        self.text = text
        self.source = source
        self.heard = heard
        self.at = at
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        n = try c.decode(Int.self, forKey: .n)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? "reply"
        heard = try c.decodeIfPresent(Bool.self, forKey: .heard) ?? false
        at = try c.decodeIfPresent(String.self, forKey: .at) ?? ""
    }
}

/// One spoken question and what came back.
struct PhoneMessage: Decodable, Equatable, Identifiable {
    enum State: String { case received, delivered, answered, failed, unknown }

    var messageID: String
    var questionID: String
    var sessionID: String
    var sessionKey: String
    var stateText: String
    var failure: String?
    var errorType: String?
    var heardText: String?
    var screenshots: Int
    var answers: [PhoneAnswer]
    var with: String?
    var cutShort: String?
    var createdAt: String
    var recognizedAt: String?
    var deliveredAt: String?
    var settledAt: String?

    var id: String { messageID }
    var state: State { State(rawValue: stateText) ?? .unknown }
    /// Answered and failed are final; anything else may still change.
    var isSettled: Bool { state == .answered || state == .failed }

    enum CodingKeys: String, CodingKey {
        case failure, screenshots, answers, with
        case messageID = "message_id"
        case questionID = "question_id"
        case sessionID = "session_id"
        case sessionKey = "session_key"
        case stateText = "state"
        case errorType = "error_type"
        case heardText = "heard_text"
        case cutShort = "cut_short"
        case createdAt = "created_at"
        case recognizedAt = "recognized_at"
        case deliveredAt = "delivered_at"
        case settledAt = "settled_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        messageID = try c.decode(String.self, forKey: .messageID)
        questionID = try c.decodeIfPresent(String.self, forKey: .questionID) ?? ""
        sessionID = try c.decodeIfPresent(String.self, forKey: .sessionID) ?? ""
        sessionKey = try c.decodeIfPresent(String.self, forKey: .sessionKey) ?? ""
        stateText = try c.decode(String.self, forKey: .stateText)
        failure = try c.decodeIfPresent(String.self, forKey: .failure)
        errorType = try c.decodeIfPresent(String.self, forKey: .errorType)
        heardText = try c.decodeIfPresent(String.self, forKey: .heardText)
        screenshots = try c.decodeIfPresent(Int.self, forKey: .screenshots) ?? 0
        answers = try c.decodeIfPresent([PhoneAnswer].self, forKey: .answers) ?? []
        with = try c.decodeIfPresent(String.self, forKey: .with)
        cutShort = try c.decodeIfPresent(String.self, forKey: .cutShort)
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
        recognizedAt = try c.decodeIfPresent(String.self, forKey: .recognizedAt)
        deliveredAt = try c.decodeIfPresent(String.self, forKey: .deliveredAt)
        settledAt = try c.decodeIfPresent(String.self, forKey: .settledAt)
    }
}

/// A session the phone can talk to, as the list gives it.
struct PhoneSession: Decodable, Equatable, Identifiable {
    var id: String
    var key: String
    var name: String
    /// The name was given at launch, so a relaunch under the same name is the same conversation.
    var named: Bool
    var startedAt: String
    /// "live", "reconnecting" or "ended".
    var state: String
    var unheard: Int

    var isOpen: Bool { state == "live" || state == "reconnecting" }

    enum CodingKeys: String, CodingKey {
        case id, key, name, named, state, unheard
        case startedAt = "started_at"
    }

    init(id: String, key: String = "", name: String, named: Bool = false, startedAt: String = "",
         state: String = "live", unheard: Int = 0) {
        self.id = id
        self.key = key
        self.name = name
        self.named = named
        self.startedAt = startedAt
        self.state = state
        self.unheard = unheard
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        key = try c.decodeIfPresent(String.self, forKey: .key) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        named = try c.decodeIfPresent(Bool.self, forKey: .named) ?? false
        startedAt = try c.decodeIfPresent(String.self, forKey: .startedAt) ?? ""
        state = try c.decodeIfPresent(String.self, forKey: .state) ?? "live"
        unheard = try c.decodeIfPresent(Int.self, forKey: .unheard) ?? 0
    }
}

struct SessionList: Decodable, Equatable {
    var rev: String
    var sessions: [PhoneSession]
}

struct Conversation: Decodable, Equatable {
    var rev: String
    /// Missing only in the moment between a session ending and its last message going.
    var session: PhoneSession?
    var messages: [PhoneMessage]
    var permissions: [PermissionCard]

    enum CodingKeys: String, CodingKey { case rev, session, messages, permissions }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rev = try c.decode(String.self, forKey: .rev)
        session = try c.decodeIfPresent(PhoneSession.self, forKey: .session)
        messages = try c.decodeIfPresent([PhoneMessage].self, forKey: .messages) ?? []
        permissions = try c.decodeIfPresent([PermissionCard].self, forKey: .permissions) ?? []
    }

    func message(_ id: String) -> PhoneMessage? { messages.first { $0.messageID == id.lowercased() } }
}

/// What a phone call to the router came to.
enum PhoneError: Error, Equatable, LocalizedError {
    /// No reply at all: the PC is off, the router is stopped or Tailscale is down.
    case unreachable(String)
    case unauthorized
    case forbidden
    case notFound
    /// 409: the session is gone and no other has its name. Nothing was saved; the recording stays on the phone.
    case sessionClosed
    case tooLarge
    case badAudio
    case badRequest(String?)
    /// 503 voice_off: speech is off on the PC or Whisper isn't running.
    case voiceOff
    /// 503 speech_failed: the answer's text is there, its audio couldn't be made.
    case speechFailed
    case saveFailed
    case server(Int)
    case badReply

    /// The same recording may go again, to the same session.
    var offersSendAgain: Bool {
        switch self {
        case .unreachable, .voiceOff, .saveFailed, .server, .badReply: return true
        default: return false
        }
    }

    /// A passing problem: a fetch that hit it is worth one more try a moment later.
    var worthOneMoreTry: Bool {
        switch self {
        case .unreachable, .speechFailed, .server: return true
        default: return false
        }
    }

    /// A short reason, for the Dynamic Island.
    var short: String {
        switch self {
        case .unreachable: return "PC unreachable"
        case .unauthorized: return "Pair again"
        case .forbidden: return "Key not allowed"
        case .notFound: return "Not found"
        case .sessionClosed: return "Session closed"
        case .tooLarge: return "Too large"
        case .badAudio: return "Recording unreadable"
        case .badRequest: return "Refused"
        case .voiceOff: return "Voice off on the PC"
        case .speechFailed: return "No speech"
        case .saveFailed: return "PC couldn't save"
        case .server: return "PC error"
        case .badReply: return "Odd reply"
        }
    }

    var errorDescription: String? {
        switch self {
        case .unreachable(let why): return "Can't reach the PC (\(why))."
        case .unauthorized: return "The PC doesn't know this key any more. Pair again."
        case .forbidden: return "This key isn't allowed to do that."
        case .notFound: return "The PC doesn't have that any more."
        case .sessionClosed: return "That session has closed. Choose another."
        case .tooLarge: return "The recording or a screenshot is too large."
        case .badAudio: return "The PC couldn't read the recording."
        case .badRequest(let detail): return "The PC refused it" + (detail.map { " (\($0))" } ?? "") + "."
        case .voiceOff: return "Voice is off on the PC."
        case .speechFailed: return "The PC couldn't speak the answer."
        case .saveFailed: return "The PC couldn't save the message."
        case .server(let code): return "The PC answered with an error (\(code))."
        case .badReply: return "The PC's reply made no sense to the app."
        }
    }
}

/// Builds the phone requests and reads the replies. Pure, so the tests can check both without a network.
struct PhoneAPI {
    let base: URL
    let key: String

    /// A held read waits this long on the router; the request itself gives it more.
    static let holdSeconds = 50
    static let holdTimeout: TimeInterval = 75
    static let uploadTimeout: TimeInterval = 60

    /// The upload. `boundary` is fixed by the tests; the app leaves it to the default.
    func uploadRequest(messageID: String, sessionID: String, followName: String?, audio: Data,
                       screenshots: [Data], boundary: String = "vox-" + UUID().uuidString) -> URLRequest {
        var r = request("POST", "v1/phone/messages", timeout: Self.uploadTimeout)
        r.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        r.httpBody = Self.multipart(boundary: boundary, messageID: messageID, sessionID: sessionID,
                                    followName: followName, audio: audio, screenshots: screenshots)
        return r
    }

    func sessionsRequest(since: String? = nil, wait: Int = 0) -> URLRequest {
        request("GET", "v1/phone/sessions" + Self.hold(since: since, wait: wait),
                timeout: wait > 0 ? Self.holdTimeout : 10)
    }

    func conversationRequest(sessionID: String, since: String? = nil, wait: Int = 0) -> URLRequest {
        request("GET", "v1/phone/sessions/\(escape(sessionID))/conversation" + Self.hold(since: since, wait: wait),
                timeout: wait > 0 ? Self.holdTimeout : 10)
    }

    /// Made now by the PC's voice, so it can take a few seconds for a long answer.
    func audioRequest(messageID: String, n: Int) -> URLRequest {
        request("GET", "v1/phone/messages/\(escape(messageID))/answers/\(n)/audio", timeout: 60)
    }

    /// Marks answers 1 to `n` heard; all of them when `n` is nil.
    func heardRequest(messageID: String, n: Int?) -> URLRequest {
        var r = request("POST", "v1/phone/messages/\(escape(messageID))/heard")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = n.map { ["n": $0] } ?? [:]
        r.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return r
    }

    /// The multipart body of an upload. Screenshots are named by what their bytes are.
    static func multipart(boundary: String, messageID: String, sessionID: String, followName: String?,
                          audio: Data, screenshots: [Data]) -> Data {
        var body = Data()
        func line(_ s: String) { body.append(Data((s + "\r\n").utf8)) }
        func field(_ name: String, _ value: String) {
            line("--" + boundary)
            line("Content-Disposition: form-data; name=\"\(name)\"")
            line("")
            line(value)
        }
        func file(_ name: String, _ filename: String, _ type: String, _ data: Data) {
            line("--" + boundary)
            line("Content-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"")
            line("Content-Type: " + type)
            line("")
            body.append(data)
            line("")
        }
        field("message_id", messageID)
        field("session_id", sessionID)
        if let followName, !followName.isEmpty { field("follow_name", followName) }
        file("audio", "ask.wav", "audio/wav", audio)
        for (i, shot) in screenshots.enumerated() {
            let kind = ImageKind(shot)
            file("screenshot", "shot-\(i + 1).\(kind.ext)", kind.mime, shot)
        }
        line("--" + boundary + "--")
        return body
    }

    /// Turns a status and body into the decoded value or the error.
    static func decode<T: Decodable>(_ type: T.Type, status: Int, data: Data) -> Result<T, PhoneError> {
        if (200 ..< 300).contains(status) {
            guard let value = try? JSONDecoder().decode(T.self, from: data) else { return .failure(.badReply) }
            return .success(value)
        }
        return .failure(error(status: status, data: data))
    }

    static func error(status: Int, data: Data) -> PhoneError {
        struct Body: Decodable { var error: String?; var detail: String? }
        let body = try? JSONDecoder().decode(Body.self, from: data)
        switch (status, body?.error) {
        case (401, _): return .unauthorized
        case (403, _): return .forbidden
        case (404, _): return .notFound
        case (409, _): return .sessionClosed
        case (413, _): return .tooLarge
        case (400, "bad_audio"): return .badAudio
        case (400, _): return .badRequest(body?.detail)
        case (503, "speech_failed"): return .speechFailed
        case (503, _): return .voiceOff
        case (500, "save_failed"): return .saveFailed
        default: return .server(status)
        }
    }

    private static func hold(since: String?, wait: Int) -> String {
        var parts: [String] = []
        if let since, !since.isEmpty { parts.append("since=" + Self.escapeQuery(since)) }
        if wait > 0 { parts.append("wait=\(min(wait, 60))") }
        return parts.isEmpty ? "" : "?" + parts.joined(separator: "&")
    }

    private static func escapeQuery(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? s
    }

    private func escape(_ s: String) -> String { Self.escapeQuery(s) }

    private func request(_ method: String, _ path: String, timeout: TimeInterval = 10) -> URLRequest {
        var root = base.absoluteString
        while root.hasSuffix("/") { root.removeLast() }
        let url = URL(string: root + "/" + path) ?? base
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        r.httpMethod = method
        r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        return r
    }
}

/// PNG or JPEG, by the first bytes. Anything else is sent as PNG and the router refuses it.
enum ImageKind: Equatable {
    case png, jpeg

    init(_ data: Data) {
        self = data.starts(with: [0xFF, 0xD8, 0xFF]) ? .jpeg : .png
    }

    var ext: String { self == .png ? "png" : "jpg" }
    var mime: String { self == .png ? "image/png" : "image/jpeg" }
}
