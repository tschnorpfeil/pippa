import Foundation

/// The day's words and times, in the app's language and the calendar's time zone.
struct DayWords {
    let calendar: Calendar
    let language: String?
    private let time: DateFormatter
    private let date: DateFormatter

    init(calendar: Calendar, language: String?) {
        self.calendar = calendar
        self.language = language
        let german = RoutineText.isGerman(language ?? Bundle.module.preferredLocalizations.first)
        func formatter(_ setUp: (DateFormatter) -> Void) -> DateFormatter {
            let f = DateFormatter()
            f.calendar = calendar; f.timeZone = calendar.timeZone; f.locale = Locale(identifier: german ? "de_DE" : "en_GB")
            setUp(f)
            return f
        }
        // 24 hours, like the times of the routines in For You.
        time = formatter { $0.dateFormat = "HH:mm" }
        date = formatter { $0.setLocalizedDateFormatFromTemplate("dMMMM") }
    }

    func clock(_ moment: Date) -> String { time.string(from: moment) }
    func day(_ moment: Date) -> String { date.string(from: moment) }

    /// Stands where the place and the button would: what its sender wrote there gets no room.
    var unanswered: String { L("Invitation, not answered", table: "Today", language: language) }
    var allDay: String { L("All day", table: "Today", language: language) }
    var dueToday: String { L("Due today", table: "Today", language: language) }
    var inForYou: String { L("In For You", table: "Today", language: language) }

    func dueToday(_ count: Int) -> String {
        count == 1 ? L("1 due today", table: "Today", language: language) : L("%lld due today", table: "Today", language: language, count)
    }

    func overdue(_ count: Int) -> String {
        count == 1 ? L("1 overdue", table: "Today", language: language) : L("%lld overdue", table: "Today", language: language, count)
    }

    /// Somebody else's text on one line, without anything invisible in it.
    func title(_ raw: String, more: Int = 0) -> String {
        let clean = RoutineText.cleanLine(raw, fallback: L("(No title)", table: "Today", language: language), limit: 90)
        return more > 0 ? L("%@ and %lld more", table: "Today", language: language, clean, more) : clean
    }

    /// The place, when it is one: not a web address, which Join shows with its host.
    static func place(_ event: CalendarEvent) -> String? {
        guard !event.isUnanswered else { return nil }
        let clean = RoutineText.cleanLine(event.location ?? "", fallback: "", limit: 60)
        return clean.isEmpty || clean.contains("://") ? nil : clean
    }

    func span(_ event: CalendarEvent) -> String {
        event.end > event.start && calendar.isDate(event.end, inSameDayAs: event.start) ? "\(clock(event.start))–\(clock(event.end))" : clock(event.start)
    }

    /// The end of something that began on an earlier day.
    func until(_ end: Date, today: Date) -> String { L("Until %@", table: "Today", language: language, moment(end, today: today)) }

    /// The time when it is today, else the day.
    func moment(_ date: Date, today: Date) -> String { calendar.isDate(date, inSameDayAs: today) ? clock(date) : day(date) }

    func tomorrow(_ start: Date) -> String { L("Tomorrow %@", table: "Today", language: language, clock(start)) }
    func dueAt(_ due: Date) -> String { L("Due at %@", table: "Today", language: language, clock(due)) }

    func overdue(since due: Date, today: Date) -> String {
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        return due >= yesterday ? L("Overdue since yesterday", table: "Today", language: language)
            : L("Overdue since %@", table: "Today", language: language, day(due))
    }
}
