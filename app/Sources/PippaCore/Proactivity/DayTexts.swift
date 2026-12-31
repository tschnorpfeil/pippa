import Foundation

// Deterministic 0-token builders for routines (DE and EN, chosen by `language` as in `MorningBriefBuilder`).
// Every draft's `sourceVersion` is a SHA-256 of what it shows. Untrusted titles and places appear only in `summary`;
// `preparedPrompt` is always a fixed sentence, so nothing read from a calendar can become an instruction.

/// Already-read inputs for the Evening Preview and the Weekly Review.
public struct RoutineDigestInput: Sendable {
    public let now: Date
    public let events: [CalendarEvent]
    public let reminders: [ReminderItem]
    public let openMatters: [ProactiveMatter]
    public let calendar: Calendar
    public let language: String?

    public init(now: Date, events: [CalendarEvent] = [], reminders: [ReminderItem] = [], openMatters: [ProactiveMatter] = [],
                calendar: Calendar = .autoupdatingCurrent, language: String? = nil) {
        self.now = now; self.events = events; self.reminders = reminders; self.openMatters = openMatters
        self.calendar = calendar; self.language = language
    }
}

/// Shared formatting for the builders.
enum RoutineDigestFormat {
    static let maxListed = 5

    struct Formatters {
        let day: DateFormatter
        let time: DateFormatter
        let de: Bool
    }

    static func formatters(de: Bool, calendar: Calendar) -> Formatters {
        let locale = Locale(identifier: de ? "de_DE" : "en_US")
        let day = DateFormatter()
        day.calendar = calendar; day.timeZone = calendar.timeZone; day.locale = locale
        day.setLocalizedDateFormatFromTemplate("EEEdMMM")
        let time = DateFormatter()
        time.calendar = calendar; time.timeZone = calendar.timeZone; time.locale = locale
        time.dateFormat = "HH:mm"
        return Formatters(day: day, time: time, de: de)
    }

    /// Active (not cancelled, not declined) events overlapping `[start, end)`, all-day first, then by start.
    static func activeEvents(_ events: [CalendarEvent], from start: Date, to end: Date) -> [CalendarEvent] {
        events.filter { event in
            guard event.status != .cancelled, !event.declined else { return false }
            return (event.end > start || (event.end == event.start && event.start >= start)) && event.start < end
        }
        .sorted { a, b in
            if a.allDay != b.allDay { return a.allDay }
            return (a.start, a.title) < (b.start, b.title)
        }
    }

    static func openMatters(_ matters: [ProactiveMatter], excluding kinds: Set<ProactiveMatterKind>) -> [ProactiveMatter] {
        matters.filter { !kinds.contains($0.kind) && ($0.state == .open || $0.state == .offered) }
            .sorted { ($0.updatedAt, $0.title) > ($1.updatedAt, $1.title) }
    }

    static func eventLine(_ event: CalendarEvent, _ f: Formatters, withDay: Bool) -> String {
        let title = RoutineText.cleanLine(event.title, fallback: f.de ? "(Ohne Titel)" : "(No title)")
        let time = event.allDay ? (f.de ? "Ganztägig" : "All day") : f.time.string(from: event.start)
        return withDay ? "• \(f.day.string(from: event.start)) \(time) \(title)" : "• \(time) \(title)"
    }

    static func more(_ extra: Int, de: Bool) -> String {
        de ? "… und \(extra) weitere" : "… and \(extra) more"
    }

    static func count(_ n: Int, de: Bool, one: (String, String), many: (String, String)) -> String {
        n == 1 ? (de ? one.0 : one.1) : "\(n) " + (de ? many.0 : many.1)
    }
}

// MARK: - Evening Preview

/// Tomorrow's appointments, what is still due today and open items. Quiet when tomorrow is empty and nothing is open.
public enum EveningPreviewBuilder {
    public static func matterKey(for dayKey: String) -> String { "evening-preview:\(dayKey)" }

    public static func draft(_ input: RoutineDigestInput) -> ProactiveMatterDraft? {
        let calendar = input.calendar
        let de = RoutineText.resolvedGerman(input.language, calendar: calendar)
        let todayStart = calendar.startOfDay(for: input.now)
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: todayStart),
              let dayAfter = calendar.date(byAdding: .day, value: 2, to: todayStart)
        else { return nil }
        let events = RoutineDigestFormat.activeEvents(input.events, from: tomorrow, to: dayAfter)
        let due = input.reminders.filter { ($0.due ?? .distantFuture) < tomorrow }
            .sorted { (($0.due ?? .distantFuture), $0.title) < (($1.due ?? .distantFuture), $1.title) }
        let matters = RoutineDigestFormat.openMatters(input.openMatters, excluding: [.morningBrief])
            .filter { !$0.matterKey.hasPrefix("evening-preview:") }
        guard !events.isEmpty || !due.isEmpty || !matters.isEmpty else { return nil }

        let f = RoutineDigestFormat.formatters(de: de, calendar: calendar)
        let dayKey = ProactiveMatterStore.dayKey(for: tomorrow, calendar: calendar)
        let title = (de ? "Morgen · " : "Tomorrow · ") + f.day.string(from: tomorrow)
        var sections: [String] = []
        if events.isEmpty {
            sections.append(de ? "Morgen stehen keine Termine an." : "No appointments tomorrow.")
        } else {
            var lines = [RoutineDigestFormat.count(events.count, de: de, one: ("1 Termin morgen", "1 appointment tomorrow"),
                                                   many: ("Termine morgen", "appointments tomorrow"))]
            lines += events.prefix(RoutineDigestFormat.maxListed).map { RoutineDigestFormat.eventLine($0, f, withDay: false) }
            if events.count > RoutineDigestFormat.maxListed { lines.append(RoutineDigestFormat.more(events.count - RoutineDigestFormat.maxListed, de: de)) }
            sections.append(lines.joined(separator: "\n"))
        }
        if !due.isEmpty {
            var lines = [RoutineDigestFormat.count(due.count, de: de, one: ("1 Erinnerung heute noch offen", "1 reminder still open today"),
                                                   many: ("Erinnerungen heute noch offen", "reminders still open today"))]
            for reminder in due.prefix(RoutineDigestFormat.maxListed) {
                let name = RoutineText.cleanLine(reminder.title, fallback: de ? "(Ohne Titel)" : "(No title)")
                let overdue = (reminder.due ?? .distantFuture) < todayStart
                lines.append("• \(name)" + (overdue ? (de ? " (überfällig)" : " (overdue)") : ""))
            }
            if due.count > RoutineDigestFormat.maxListed { lines.append(RoutineDigestFormat.more(due.count - RoutineDigestFormat.maxListed, de: de)) }
            sections.append(lines.joined(separator: "\n"))
        }
        if !matters.isEmpty {
            var lines = [RoutineDigestFormat.count(matters.count, de: de, one: ("1 offener Hinweis", "1 open item"),
                                                   many: ("offene Hinweise", "open items"))]
            lines += matters.prefix(RoutineDigestFormat.maxListed).map { "• " + RoutineText.cleanLine($0.title, fallback: de ? "Hinweis" : "Item") }
            if matters.count > RoutineDigestFormat.maxListed { lines.append(RoutineDigestFormat.more(matters.count - RoutineDigestFormat.maxListed, de: de)) }
            sections.append(lines.joined(separator: "\n"))
        }
        let summary = sections.joined(separator: "\n\n")
        return ProactiveMatterDraft(
            kind: .routine, matterKey: matterKey(for: dayKey), sourceRef: "routine:evening-preview:\(dayKey)",
            sourceVersion: RoutineText.sha256([dayKey, title, summary].joined(separator: "\n---\n")),
            title: title, summary: summary,
            preparedPrompt: de
                ? "Gib mir eine kurze, ruhige Vorschau auf morgen: meine Termine, was heute noch offen ist und was ich vorbereiten sollte."
                : "Give me a short, calm preview of tomorrow: my appointments, what is still open today, and anything I should prepare.")
    }
}

// MARK: - Weekly Review

/// The next seven days: appointments per day, the busiest day, overlaps, overdue and due reminders, open items.
/// Quiet for a completely empty week.
public enum WeeklyReviewBuilder {
    public struct Overlap: Sendable, Equatable {
        public let first: CalendarEvent
        public let second: CalendarEvent
    }

    public static func matterKey(for weekStartDayKey: String) -> String { "weekly-review:\(weekStartDayKey)" }

    /// Overlapping confirmed (not tentative, cancelled or declined) timed appointments, in start order.
    public static func overlaps(_ events: [CalendarEvent]) -> [Overlap] {
        let timed = events.filter { !$0.allDay && $0.status != .cancelled && $0.status != .tentative && !$0.declined && $0.end > $0.start }
            .sorted { ($0.start, $0.end, $0.title) < ($1.start, $1.end, $1.title) }
        var result: [Overlap] = []
        for (i, a) in timed.enumerated() {
            for b in timed[(i + 1)...] {
                guard b.start < a.end else { break }
                result.append(Overlap(first: a, second: b))
            }
        }
        return result
    }

    public static func draft(_ input: RoutineDigestInput) -> ProactiveMatterDraft? {
        let calendar = input.calendar
        let de = RoutineText.resolvedGerman(input.language, calendar: calendar)
        let start = calendar.startOfDay(for: input.now)
        guard let end = calendar.date(byAdding: .day, value: 7, to: start) else { return nil }
        let events = RoutineDigestFormat.activeEvents(input.events, from: start, to: end)
        let due = input.reminders.filter { ($0.due ?? .distantFuture) < end }
        let overdue = due.filter { ($0.due ?? .distantFuture) < start }
            .sorted { (($0.due ?? .distantFuture), $0.title) < (($1.due ?? .distantFuture), $1.title) }
        let matters = RoutineDigestFormat.openMatters(input.openMatters, excluding: [.morningBrief])
            .filter { !$0.matterKey.hasPrefix("weekly-review:") }
        guard !events.isEmpty || !due.isEmpty || !matters.isEmpty else { return nil }

        let f = RoutineDigestFormat.formatters(de: de, calendar: calendar)
        let weekKey = ProactiveMatterStore.dayKey(for: start, calendar: calendar)
        let title = (de ? "Wochenüberblick · ab " : "Weekly Review · from ") + f.day.string(from: start)
        var sections: [String] = []

        if events.isEmpty {
            sections.append(de ? "Keine Termine in den nächsten sieben Tagen." : "No appointments in the next seven days.")
        } else {
            var lines = [RoutineDigestFormat.count(events.count, de: de, one: ("1 Termin in 7 Tagen", "1 appointment in 7 days"),
                                                   many: ("Termine in 7 Tagen", "appointments in 7 days"))]
            // Appointments per day (by start day, within the week).
            var perDay: [(day: Date, count: Int)] = []
            for offset in 0..<7 {
                guard let day = calendar.date(byAdding: .day, value: offset, to: start) else { continue }
                let n = events.filter { calendar.isDate(max($0.start, start), inSameDayAs: day) }.count
                if n > 0 { perDay.append((day, n)) }
            }
            if let busiest = perDay.max(by: { $0.count < $1.count || ($0.count == $1.count && $0.day > $1.day) }) {
                lines.append((de ? "Vollster Tag: " : "Busiest day: ") + "\(f.day.string(from: busiest.day)) (\(busiest.count))")
            }
            lines.append(perDay.map { "\(f.day.string(from: $0.day)): \($0.count)" }.joined(separator: " · "))
            sections.append(lines.joined(separator: "\n"))

            let clashes = overlaps(events)
            if !clashes.isEmpty {
                var clashLines = [RoutineDigestFormat.count(clashes.count, de: de, one: ("1 Überschneidung", "1 overlap"),
                                                            many: ("Überschneidungen", "overlaps"))]
                for clash in clashes.prefix(3) {
                    let a = RoutineText.cleanLine(clash.first.title, fallback: de ? "(Ohne Titel)" : "(No title)", limit: 60)
                    let b = RoutineText.cleanLine(clash.second.title, fallback: de ? "(Ohne Titel)" : "(No title)", limit: 60)
                    clashLines.append("• \(f.day.string(from: clash.second.start)) \(f.time.string(from: clash.second.start)): \(a) ↔ \(b)")
                }
                if clashes.count > 3 { clashLines.append(RoutineDigestFormat.more(clashes.count - 3, de: de)) }
                sections.append(clashLines.joined(separator: "\n"))
            }
        }
        if !due.isEmpty {
            var lines = [RoutineDigestFormat.count(due.count, de: de, one: ("1 fällige Erinnerung", "1 due reminder"),
                                                   many: ("fällige Erinnerungen", "due reminders"))]
            if !overdue.isEmpty {
                lines.append(de ? "davon \(overdue.count) überfällig" : "\(overdue.count) of them overdue")
                lines += overdue.prefix(RoutineDigestFormat.maxListed).map {
                    "• " + RoutineText.cleanLine($0.title, fallback: de ? "(Ohne Titel)" : "(No title)") + (de ? " (überfällig)" : " (overdue)")
                }
                if overdue.count > RoutineDigestFormat.maxListed { lines.append(RoutineDigestFormat.more(overdue.count - RoutineDigestFormat.maxListed, de: de)) }
            }
            sections.append(lines.joined(separator: "\n"))
        }
        let watchedFiles = matters.filter { $0.kind == .watchedFile }
        let otherMatters = matters.filter { $0.kind != .watchedFile }
        if !watchedFiles.isEmpty {
            var lines = [RoutineDigestFormat.count(
                watchedFiles.count, de: de,
                one: ("1 offenes Dokument wartet auf einen Blick", "1 open document waiting for a look"),
                many: ("offene Dokumente warten auf einen Blick", "open documents waiting for a look")
            )]
            lines += watchedFiles.prefix(RoutineDigestFormat.maxListed).map {
                "• " + RoutineText.cleanLine($0.title, fallback: de ? "Dokument" : "Document")
            }
            if watchedFiles.count > RoutineDigestFormat.maxListed {
                lines.append(RoutineDigestFormat.more(watchedFiles.count - RoutineDigestFormat.maxListed, de: de))
            }
            sections.append(lines.joined(separator: "\n"))
        }
        if !otherMatters.isEmpty {
            sections.append(RoutineDigestFormat.count(otherMatters.count, de: de, one: ("1 offener Hinweis", "1 open item"),
                                                      many: ("offene Hinweise", "open items")))
        }
        let summary = sections.joined(separator: "\n\n")
        return ProactiveMatterDraft(
            kind: .routine, matterKey: matterKey(for: weekKey), sourceRef: "routine:weekly-review:\(weekKey)",
            sourceVersion: RoutineText.sha256([weekKey, title, summary].joined(separator: "\n---\n")),
            title: title, summary: summary,
            preparedPrompt: de
                ? "Geh mit mir ruhig durch die nächsten sieben Tage: volle Tage, Überschneidungen, offene Dokumente und was überfällig ist."
                : "Walk me calmly through the next seven days: busy days, overlaps, open documents, and what is overdue.")
    }
}
