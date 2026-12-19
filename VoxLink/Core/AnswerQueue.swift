import Foundation

/// Follows one question as the conversation reads come in: which answers are new and still to play, and when the
/// question is done. Answers play in order, each once; a read that repeats what was seen adds nothing.
struct AnswerQueue {
    let messageID: String
    /// Answer numbers waiting to play, oldest first.
    private(set) var waiting: [Int] = []
    /// The highest answer number ever queued.
    private(set) var seen = 0
    private(set) var settled = false
    /// The router's failure code when it settled without an answer.
    private(set) var failure: String?

    init(messageID: String) { self.messageID = messageID.lowercased() }

    /// Takes the newest copy of the message. Returns true when it brought answers to play.
    mutating func update(_ message: PhoneMessage) -> Bool {
        guard message.messageID == messageID else { return false }
        let fresh = message.answers.map(\.n).filter { $0 > seen && !waiting.contains($0) }.sorted()
        waiting += fresh
        seen = max(seen, fresh.last ?? 0)
        if message.isSettled {
            settled = true
            failure = message.state == .failed ? (message.failure ?? "failed") : nil
        }
        return !fresh.isEmpty
    }

    /// The next answer to play, taken off the queue.
    mutating func next() -> Int? {
        waiting.isEmpty ? nil : waiting.removeFirst()
    }

    /// An answer cut off (by a call) goes back to the front, to play again when the call ends.
    mutating func putBack(_ n: Int) {
        if !waiting.contains(n) { waiting.insert(n, at: 0) }
    }

    /// Settled and nothing left to play. (The caller also waits for the answer playing now.)
    var isDone: Bool { settled && waiting.isEmpty }
}

extension PhoneMessage {
    /// What a failure means, in a few words, for the Dynamic Island and the conversation.
    static func failureLabel(_ code: String?) -> String {
        switch code {
        case "nothing_heard": return "Nothing heard"
        case "recognition_failed": return "Didn't catch that"
        case "session_closed": return "Session closed"
        case "interrupted": return "Stopped on the PC"
        case "api_error": return "The PC's AI failed"
        case "no_answer": return "No answer"
        case "router_restarted": return "The PC restarted"
        case "timed_out": return "Timed out"
        default: return "Failed"
        }
    }
}
