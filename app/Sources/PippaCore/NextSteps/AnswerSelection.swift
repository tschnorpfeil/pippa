import Foundation

/// What a passage the person selected in an answer becomes: a quote to ask about, or a reminder.
public enum AnswerSelection {
    /// A longer passage is quoted by its beginning and its end: the whole answer is in the conversation already.
    public static let longestQuote = 600

    /// `passage` as a quote for the message field. `nil`: nothing but white space.
    public static func quote(_ passage: String) -> String? {
        var text = tidy(passage)
        guard !text.isEmpty else { return nil }
        if text.count > longestQuote {
            text = atWord(text.prefix(longestQuote * 2 / 3)) + " … " + atWord(text.suffix(longestQuote / 3), end: true)
        }
        return text.components(separatedBy: "\n").map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n")
    }

    public struct Reminder: Equatable, Sendable {
        public var title: String
        /// YYYY-MM-DD.
        public var date: String?
        /// The whole passage, when the title is only its beginning.
        public var notes: String?

        public init(title: String, date: String? = nil, notes: String? = nil) { self.title = title; self.date = date; self.notes = notes }
    }

    /// The passage as a reminder. It gets a date only when the passage names exactly one day from today on and Pippa read
    /// that day somewhere (`DateEvidence`): a date she worked out herself makes no reminder ring.
    public static func reminder(_ passage: String, checkedDates: [String], now: Date = Date(), calendar: Calendar = .current) -> Reminder? {
        let text = tidy(passage)
        guard let line = text.components(separatedBy: "\n").first(where: { !$0.isEmpty }) else { return nil }
        // Without the sign of a list, unless that is all there is.
        let bare = line.replacingOccurrences(of: #"^([-*•]|\d+[.)])\s+(?=\S)"#, with: "", options: .regularExpression)
        let title = bare.count > 120 ? atWord(bare.prefix(119)) + "…" : bare
        let named = Set(DateEvidence.dates(in: text).map(\.value)), checked = Set(checkedDates.flatMap { DateEvidence.dates(in: $0).map(\.value) })
        let today = calendar.dateComponents([.year, .month, .day], from: now)
        var date: String?
        // `reminder_add` takes days of the next three years; one further away stays in the words.
        if named.count == 1, let day = named.first, checked.contains(day),
           (day.year, day.month, day.day) >= (today.year ?? 0, today.month ?? 0, today.day ?? 0), day.year < (today.year ?? 0) + 3 { date = day.iso }
        return Reminder(title: title, date: date, notes: text == line && title == bare ? nil : text)
    }

    /// Without white space around lines and more than one empty line between them.
    private static func tidy(_ passage: String) -> String {
        passage.replacingOccurrences(of: "\u{2028}", with: "\n").components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Cut between two words, unless it is one long one.
    private static func atWord(_ part: Substring, end: Bool = false) -> String {
        let cut = end ? part.firstIndex(where: \.isWhitespace).map { part[$0...] } : part.lastIndex(where: \.isWhitespace).map { part[..<$0] }
        let words = (cut ?? part).trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty ? String(part) : words
    }
}
