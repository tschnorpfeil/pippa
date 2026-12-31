import Foundation

/// One occurrence as the calendar store reports it (EventKit already expands recurring series into occurrences).
/// Details beyond time and place (organizer, attendees, link, notes) are optional and bounded before they reach a tool.
public struct CalendarEvent: Sendable, Equatable {
    public enum Status: String, Sendable { case none, confirmed, tentative, cancelled }
    /// One attendee's answer to the invitation.
    public enum ParticipantStatus: String, Sendable, Equatable { case accepted, tentative, pending, declined }
    public struct Attendee: Sendable, Equatable {
        public var name: String
        public var status: ParticipantStatus?
        public var isCurrentUser: Bool
        public init(name: String, status: ParticipantStatus? = nil, isCurrentUser: Bool = false) {
            self.name = name; self.status = status; self.isCurrentUser = isCurrentUser
        }
    }
    /// Identifier of the series or single event; together with `start` it names one occurrence.
    public var id: String
    public var title: String
    public var start: Date
    public var end: Date
    public var allDay: Bool
    public var calendar: String
    /// The event's own time zone identifier; `nil` for floating and all-day events.
    public var timeZone: String?
    public var status: Status
    /// The person declined this invitation.
    public var declined: Bool
    public var recurring: Bool
    public var location: String?
    /// The calendar's colour as "#RRGGBB" (for the card), `nil` when unknown.
    public var color: String?
    /// Name or address of the organizer.
    public var organizer: String?
    /// The person's own answer to the invitation; `.declined` always comes with `declined == true`.
    public var selfStatus: ParticipantStatus?
    public var attendees: [Attendee]
    public var url: String?
    public var notes: String?
    public init(id: String, title: String, start: Date, end: Date, allDay: Bool = false, calendar: String, timeZone: String? = nil,
                status: Status = .none, declined: Bool = false, recurring: Bool = false, location: String? = nil, color: String? = nil,
                organizer: String? = nil, selfStatus: ParticipantStatus? = nil, attendees: [Attendee] = [], url: String? = nil, notes: String? = nil) {
        self.id = id; self.title = title; self.start = start; self.end = end; self.allDay = allDay; self.calendar = calendar
        self.timeZone = timeZone; self.status = status; self.declined = declined || selfStatus == .declined; self.recurring = recurring
        self.location = location; self.color = color; self.organizer = organizer; self.selfStatus = selfStatus; self.attendees = attendees
        self.url = url; self.notes = notes
    }
}

/// What one bounded read returned: at most `limit` occurrences (sorted by start), the total found, and every calendar that was read.
public struct CalendarFetch: Sendable, Equatable {
    public var events: [CalendarEvent]
    public var total: Int
    public var calendars: [String]
    public init(events: [CalendarEvent], total: Int, calendars: [String]) {
        self.events = events; self.total = total; self.calendars = calendars
    }
}

/// Events of a period, ordered by day; all days, times and hints computed and formatted in code
/// (time zone, first weekday and language from `Calendar`). From this come the native answer (`markdown`)
/// and the data for the agent tool (`toolPayload`), so both show the same facts.
public struct CalendarDigest: Sendable, Equatable {
    public struct Entry: Sendable, Equatable {
        public enum State: String, Sendable { case active, tentative, cancelled, declined }
        public var title: String
        /// "09:00–10:00", "Ganztägig" (all day), "ab 18:00" (from 18:00) …
        public var time: String
        public var allDay: Bool
        public var calendar: String
        public var state: State
        public var recurring: Bool
        /// Multi-day: "bis Fr., 10. Okt." (until) / "seit Sa., 11. Okt." (since)
        public var span: String?
        /// When it is over, if that is worth knowing: today, and with `span`, which also has a beginning elsewhere.
        public var ends: Date?
        /// Different time zone than this Mac: "15:00 in New York".
        public var otherZone: String?
        public var location: String?
        public var start: Date
        public var color: String?
        public var eventID: String
        /// Details for the tool only (never in `markdown`), already single-line and clipped.
        public var organizer: String? = nil
        public var selfStatus: CalendarEvent.ParticipantStatus? = nil
        /// At most `maxAttendees`; `attendeesOmitted` counts the rest.
        public var attendees: [CalendarEvent.Attendee] = []
        public var attendeesOmitted: Int = 0
        public var url: String? = nil
        public var notes: String? = nil
    }
    public static let maxAttendees = 8
    public struct Day: Sendable, Equatable {
        public var date: DayDate
        public var label: String
        public var entries: [Entry]
    }
    public var range: CalendarRange
    public var title: String
    public var rangeLabel: String
    public var days: [Day]
    public var calendars: [String]
    public var total: Int
    public var readAt: Date
    public var timeZone: String
    public var readAtLabel: String

    public var entries: [Entry] { days.flatMap(\.entries) }
    public var shown: Int { entries.count }
    public var truncated: Bool { total > shown }
    public var activeCount: Int { entries.filter { $0.state == .active || $0.state == .tentative }.count }
    public var inactiveCount: Int { entries.filter { $0.state == .cancelled || $0.state == .declined }.count }

    public static func make(_ fetch: CalendarFetch, range: CalendarRange, now: Date, calendar: Calendar) -> CalendarDigest {
        let format = CalendarFormat(calendar: calendar)
        // One formatter per other time zone for this digest, not one per event.
        var zoneFormatters: [String: DateFormatter] = [:]
        let firstDay = calendar.startOfDay(for: range.start)
        var seen = Set<String>()
        var placed: [(day: Date, entry: Entry)] = []
        for event in fetch.events.sorted(by: { ($0.start, $0.title) < ($1.start, $1.title) }) {
            // Overlap check again in code: a store may return a neighbour; a repeated occurrence is listed once.
            guard event.end > range.start || (event.end == event.start && event.start >= range.start), event.start < range.end else { continue }
            guard seen.insert(event.id + "|" + String(event.start.timeIntervalSinceReferenceDate)).inserted else { continue }
            let startDay = calendar.startOfDay(for: event.start)
            let lastDay = calendar.startOfDay(for: event.end > event.start ? event.end.addingTimeInterval(-1) : event.start)
            let day = max(startDay, firstDay)
            var entry = Entry(title: format.title(event.title), time: "", allDay: event.allDay, calendar: String(event.calendar.prefix(80)),
                              state: event.status == .cancelled ? .cancelled : event.declined ? .declined : event.status == .tentative ? .tentative : .active,
                              recurring: event.recurring, span: nil, otherZone: nil,
                              location: event.location.map { String($0.replacingOccurrences(of: "\n", with: " ").prefix(80)) }.flatMap { $0.isEmpty ? nil : $0 },
                              start: event.start, color: event.color, eventID: event.id)
            // Today is read from now on: with its end one can tell an appointment that is over from one that was called off.
            if day == firstDay, range.start > firstDay, !event.allDay { entry.ends = event.end }
            if lastDay > startDay { entry.ends = event.end }
            entry.organizer = Self.oneLine(event.organizer, max: 80)
            entry.selfStatus = event.selfStatus ?? (event.declined ? .declined : nil)
            let attendees = event.attendees.compactMap { a in
                Self.oneLine(a.name, max: 60).map { CalendarEvent.Attendee(name: $0, status: a.status, isCurrentUser: a.isCurrentUser) }
            }
            entry.attendees = Array(attendees.prefix(Self.maxAttendees))
            entry.attendeesOmitted = attendees.count - entry.attendees.count
            entry.url = Self.wholeURL(event.url, maxBytes: 500)
            entry.notes = event.notes.flatMap { Self.oneLine(PippaMCPTools.compact($0), max: 280) }
                .map { PippaMCPTools.byteClipped($0, characters: 280, bytes: 400) }
            if event.allDay {
                entry.time = L("All day", table: "Calendar")
                if lastDay > startDay { entry.span = L("until %@", table: "Calendar", format.shortDay.string(from: lastDay)) }
            } else if lastDay > day && startDay < day {
                entry.time = L("all day long", table: "Calendar")
                entry.span = L("%@ to %@", table: "Calendar", format.shortDayTime.string(from: event.start), format.shortDayTime.string(from: event.end))
            } else if startDay < day {
                entry.time = L("until %@", table: "Calendar", format.time.string(from: event.end))
                entry.span = L("since %@", table: "Calendar", format.shortDayTime.string(from: event.start))
            } else if lastDay > startDay {
                entry.time = L("from %@", table: "Calendar", format.time.string(from: event.start))
                entry.span = L("until %@", table: "Calendar", format.shortDayTime.string(from: event.end))
            } else if event.end > event.start {
                entry.time = format.time.string(from: event.start) + "–" + format.time.string(from: event.end)
            } else {
                entry.time = format.time.string(from: event.start)
            }
            if !event.allDay, let id = event.timeZone, let zone = TimeZone(identifier: id),
               zone.secondsFromGMT(for: event.start) != calendar.timeZone.secondsFromGMT(for: event.start) {
                let other = zoneFormatters[id] ?? {
                    let made = DateFormatter()
                    made.locale = format.time.locale; made.timeZone = zone; made.timeStyle = .short; made.dateStyle = .none
                    zoneFormatters[id] = made
                    return made
                }()
                let city = id.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") } ?? id
                entry.otherZone = L("%@ in %@", table: "Calendar", other.string(from: event.start), city)
            }
            placed.append((day, entry))
        }
        // `total` counts only what is missing: filtered duplicates and neighbours do not belong to "N of M".
        // All-day first, then by start (like Calendar itself).
        let grouped = Dictionary(grouping: placed, by: \.day)
        let days = grouped.keys.sorted().map { day in
            Day(date: DayDate(day, calendar: calendar), label: format.dayLabel(day, now: now),
                entries: grouped[day]!.map(\.entry).sorted { a, b in a.allDay != b.allDay ? a.allDay : (a.start, a.title) < (b.start, b.title) })
        }
        return CalendarDigest(range: range, title: format.title(of: range, now: now), rangeLabel: format.rangeLabel(range),
                              days: days, calendars: fetch.calendars.map { String($0.prefix(80)) }, total: max(placed.count, fetch.total - (fetch.events.count - placed.count)),
                              readAt: now, timeZone: calendar.timeZone.identifier, readAtLabel: format.time.string(from: now))
    }

    /// Foreign text as one clipped line; empty is `nil`.
    static func oneLine(_ raw: String?, max: Int) -> String? {
        guard let raw else { return nil }
        let line = raw.split(whereSeparator: \.isNewline).joined(separator: " ")
            .split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return nil }
        return line.count > max ? String(line.prefix(max - 1)) + "…" : line
    }

    /// A link is either returned intact or omitted: shortening a URL with `…` would alter its target.
    static func wholeURL(_ raw: String?, maxBytes: Int) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              !trimmed.contains(where: { $0.isWhitespace || $0.isNewline }),
              trimmed.utf8.count <= maxBytes else { return nil }
        return trimmed
    }

    /// The native answer: short, grouped by day, with the exact period and the source.
    public var markdown: String {
        var lines: [String] = []
        if range.kind == .day {
            lines.append("**\(title)**")
        } else {
            lines.append("**\(title)** · \(rangeLabel)")
        }
        if calendars.isEmpty {
            lines.append(L("I didn’t find a calendar on this Mac that I can read.", table: "Calendar"))
        } else if days.isEmpty {
            lines.append(CalendarReadResult.emptyText)
        } else {
            var counts = L("Appointments: %lld", table: "Calendar", activeCount)
            if inactiveCount > 0 { counts += " · " + L("Cancelled or declined: %lld", table: "Calendar", inactiveCount) }
            lines.append(counts)
            let showsCalendar = Set(entries.map(\.calendar)).count > 1
            for day in days {
                if range.kind != .day { lines.append(""); lines.append("**\(day.label)**") }
                for entry in day.entries { lines.append("- " + line(entry, showsCalendar: showsCalendar)) }
            }
            if truncated {
                lines.append("")
                lines.append(L("Showing the first %lld of %lld appointments. Ask about a shorter period for the rest.", table: "Calendar", shown, total))
            }
        }
        lines.append("")
        lines.append("_" + sourceLine + "_")
        return lines.joined(separator: "\n")
    }

    /// "Quelle: Kalender auf diesem Mac · Arbeit, Privat · gelesen um 14:32" (source: Calendar on this Mac · calendars · read at time)
    public var sourceLine: String {
        let names = calendars.isEmpty ? L("no calendars", table: "Calendar")
            : calendars.count <= 3 ? calendars.map(CalendarFormat.escaped).joined(separator: ", ") : L("Calendars: %lld", table: "Calendar", calendars.count)
        return L("Source: Calendar on this Mac · %@ · read at %@", table: "Calendar", names, readAtLabel)
    }

    private func line(_ entry: Entry, showsCalendar: Bool) -> String {
        var text = entry.time + " · " + CalendarFormat.escaped(entry.title)
        var notes: [String] = []
        if let span = entry.span { notes.append(span) }
        if let zone = entry.otherZone { notes.append(zone) }
        switch entry.state {
        case .cancelled: notes.append(L("cancelled", table: "Calendar"))
        case .declined: notes.append(L("declined", table: "Calendar"))
        case .tentative: notes.append(L("tentative", table: "Calendar"))
        case .active: break
        }
        if showsCalendar { text += " · " + CalendarFormat.escaped(entry.calendar) }
        if !notes.isEmpty { text += " (" + notes.joined(separator: "; ") + ")" }
        return text
    }

    /// For `read_calendar`: the same facts as the native answer, already formatted, plus ISO dates.
    public func toolPayload() -> [String: Any] {
        let iso = DateFormatter()
        iso.locale = Locale(identifier: "en_US_POSIX"); iso.timeZone = TimeZone(identifier: timeZone); iso.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return [
            "source": "Calendar on this Mac",
            "range": ["title": title, "label": rangeLabel, "start": iso.string(from: range.start), "end": iso.string(from: range.end), "timeZone": timeZone],
            "calendars": Array(calendars.prefix(30)),
            "count": activeCount, "shown": shown, "total": total, "truncated": truncated,
            "days": days.map { day -> [String: Any] in
                ["date": day.date.iso, "label": day.label, "events": day.entries.map { entry -> [String: Any] in
                    var value: [String: Any] = ["id": entry.eventID, "time": entry.time, "title": entry.title, "calendar": entry.calendar, "state": entry.state.rawValue,
                                                "allDay": entry.allDay, "recurring": entry.recurring]
                    if let span = entry.span { value["span"] = span; value["starts"] = iso.string(from: entry.start) }
                    if let ends = entry.ends { value["ends"] = iso.string(from: ends) }
                    if let zone = entry.otherZone { value["otherZone"] = zone }
                    if let location = entry.location { value["location"] = location }
                    if let organizer = entry.organizer { value["organizer"] = organizer }
                    if let status = entry.selfStatus { value["selfStatus"] = status.rawValue }
                    if !entry.attendees.isEmpty {
                        value["attendees"] = entry.attendees.map { a -> [String: Any] in
                            var item: [String: Any] = ["name": a.name]
                            if let status = a.status { item["status"] = status.rawValue }
                            if a.isCurrentUser { item["self"] = true }
                            return item
                        }
                    }
                    if entry.attendeesOmitted > 0 { value["attendeesOmitted"] = entry.attendeesOmitted }
                    if let url = entry.url { value["url"] = url }
                    if let notes = entry.notes { value["notes"] = notes }
                    return value
                }]
            },
        ]
    }
}

/// Formatting in code, in the language and time zone of the `Calendar` (tests fix both).
struct CalendarFormat {
    let calendar: Calendar
    let longDay: DateFormatter, longDayYear: DateFormatter, dayYear: DateFormatter, shortDay: DateFormatter, shortDayTime: DateFormatter, time: DateFormatter

    init(calendar: Calendar) {
        self.calendar = calendar
        func make(_ template: String?) -> DateFormatter {
            let f = DateFormatter()
            f.calendar = calendar; f.timeZone = calendar.timeZone; f.locale = calendar.locale ?? .autoupdatingCurrent
            if let template { f.setLocalizedDateFormatFromTemplate(template) } else { f.timeStyle = .short; f.dateStyle = .none }
            return f
        }
        longDayYear = make("EEEEdMMMMy"); dayYear = make("dMMMy")
        longDay = make("EEEEdMMMM"); shortDay = make("EEEdMMM"); shortDayTime = make("EEEdMMMjmm"); time = make(nil)
    }

    /// "Heute, Dienstag, 7. Oktober" (Today, Tuesday, 7 October)
    func dayLabel(_ day: Date, now: Date) -> String {
        // A day of another year says which: a search finds last year's dentist too.
        let text = (calendar.component(.year, from: day) == calendar.component(.year, from: now) ? longDay : longDayYear).string(from: day)
        if calendar.isDate(day, inSameDayAs: now) { return L("Today, %@", table: "Calendar", text) }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)), calendar.isDate(day, inSameDayAs: tomorrow) {
            return L("Tomorrow, %@", table: "Calendar", text)
        }
        return text
    }

    /// The exact period: „Di., 7. Okt., 14:32 – So., 12. Okt.“
    func rangeLabel(_ range: CalendarRange) -> String {
        if range.kind == .search { return L("%@ – %@", table: "Calendar", dayYear.string(from: range.start), dayYear.string(from: range.lastMoment)) }
        let startsAtMidnight = calendar.startOfDay(for: range.start) == range.start
        let start = startsAtMidnight ? shortDay.string(from: range.start) : shortDayTime.string(from: range.start)
        if calendar.isDate(range.start, inSameDayAs: range.lastMoment) {
            return startsAtMidnight ? longDay.string(from: range.start) : L("%@ until the end of the day", table: "Calendar", start)
        }
        return L("%@ – %@", table: "Calendar", start, shortDay.string(from: range.lastMoment))
    }

    func title(of range: CalendarRange, now: Date) -> String {
        switch range.kind {
        case .search: L("Found in Calendar", table: "Calendar")
        case .restOfWeek: L("This week, from now", table: "Calendar")
        case .nextWeek: L("Next week", table: "Calendar")
        case .lastWeek: L("Last week", table: "Calendar")
        case .weekend: L("Weekend", table: "Calendar")
        case .day, .soon: dayLabel(range.start, now: now)
        case .days: L("Your appointments", table: "Calendar")
        case .nextDays: L("Until %@", table: "Calendar", shortDay.string(from: range.lastMoment))
        }
    }

    /// Titles from the calendar are foreign text: one line, limited. Markdown characters are defused only by `markdown`.
    func title(_ raw: String) -> String {
        let line = raw.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return line.isEmpty ? L("(No title)", table: "Calendar") : String(line.prefix(120))
    }

    static func escaped(_ text: String) -> String {
        var out = ""
        for c in text {
            if "\\*_`[]#~<>|".contains(c) { out.append("\\") }
            out.append(c)
        }
        return out
    }
}
