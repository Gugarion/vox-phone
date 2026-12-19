import Foundation

// The router's asks service, as the app sees it. The contract is the vox repo's protocol/http.md.

struct AskOption: Codable, Equatable {
    var label: String
    var description: String?
    var recommended: Bool?
}

struct AskAnswer: Codable, Equatable {
    var text: String
    var option: Int?
    var device: String
    var spoken: Bool?
    var at: String
}

struct Ask: Codable, Equatable, Identifiable {
    var id: String
    var state: String
    var project: String
    var machine: String
    var sessionID: String
    var sessionName: String
    var question: String
    var context: String?
    var options: [AskOption]
    var createdAt: String
    var waiterSeenAt: String?
    var waiting: Bool
    var answer: AskAnswer?
    var closedAt: String?
    var closedBy: String?

    enum CodingKeys: String, CodingKey {
        case id, state, project, machine, question, context, options, waiting, answer
        case sessionID = "session_id"
        case sessionName = "session_name"
        case createdAt = "created_at"
        case waiterSeenAt = "waiter_seen_at"
        case closedAt = "closed_at"
        case closedBy = "closed_by"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        state = try c.decode(String.self, forKey: .state)
        project = try c.decodeIfPresent(String.self, forKey: .project) ?? ""
        machine = try c.decodeIfPresent(String.self, forKey: .machine) ?? ""
        sessionID = try c.decodeIfPresent(String.self, forKey: .sessionID) ?? ""
        sessionName = try c.decodeIfPresent(String.self, forKey: .sessionName) ?? ""
        question = try c.decode(String.self, forKey: .question)
        context = try c.decodeIfPresent(String.self, forKey: .context)
        options = try c.decodeIfPresent([AskOption].self, forKey: .options) ?? []
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
        waiterSeenAt = try c.decodeIfPresent(String.self, forKey: .waiterSeenAt)
        waiting = try c.decodeIfPresent(Bool.self, forKey: .waiting) ?? false
        answer = try c.decodeIfPresent(AskAnswer.self, forKey: .answer)
        closedAt = try c.decodeIfPresent(String.self, forKey: .closedAt)
        closedBy = try c.decodeIfPresent(String.self, forKey: .closedBy)
    }
}

struct PermissionCard: Codable, Equatable, Identifiable {
    var id: String
    var session: String
    var tool: String
    var description: String
    var inputPreview: String
    var createdAt: String

    enum CodingKeys: String, CodingKey {
        case id, session, tool, description
        case inputPreview = "input_preview"
        case createdAt = "created_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        session = try c.decodeIfPresent(String.self, forKey: .session) ?? ""
        tool = try c.decodeIfPresent(String.self, forKey: .tool) ?? ""
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        inputPreview = try c.decodeIfPresent(String.self, forKey: .inputPreview) ?? ""
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
    }
}

/// One entry of the waiting list. A kind this app doesn't know yet is kept as `.unknown` and not shown,
/// so a newer router doesn't break the list.
enum Card: Equatable, Identifiable {
    case ask(Ask)
    case permission(PermissionCard)
    case unknown(String)

    var id: String {
        switch self {
        case .ask(let a): return "ask:" + a.id
        case .permission(let p): return "perm:" + p.id
        case .unknown(let kind): return "unknown:" + kind
        }
    }
}

extension Card: Decodable {
    private enum Keys: String, CodingKey { case kind, ask, permission }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let kind = try c.decode(String.self, forKey: .kind)
        switch kind {
        case "ask": self = .ask(try c.decode(Ask.self, forKey: .ask))
        case "permission": self = .permission(try c.decode(PermissionCard.self, forKey: .permission))
        default: self = .unknown(kind)
        }
    }
}

struct CardsResponse: Decodable, Equatable {
    var waiting: [Card]
    var recent: [Ask]

    var shownWaiting: [Card] {
        waiting.filter { if case .unknown = $0 { return false } else { return true } }
    }
}

/// What a call to the router came to, in the terms the screen needs.
enum AskError: Error, Equatable, LocalizedError {
    /// No reply at all: the PC is off, the router is stopped or Tailscale is down.
    case unreachable(String)
    /// The key is wrong or was replaced: pair again.
    case unauthorized
    case forbidden
    case notFound
    /// Someone answered first, or the lane withdrew it.
    case alreadyClosed(state: String?, by: String?, at: String?)
    /// The session behind a permission card isn't connected; the request stays open.
    case sessionUnreachable
    /// 400: for an answer with an option, most likely the asker changed the options since the list was read.
    case badRequest(String?)
    case server(Int)
    case badReply

    var errorDescription: String? {
        switch self {
        case .unreachable(let why): return "Can't reach the PC (\(why))."
        case .unauthorized: return "The PC doesn't know this key any more. Pair again."
        case .forbidden: return "This key isn't allowed to do that."
        case .notFound: return "That question is gone."
        case let .alreadyClosed(state, by, at):
            var s = "Already " + (state ?? "closed")
            if let by { s += " on \(by)" }
            if let at, let t = PhoenixTime.clock(at) { s += " at \(t)" }
            return s + "."
        case .sessionUnreachable: return "That session isn't connected right now. The request is still open."
        case .badRequest(let detail):
            return "The PC refused it" + (detail.map { " (\($0))" } ?? "") + ". The list has been read again."
        case .server(let code): return "The PC answered with an error (\(code))."
        case .badReply: return "The PC's reply made no sense to the app."
        }
    }
}

private struct ErrorBody: Decodable {
    var error: String?
    var detail: String?
    var state: String?
    var by: String?
    var at: String?
}

/// Builds the requests and reads the replies. Pure, so the tests can check both without a network.
struct AskAPI {
    let base: URL
    let key: String
    let device: String

    func cardsRequest() -> URLRequest { request("GET", "v1/cards") }

    func answerRequest(askID: String, text: String?, option: Int?, label: String?, spoken: Bool) -> URLRequest {
        var body: [String: Any] = ["device": device, "spoken": spoken]
        if let text, !text.isEmpty { body["text"] = text }
        if let option {
            body["option"] = option
            // Always sent with the option, so the router refuses it if the options changed meanwhile.
            body["label"] = label ?? ""
        }
        return request("POST", "v1/asks/\(escape(askID))/answer", body: body)
    }

    func dropRequest(askID: String) -> URLRequest {
        request("POST", "v1/asks/\(escape(askID))/drop", body: ["device": device])
    }

    func verdictRequest(permissionID: String, allow: Bool) -> URLRequest {
        request("POST", "v1/permissions/\(escape(permissionID))/verdict",
                body: ["behavior": allow ? "allow" : "deny", "device": device])
    }

    func healthRequest() -> URLRequest { request("GET", "v1/health", auth: false) }

    /// Turns a status and body into the decoded value or the error the screen shows.
    static func decode<T: Decodable>(_ type: T.Type, status: Int, data: Data) -> Result<T, AskError> {
        if (200 ..< 300).contains(status) {
            guard let value = try? JSONDecoder().decode(T.self, from: data) else { return .failure(.badReply) }
            return .success(value)
        }
        let body = try? JSONDecoder().decode(ErrorBody.self, from: data)
        switch status {
        case 401: return .failure(.unauthorized)
        case 403: return .failure(.forbidden)
        case 404: return .failure(.notFound)
        case 409:
            if body?.error == "session_unreachable" { return .failure(.sessionUnreachable) }
            return .failure(.alreadyClosed(state: body?.state, by: body?.by, at: body?.at))
        case 400: return .failure(.badRequest(body?.detail))
        default: return .failure(.server(status))
        }
    }

    private func escape(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? s
    }

    private func request(_ method: String, _ path: String, body: [String: Any]? = nil, auth: Bool = true) -> URLRequest {
        var root = base.absoluteString
        while root.hasSuffix("/") { root.removeLast() }
        // `path` is escaped piece by piece; a bad base falls back to itself so the call fails as unreachable.
        let url = URL(string: root + "/" + path) ?? base
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData,
                           timeoutInterval: 10)
        r.httpMethod = method
        if auth { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        }
        return r
    }
}
