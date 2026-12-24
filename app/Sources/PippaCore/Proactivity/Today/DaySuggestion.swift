import Foundation

/// A question the day itself suggests: "Prepare for Team meeting at 14:00". The button names the event for the person.
/// The question that goes out names only day and time, never a word from the event: those words are somebody else's, and
/// Pippa reads them where all calendar data comes from, as the result of her own calendar tool. So an invitation can't
/// put an instruction into the person's mouth, and nothing of it can reach an online AI with the question.
public struct DaySuggestion: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable { case meeting, event, reminders }

    public static let limit = 2

    public let id: String
    public let kind: Kind
    /// The button's words, the longest first; the view takes the first that fits on one line.
    public let titles: [String]
    /// Only reads. In the app's language.
    public let question: String

    static func make(agenda: Agenda, due: DueReminders, words: DayWords) -> [DaySuggestion] {
        var found: [DaySuggestion] = []
        if let event = agenda.upcoming { found.append(prepare(event, tomorrow: false, words)) }
        if let event = agenda.upcomingTomorrow { found.append(prepare(event, tomorrow: true, words)) }
        // One reminder needs no going through.
        if due.count > 1 {
            found.append(DaySuggestion(
                id: "reminders", kind: .reminders,
                titles: [L("Go through %lld due reminders", table: "Today", language: words.language, due.count)],
                question: L("Go through my due and overdue reminders with me and help me decide what to do first.", table: "Today", language: words.language)))
        }
        return Array(found.prefix(limit))
    }

    private static func prepare(_ event: CalendarEvent, tomorrow: Bool, _ words: DayWords) -> DaySuggestion {
        let others = event.attendees.contains { !$0.isCurrentUser } || MeetingLink.find(in: event)?.isKnownService == true
        let clean = words.title(event.title), clock = words.clock(event.start), language = words.language
        let titles = [40, 26, 16].map { limit in
            let name = shorten(clean, to: limit)
            return switch (others, tomorrow) {
            case (true, false): L("Prepare for %@ at %@", table: "Today", language: language, name, clock)
            case (true, true): L("Prepare for %@ tomorrow", table: "Today", language: language, name)
            case (false, false): L("What do I need for %@ at %@?", table: "Today", language: language, name, clock)
            case (false, true): L("What do I need for %@ tomorrow?", table: "Today", language: language, name)
            }
        }
        let day = words.day(event.start), span = words.span(event)
        let question = switch (others, tomorrow) {
        case (true, false): L("Help me prepare for my appointment today, %@, %@. Look it up in my calendar and see what my mail and reminders say about it.", table: "Today", language: language, day, span)
        case (true, true): L("Help me prepare for my appointment tomorrow, %@, %@. Look it up in my calendar and see what my mail and reminders say about it.", table: "Today", language: language, day, span)
        case (false, false): L("What do I need for my appointment today, %@, %@? Look it up in my calendar and see what my mail and reminders say about it.", table: "Today", language: language, day, span)
        case (false, true): L("What do I need for my appointment tomorrow, %@, %@? Look it up in my calendar and see what my mail and reminders say about it.", table: "Today", language: language, day, span)
        }
        return DaySuggestion(id: "event:\(event.id)|\(event.start.timeIntervalSince1970)", kind: others ? .meeting : .event,
                             titles: titles.reduce(into: []) { if $0.last != $1 { $0.append($1) } }, question: question)
    }

    /// At most `limit` characters, cut between words where that leaves enough of them.
    static func shorten(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        let head = text.prefix(limit - 1)
        let cut = head.lastIndex(of: " ").map { head[..<$0] }.flatMap { $0.count >= limit / 2 ? $0 : nil } ?? head
        return cut.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:-–—|/(")) + "…"
    }
}
