import Foundation

/// `calendar_read` with words: the appointments that have all of them in title, place, notes or people, whatever their
/// case and accents.
enum CalendarSearch {
    static func matches(_ fetch: CalendarFetch, query: String, now: Date, wholeWindow: Bool) -> CalendarFetch {
        let words = fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
        var found = fetch.events.filter { event in
            let text = fold(([event.title, event.location, event.notes, event.organizer] + event.attendees.map(\.name)).compactMap { $0 }.joined(separator: "\n"))
            return words.allSatisfy(text.contains)
        }
        if wholeWindow { found = thinned(found, now: now) }
        let total = found.count
        // Nearest to today first, when there are more than one answer shows.
        let nearest = found.sorted { abs($0.start.timeIntervalSince(now)) < abs($1.start.timeIntervalSince(now)) }.prefix(CalendarReader.limit)
        return CalendarFetch(events: nearest.sorted { ($0.start, $0.title) < ($1.start, $1.title) }, total: total, calendars: fetch.calendars)
    }

    /// Of a repeating appointment only the last date and the next two: a weekly class fills three years otherwise.
    private static func thinned(_ events: [CalendarEvent], now: Date) -> [CalendarEvent] {
        var kept: [CalendarEvent] = []
        for (_, dates) in Dictionary(grouping: events, by: { $0.recurring ? $0.id : "\($0.id)|\($0.start.timeIntervalSinceReferenceDate)" }) {
            guard dates.first?.recurring == true else { kept += dates; continue }
            let sorted = dates.sorted { $0.start < $1.start }
            kept += sorted.filter { $0.end <= now }.suffix(1) + sorted.filter { $0.end > now }.prefix(2)
        }
        return kept
    }

    private static func fold(_ text: String) -> String { text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
}
