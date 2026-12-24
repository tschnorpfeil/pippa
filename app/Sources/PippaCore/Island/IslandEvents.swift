import Foundation

/// An event as the island shows it. Title and place come from other people: one line, nothing invisible.
public struct IslandEvent: Sendable, Equatable, Identifiable {
    /// One occurrence of a series.
    public let id: String
    public let title: String
    public let start: Date
    public let end: Date
    public let place: String?
    /// Where its one button leads, by the start page's rules.
    public let link: MeetingLink?
    /// Can be joined: the link is one of a meeting service Pippa knows.
    public var isCall: Bool { link?.isKnownService == true }

    public init(_ event: CalendarEvent) {
        id = "\(event.id) \(event.start.timeIntervalSinceReferenceDate)"
        title = RoutineText.cleanLine(event.title, fallback: "", limit: 120)
        start = event.start; end = event.end
        place = DayWords.place(event)
        link = MeetingLink.find(in: event)
    }

    /// The events to be on time for, today and tomorrow: read as the start page reads them and only after the person said
    /// yes to `showsDay` there. An invitation they have not answered is nothing to be on time for.
    public static func next(from source: any DaySource, showsDay: Bool?, now: Date, calendar: Calendar) async -> [IslandEvent] {
        guard showsDay == true, case .events(let read) = await DayFacts.ask(.calendar, of: source, now: now, calendar: calendar) else { return [] }
        let today = calendar.startOfDay(for: now)
        let agenda = Agenda(read.items, now: now, today: today, tomorrow: calendar.date(byAdding: .day, value: 1, to: today) ?? today.addingTimeInterval(86_400))
        return (agenda.now + agenda.later + agenda.tomorrow).filter { !$0.isUnanswered }.map(IslandEvent.init)
    }
}
