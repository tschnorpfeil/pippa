import Foundation

/// When "Later" brings something back: moments people think in, not hours to count.
public struct LaterChoice: Sendable, Equatable, Identifiable {
    public enum When: String, Sendable { case thisMorning, thisEvening, tomorrowMorning, monday, nextMonday }

    public static let morningHour = 8
    public static let eveningHour = 18

    public let when: When
    public let date: Date
    public var id: String { when.rawValue }

    /// The choices that make sense at `now`, soonest first; the first one is what a swipe or a key takes.
    public static func choices(now: Date, calendar: Calendar) -> [LaterChoice] {
        let today = calendar.startOfDay(for: now)
        func at(_ hour: Int, days: Int) -> Date? {
            calendar.date(byAdding: .day, value: days, to: today).flatMap { calendar.date(bySettingHour: hour, minute: 0, second: 0, of: $0) }
        }
        var found: [LaterChoice] = []
        func add(_ when: When, _ date: Date?) {
            guard let date else { return }
            found.append(LaterChoice(when: when, date: date))
        }
        // In the small hours "tomorrow morning" would mean the morning after next to half of all people.
        let night = calendar.component(.hour, from: now) < 5
        if night { add(.thisMorning, at(morningHour, days: 0)) }
        // An evening less than an hour away is not later.
        if let evening = at(eveningHour, days: 0), evening.timeIntervalSince(now) >= 3600 { add(.thisEvening, evening) }
        if !night { add(.tomorrowMorning, at(morningHour, days: 1)) }
        let weekday = calendar.component(.weekday, from: now)   // 1 = Sunday, 2 = Monday
        let untilMonday = (2 - weekday + 7) % 7
        // On a Sunday tomorrow already is Monday.
        if untilMonday == 0 { add(.nextMonday, at(morningHour, days: 7)) } else if untilMonday > 1 || night { add(.monday, at(morningHour, days: untilMonday)) }
        return found
    }

    public func title(language: String? = nil) -> String {
        switch when {
        case .thisMorning: L("This morning", table: "Today", language: language)
        case .thisEvening: L("This evening", table: "Today", language: language)
        case .tomorrowMorning: L("Tomorrow morning", table: "Today", language: language)
        case .monday: L("Monday", table: "Today", language: language)
        case .nextMonday: L("Next Monday", table: "Today", language: language)
        }
    }
}
