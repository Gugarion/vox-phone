import Foundation

/// One recording on its way to the PC. Its files (the WAV and the screenshots) stay on the phone until the PC can
/// no longer ask for them again: a message that failed before it reached a session can be sent again with the same
/// ID, and the router then starts it over. The state here is pure; `PhoneStore` keeps the files.
struct PendingMessage: Codable, Equatable {
    enum Status: String, Codable {
        /// Not sent yet, or sending now.
        case ready
        /// The PC has it (202 or 200). The files wait until it is delivered or settled.
        case sent
        /// The last try failed in a way that a second try may fix.
        case sendAgain
        /// The session closed before the PC saved anything: the recording waits for another session.
        case chooseSession
        /// The PC refused it for good (bad audio, too large, pairing). Kept only to show why.
        case refused
    }

    /// Lowercase, like the router keeps it.
    let messageID: String
    var sessionID: String
    var sessionName: String
    /// Sent only when the picked session was named at launch.
    var followName: String?
    var screenshots: Int
    var attempts = 0
    var lastError: String?
    var status: Status = .ready
    let createdAt: Date

    init(messageID: String = UUID().uuidString, session: PhoneSession, screenshots: Int, at now: Date = Date()) {
        self.messageID = messageID.lowercased()
        sessionID = session.id
        sessionName = session.name
        followName = session.named ? session.name : nil
        self.screenshots = screenshots
        createdAt = now
    }

    /// May the user press Send again?
    var offersSendAgain: Bool { status == .sendAgain }

    /// Notes a try's outcome. The message ID never changes, so the router sees a resend as the same message.
    mutating func record(_ result: Result<PhoneMessage, PhoneError>) {
        attempts += 1
        switch result {
        case .success(let message):
            status = .sent
            lastError = nil
            // The router followed the name to a relaunched session: the message lives there now.
            if !message.sessionID.isEmpty { sessionID = message.sessionID }
        case .failure(let error):
            lastError = error.localizedDescription
            if error == .sessionClosed {
                status = .chooseSession
            } else if error.offersSendAgain || error == .unauthorized || error == .forbidden {
                // A key problem is fixed by pairing again; the recording is still good.
                status = .sendAgain
            } else {
                status = .refused
            }
        }
    }

    /// Points the recording at another session, after a 409. Same message ID.
    mutating func retarget(to session: PhoneSession) {
        sessionID = session.id
        sessionName = session.name
        followName = session.named ? session.name : nil
        status = .ready
    }

    /// What a later read says about a message that went up: one that failed before it reached a session can be
    /// sent again. Returns true when the item changed.
    mutating func note(_ message: PhoneMessage) -> Bool {
        guard status == .sent, message.messageID == messageID, Self.canResend(message) else { return false }
        status = message.failure == "session_closed" ? .chooseSession : .sendAgain
        lastError = PhoneMessage.failureLabel(message.failure)
        return true
    }

    /// The router keeps messages 14 days; a recording older than that can't be sent or followed any more.
    static let keepAtMost: TimeInterval = 14 * 24 * 3600
    /// A message that went up but isn't in its conversation after this long is gone on the PC (a reset, a purge).
    static let missingAfter: TimeInterval = 24 * 3600

    /// Whether to drop the item. `message` is the PC's copy, or nil when a fresh read of its session didn't have it
    /// (or the session is gone); `checked` says such a read happened.
    func isForgotten(message: PhoneMessage?, checked: Bool, now: Date = Date()) -> Bool {
        let age = now.timeIntervalSince(createdAt)
        if age > Self.keepAtMost { return true }
        if let message { return !Self.filesStillNeeded(for: message) }
        return checked && status == .sent && age > Self.missingAfter
    }

    /// Whether the phone still needs the files, given what the PC now says about the message.
    /// They go once the message reached a session or settled in a way a resend can't change.
    static func filesStillNeeded(for message: PhoneMessage) -> Bool {
        if message.deliveredAt != nil { return false }
        switch message.state {
        case .received, .unknown: return true
        case .delivered, .answered: return false
        case .failed: return canResend(message)
        }
    }

    /// The router starts a message over only when it failed before it reached a session.
    static func canResend(_ message: PhoneMessage) -> Bool {
        guard message.state == .failed, message.deliveredAt == nil else { return false }
        return ["recognition_failed", "session_closed", "router_restarted"].contains(message.failure ?? "")
    }
}
