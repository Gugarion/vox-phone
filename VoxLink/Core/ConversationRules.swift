import Foundation

// The conversation screen's rules, kept apart from the views so the tests can check them on a Mac.

enum SessionRules {
    /// The row's order: open sessions first, then ended ones; within each, the oldest start first, so a session
    /// keeps its place as new ones appear on the right.
    static func ordered(_ sessions: [PhoneSession]) -> [PhoneSession] {
        sessions.enumerated().sorted { a, b in
            if a.element.isOpen != b.element.isOpen { return a.element.isOpen }
            let ta = LocalTime.date(a.element.startedAt) ?? .distantPast
            let tb = LocalTime.date(b.element.startedAt) ?? .distantPast
            if ta != tb { return ta < tb }
            return a.offset < b.offset
        }.map(\.element)
    }

    /// The session's name; when another listed session has the same name, its start time is added to tell them apart.
    static func label(_ session: PhoneSession, among sessions: [PhoneSession], now: Date = Date()) -> String {
        let name = session.name.isEmpty ? (session.key.isEmpty ? "Session" : session.key) : session.name
        let twins = sessions.filter { $0.id != session.id && $0.name.lowercased() == session.name.lowercased() }
        guard !session.name.isEmpty, !twins.isEmpty, let time = LocalTime.clock(session.startedAt, now: now) else {
            return name
        }
        return "\(name) · \(time)"
    }

    /// The picked session was relaunched under its name: the one open, named session with that name, if exactly one.
    /// Nil when the pick is still listed, wasn't named, or the name is ambiguous.
    static func follow(selectedID: String, name: String, named: Bool, in sessions: [PhoneSession]) -> PhoneSession? {
        guard named, !name.isEmpty, !sessions.contains(where: { $0.id == selectedID }) else { return nil }
        let same = sessions.filter { $0.isOpen && $0.named && $0.name.lowercased() == name.lowercased() }
        return same.count == 1 ? same[0] : nil
    }
}

/// What the screen offers for a question that failed.
enum FailureAction: Equatable {
    /// The phone still has the recording and the PC will take it again.
    case sendAgain
    /// The session closed before the message reached it: the recording waits for another session.
    case chooseSession
    /// Nothing to resend; asking again is the way on.
    case askAgain
}

struct FailureLine: Equatable {
    var label: String
    var hint: String
    var action: FailureAction
}

enum MessageRules {
    /// "Still waiting" after this long without an answer, as on the Dynamic Island.
    static let stillWaitingAfter: TimeInterval = 3 * 60

    /// A failed message's line. `pending` is the outbox's copy, if the phone still has the recording.
    static func failure(_ message: PhoneMessage, pending: PendingMessage?) -> FailureLine? {
        guard message.state == .failed else { return nil }
        let label = PhoneMessage.failureLabel(message.failure)
        if let pending, pending.messageID == message.messageID {
            switch pending.status {
            case .sendAgain: return FailureLine(label: label, hint: "Send it again.", action: .sendAgain)
            case .chooseSession: return FailureLine(label: label, hint: "Choose another session.", action: .chooseSession)
            case .ready, .sent, .refused: break
            }
        }
        let hint: String
        switch message.failure {
        case "nothing_heard": hint = "Nothing to send. Hold to talk and speak up."
        case "interrupted": hint = "The turn was stopped on the PC. Ask again."
        case "api_error": hint = "The PC's AI failed. Ask again in a moment."
        case "no_answer": hint = "The turn ended without an answer. Ask again."
        case "timed_out": hint = "Nothing came back in 6 hours."
        default: hint = "Ask again."
        }
        return FailureLine(label: label, hint: hint, action: .askAgain)
    }

    /// For a question that isn't settled: where it is, in a few words.
    static func progress(_ message: PhoneMessage, now: Date = Date()) -> String? {
        guard !message.isSettled else { return nil }
        if message.answers.isEmpty, let created = LocalTime.date(message.createdAt),
           now.timeIntervalSince(created) >= stillWaitingAfter {
            return "Still waiting"
        }
        switch message.state {
        case .received: return message.recognizedAt == nil ? "Listening on the PC" : "Sending to the session"
        case .delivered: return message.answers.isEmpty ? "Thinking" : "Still answering"
        default: return nil
        }
    }

    /// Words for an answer cut short.
    static func cutShort(_ message: PhoneMessage) -> String? {
        switch message.cutShort {
        case "interrupted": return "Cut short: stopped on the PC."
        case "api_error": return "Cut short: the PC's AI failed."
        case nil: return nil
        default: return "Cut short."
        }
    }
}

/// Something new in a conversation: an answer to play or show, or a question that failed. Every read of a
/// conversation is compared with the one before, and what is new goes through one place (step 8's notifications
/// start from there).
enum Arrival: Equatable {
    case answer(messageID: String, n: Int)
    case failed(messageID: String, failure: String)

    /// What `new` brings that `old` didn't have. With no `old` (the first read after launch) nothing counts as new,
    /// so old answers don't arrive again.
    static func between(_ old: Conversation?, _ new: Conversation) -> [Arrival] {
        guard let old else { return [] }
        var out: [Arrival] = []
        for m in new.messages {
            let before = old.message(m.messageID)
            let seen = Set(before?.answers.map(\.n) ?? [])
            for a in m.answers where !seen.contains(a.n) { out.append(.answer(messageID: m.messageID, n: a.n)) }
            if m.state == .failed, before?.state != .failed {
                out.append(.failed(messageID: m.messageID, failure: m.failure ?? "failed"))
            }
        }
        return out
    }
}

extension NotifyIDs {
    /// The notification item an arrival matches, for "seen" and for removing a delivered notification.
    static func of(_ arrival: Arrival) -> String {
        switch arrival {
        case let .answer(messageID, n): return answer(messageID: messageID, n: n)
        case let .failed(messageID, _): return failed(messageID: messageID)
        }
    }
}

/// The screenshots that go with a message: the one the Talk action took first, then the tray's, at most five
/// (the router's limit).
enum Screenshots {
    static let limit = 5

    static func forMessage(intent: Data?, tray: [Data]) -> [Data] {
        Array(((intent.map { [$0] } ?? []) + tray).prefix(limit))
    }
}
