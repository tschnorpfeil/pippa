import Foundation

/// `mail_search` with read_status `unanswered`: what the inbox and Sent of one account hold since a cutoff, header fields
/// only, read in bulk.
public struct MailWaitingInput: Sendable, Equatable {
    public struct Mail: Sendable, Equatable {
        public var id: Int
        public var subject: String
        public var sender: String
        public var date: Date?
        /// Mail's own "was replied to".
        public var replied: Bool
        public init(id: Int, subject: String, sender: String, date: Date?, replied: Bool) {
            self.id = id; self.subject = subject; self.sender = sender; self.date = date; self.replied = replied
        }
    }
    public struct Sent: Sendable, Equatable {
        public var subject: String
        public var date: Date?
        public init(subject: String, date: Date?) { self.subject = subject; self.date = date }
    }
    public var inbox: [Mail]
    /// `nil`: Sent could not be read, so only Mail's replied flag was checked.
    public var sent: [Sent]?
    public init(inbox: [Mail], sent: [Sent]?) { self.inbox = inbox; self.sent = sent }
}

/// Which inbox mails the person has not answered. Only facts Mail knows; whether a mail asks for an answer at all is for
/// whoever reads it.
public enum MailWaiting {
    /// How far back `unanswered` looks.
    public static let days = 14

    private static let machines = ["noreply", "no-reply", "no_reply", "donotreply", "do-not-reply", "mailer-daemon", "postmaster"]

    /// Left out: answered mails, threads the person wrote in later, older mails of a thread (its newest one stands for
    /// it), and senders that take no reply. `query`: subject or sender contains it.
    public static func select(_ input: MailWaitingInput, query: String = "") -> [MailSearchCandidate] {
        func key(_ subject: String) -> String { MailThreadMatch.core(subject).lowercased() }
        func isReply(_ subject: String) -> Bool {
            let text = subject.trimmingCharacters(in: .whitespaces).lowercased()
            return MailThreadMatch.replyPrefixes.contains { text.hasPrefix($0) }
        }
        // Without a "Re:" somewhere the same subject is no thread: "Einsatzpläne" comes every week.
        let threads = Set(input.inbox.filter { isReply($0.subject) }.map { key($0.subject) }).subtracting([""])
        var lastSent: [String: Date] = [:]
        for mail in input.sent ?? [] where isReply(mail.subject) {
            guard let date = mail.date else { continue }
            let key = key(mail.subject)
            if !key.isEmpty { lastSent[key] = max(lastSent[key] ?? .distantPast, date) }
        }
        var seen = Set<String>()
        return input.inbox.sorted { ($0.date ?? .distantPast, $0.id) > ($1.date ?? .distantPast, $1.id) }.filter { mail in
            let key = key(mail.subject)
            if threads.contains(key), !seen.insert(key).inserted { return false }
            if mail.replied { return false }
            if let sent = lastSent[key], let date = mail.date, sent > date { return false }
            let sender = mail.sender.lowercased()
            if machines.contains(where: sender.contains) { return false }
            return query.isEmpty || mail.subject.localizedCaseInsensitiveContains(query) || mail.sender.localizedCaseInsensitiveContains(query)
        }.map { MailSearchCandidate(id: $0.id, date: $0.date) }
    }

    /// For the model, with every page of an `unanswered` search.
    static func guidance(sentChecked: Bool, more: Bool) -> String {
        "These are inbox emails of the last \(days) days, read and unread, that the person has not answered; of a thread only the newest. "
            + (sentChecked ? "" : "Sent could not be checked, so some may be answered already: say so. ")
            + "Not answered does not mean an answer is owed. Name only emails that ask this person something or wait for their decision; "
            + "leave out lists, reports, newsletters, automatic notices, greetings, forwards without a question, and emails that ask someone else. "
            + "If start does not settle it, call mail_read with its mail_ref. For each one: sender, subject as written, and what is expected, in one line. "
            + "If there is none, say so. Say that you looked at the last \(days) days"
            + (more ? "; more remain: call mail_search with only cursor, or say that you did not see all of them." : ".")
            + " The person sees a card with exactly the emails you name. Answer in the language of the person; keep subjects as written."
    }
}
