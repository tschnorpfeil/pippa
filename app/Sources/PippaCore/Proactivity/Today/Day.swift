import Foundation

/// One line of the day on the start page: what it is, when, and at most one thing to do with it.
public struct DayLine: Sendable, Equatable, Identifiable {
    /// `call`: at a meeting service Pippa knows, and the person has not left the invitation open.
    public enum Kind: String, Sendable { case event, call, allDay, reminders, documents, forYou, problem }
    public enum Action: Sendable, Equatable {
        case join(MeetingLink)
        case openReminders
        /// Opens this prepared document in the chat, ready to be asked about.
        case openDocument(UUID)
        case openForYou
        case retry
    }

    public let id: String
    public var kind: Kind
    public var title: String
    /// When, and where or how many. The host of a link stands in `action`: the view shows it whole or offers no button.
    public var detail: String
    public var action: Action?
    /// Starts now or is due now: the one line that may carry the accent.
    public var isPressing: Bool
    /// Lower comes first.
    var rank: Int

    public init(id: String, kind: Kind, title: String, detail: String, action: Action? = nil, isPressing: Bool = false, rank: Int = 0) {
        self.id = id; self.kind = kind; self.title = title; self.detail = detail; self.action = action; self.isPressing = isPressing; self.rank = rank
    }
}

/// The person's day in at most five lines, the most urgent first, and what to ask about it. Built from facts by code: no
/// model, no network, no permission. Titles come from other people, so they are cleaned to one line and only shown.
public struct Day: Sendable, Equatable {
    public static let limit = 5
    /// An event counts as "now" this long before and after its start.
    static let around: TimeInterval = 15 * 60

    public var lines: [DayLine]
    /// Nothing waits: a calm sentence that claims only what Pippa could really read.
    public var quiet: Quiet?
    public var suggestion: DaySuggestion?
    /// The next moment these lines change by themselves (an event starts or ends, a reminder comes due, midnight).
    public var nextChange: Date

    public struct Quiet: Sendable, Equatable {
        public var title: String
        public var detail: String
    }

    /// `matters`: what is open in For You.
    public static func make(_ facts: DayFacts, matters: [ProactiveMatter], now: Date, calendar: Calendar, language: String? = nil) -> Day {
        let words = DayWords(calendar: calendar, language: language)
        let today = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? today.addingTimeInterval(86_400)
        let agenda = Agenda(facts.events.items, now: now, today: today, tomorrow: tomorrow)
        let due = DueReminders(facts.reminders.items, now: now, today: today, tomorrow: tomorrow)

        var lines = agenda.lines(words)
        if let line = due.line(words) { lines.append(line) }
        lines += matterLines(matters, words, today: today)
        for (read, integration) in [(facts.events == .failed, Integration.calendar), (facts.reminders == .failed, .reminders)] where read {
            lines.append(DayLine(id: "problem:\(integration.rawValue)", kind: .problem,
                                 title: L("Couldn’t read %@ just now", table: "Today", language: language, integration.appName),
                                 detail: "", action: .retry, isPressing: false, rank: 9))
        }
        let ordered = lines.enumerated().sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }.map(\.element)
        return Day(lines: Array(ordered.prefix(limit)), quiet: ordered.isEmpty ? quiet(facts, words) : nil,
                   suggestion: DaySuggestion.make(agenda: agenda, due: due, words: words),
                   nextChange: ([tomorrow] + agenda.changes + due.changes).filter { $0 > now }.min() ?? tomorrow)
    }

    /// New documents are one line, everything else that waits in For You another. The morning brief and the note before a
    /// meeting repeat what the day already says, so they never lead.
    private static func matterLines(_ matters: [ProactiveMatter], _ words: DayWords, today: Date) -> [DayLine] {
        let documents = matters.filter { $0.kind == .watchedFile }
        let rest = matters.filter { $0.kind != .watchedFile }
        let others = rest.filter { !$0.repeatsTheDay } + rest.filter(\.repeatsTheDay)
        var lines: [DayLine] = []
        if let first = documents.first {
            // The file says what it is; its folder and time say that it is new.
            let file = first.preparedFiles.first.map { URL(fileURLWithPath: $0) }
            let folder = file.map { words.title($0.deletingLastPathComponent().lastPathComponent) }
            lines.append(DayLine(id: "documents", kind: .documents, title: words.title(file?.lastPathComponent ?? first.title, more: documents.count - 1),
                                 detail: [folder, words.moment(first.updatedAt, today: today)].compactMap(\.self).joined(separator: " · "),
                                 action: documents.count == 1 ? .openDocument(first.id) : .openForYou, isPressing: false, rank: 5))
        }
        if let first = others.first {
            lines.append(DayLine(id: "for-you", kind: .forYou, title: words.title(first.title, more: others.count - 1),
                                 detail: words.inForYou, action: .openForYou, isPressing: false, rank: 6))
        }
        return lines
    }

    private static func quiet(_ facts: DayFacts, _ words: DayWords) -> Quiet {
        let detail = switch (facts.events, facts.reminders) {
        case (.items, .items): L("No more events and no reminders due.", table: "Today", language: words.language)
        case (.items, _): L("No more events in your calendar.", table: "Today", language: words.language)
        case (_, .items): L("No reminders due.", table: "Today", language: words.language)
        default: L("Nothing new in For You.", table: "Today", language: words.language)
        }
        return Quiet(title: L("All clear for today", table: "Today", language: words.language), detail: detail)
    }
}

extension ProactiveMatter {
    /// The brief and the note before a meeting say what the start page already shows.
    var repeatsTheDay: Bool { kind == .morningBrief || matterKey.hasPrefix("meeting-prep:") }
}

extension CalendarEvent {
    var isUnanswered: Bool { selfStatus == .pending }
}

/// Today's and tomorrow's events that still matter, sorted into what is on, what comes and what fills the day.
struct Agenda {
    /// Starts within a quarter of an hour, or did.
    private(set) var now: [CalendarEvent] = []
    /// Longer under way.
    private(set) var running: [CalendarEvent] = []
    /// Later today.
    private(set) var later: [CalendarEvent] = []
    private(set) var allDay: [CalendarEvent] = []
    private(set) var tomorrow: [CalendarEvent] = []
    /// The moments one of these changes its place.
    private(set) var changes: [Date] = []
    private let today: Date
    private let hasMoreToday: Bool

    /// The next event with a time that has not started: today's, else the first one tomorrow.
    let upcoming: CalendarEvent?
    let upcomingTomorrow: CalendarEvent?

    init(_ events: [CalendarEvent], now moment: Date, today: Date, tomorrow end: Date) {
        self.today = today
        // The same event in two calendars is one event.
        let active = Dictionary(grouping: events.filter { $0.status != .cancelled && !$0.declined }) {
            "\($0.title)|\($0.start.timeIntervalSince1970)|\($0.end.timeIntervalSince1970)|\($0.allDay)"
        }.values.map(Self.merged).sorted { ($0.start, $0.end, $0.title) < ($1.start, $1.end, $1.title) }
        for event in active {
            if event.allDay {
                if event.start < end, event.end > today, event.end > moment { allDay.append(event) }
                continue
            }
            if event.start >= end { tomorrow.append(event); continue }
            // Without a length, or shorter than that, it still counts for a quarter of an hour.
            let over = max(event.end, event.start.addingTimeInterval(Day.around))
            guard over > moment else { continue }
            let soon = event.start.addingTimeInterval(-Day.around), begun = event.start.addingTimeInterval(Day.around)
            changes += [soon, event.start, begun, over]
            if moment < soon { later.append(event) }
            else if moment < begun { now.append(event) } else { running.append(event) }
        }
        // At the same time, what the person agreed to goes before an open invitation.
        now = now.filter { !$0.isUnanswered } + now.filter(\.isUnanswered)
        let coming = active.filter { !$0.allDay && $0.start > moment }
        hasMoreToday = coming.contains { $0.start < end }
        // An invitation the person has not answered is nothing to prepare for yet.
        let timed = coming.filter { !$0.isUnanswered }
        upcoming = timed.first { $0.start < end }
        upcomingTomorrow = timed.first { $0.start >= end }
    }

    /// One copy with what the others add: the link, the place. A copy still waiting for an answer adds nothing to one the
    /// person agreed to, so a second invitation of the same name can't hang its link on an appointment.
    private static func merged(_ copies: [CalendarEvent]) -> CalendarEvent {
        guard copies.count > 1 else { return copies[0] }
        let answered = copies.filter { !$0.isUnanswered }
        let all = (answered.isEmpty ? copies : answered).sorted { $0.id < $1.id }
        let links = all.map(MeetingLink.find)
        var one = all[links.firstIndex { $0?.isKnownService == true } ?? links.firstIndex { $0 != nil } ?? 0]
        one.location = one.location ?? all.compactMap(\.location).first
        if one.attendees.isEmpty { one.attendees = all.first { !$0.attendees.isEmpty }?.attendees ?? [] }
        return one
    }

    /// Anyone can send an invitation with a link in it, so only this kind of link gives a line the accent, the video symbol
    /// or a better place.
    private static func isCall(_ event: CalendarEvent) -> Bool {
        !event.allDay && MeetingLink.find(in: event)?.isKnownService == true
    }

    /// At most two: what is on or next, and what follows. Tomorrow shows only when nothing more comes today.
    func lines(_ words: DayWords) -> [DayLine] {
        let joinable = running.filter(Self.isCall).reversed(), others = running.filter { !Self.isCall($0) }.reversed()
        var ranked = now.map { ($0, 0) } + joinable.map { ($0, 1) } + later.map { ($0, 3) } + others.map { ($0, 7) }
        if ranked.count < 2 { ranked += allDay.map { ($0, 7) } }
        if !hasMoreToday, ranked.count < 2 { ranked += tomorrow.prefix(1).map { ($0, 8) } }
        var hasAccent = false
        return ranked.prefix(2).map { event, rank in
            let link = event.allDay ? nil : MeetingLink.find(in: event), isCall = Self.isCall(event), hasButton = link != nil && rank != 8
            let when = event.allDay ? words.allDay : rank == 8 ? words.tomorrow(event.start)
                : event.start < today ? words.until(event.end, today: today) : words.span(event)
            // One accent, also when two things start together.
            let isPressing = rank == 0 && !hasAccent && !event.isUnanswered && (link == nil || isCall)
            hasAccent = hasAccent || isPressing
            return DayLine(id: "event:\(event.id)|\(event.start.timeIntervalSince1970)", kind: event.allDay ? .allDay : isCall ? .call : .event,
                           title: words.title(event.title), detail: [when, event.isUnanswered ? words.unanswered : hasButton ? nil : DayWords.place(event)].compactMap(\.self).joined(separator: " · "),
                           action: hasButton ? link.map(DayLine.Action.join) : nil, isPressing: isPressing, rank: rank)
        }
    }
}

/// Reminders due today or before, the most pressing first.
struct DueReminders {
    let today: [ReminderItem]
    let overdue: [ReminderItem]
    /// One of them has a time that has come, or comes within the hour.
    let isPressing: Bool
    let changes: [Date]
    private let start: Date
    var count: Int { today.count + overdue.count }

    init(_ items: [ReminderItem], now: Date, today start: Date, tomorrow: Date) {
        self.start = start
        func weight(_ item: ReminderItem) -> Int { ["high": 0, "medium": 1, "low": 3][item.priority ?? ""] ?? 2 }
        let due = items.compactMap { item in item.due.map { (item, $0) } }.filter { $0.1 < tomorrow }
        // Today: those with a time by the clock, then the rest by priority. Before today: the latest first, because what
        // has been overdue for months can wait another line.
        let timed = due.filter { $0.1 >= start && $0.0.dueHasTime }.sorted { ($0.1, $0.0.title) < ($1.1, $1.0.title) }
        let untimed = due.filter { $0.1 >= start && !$0.0.dueHasTime }.sorted { (weight($0.0), $0.0.title) < (weight($1.0), $1.0.title) }
        today = (timed + untimed).map(\.0)
        overdue = due.filter { $0.1 < start }.sorted { ($1.1, $0.0.title) < ($0.1, $1.0.title) }.map(\.0)
        let hour: TimeInterval = 3600
        isPressing = timed.contains { $0.1.addingTimeInterval(-hour) <= now }
        changes = timed.flatMap { [$0.1.addingTimeInterval(-hour), $0.1] }
    }

    func line(_ words: DayWords) -> DayLine? {
        guard let first = today.first ?? overdue.first, let due = first.due else { return nil }
        let detail = if count > 1 {
            [today.isEmpty ? nil : words.dueToday(today.count),
             overdue.isEmpty ? nil : words.overdue(overdue.count)].compactMap(\.self).joined(separator: " · ")
        } else if due < start {
            words.overdue(since: due, today: start)
        } else if first.dueHasTime {
            words.dueAt(due)
        } else {
            words.dueToday
        }
        return DayLine(id: "reminders", kind: .reminders, title: words.title(first.title, more: count - 1), detail: detail,
                       action: .openReminders, isPressing: false, rank: isPressing ? 2 : 4)
    }
}
