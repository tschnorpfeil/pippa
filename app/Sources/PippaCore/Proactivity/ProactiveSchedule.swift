import CryptoKit
import Foundation

/// When something happens again and again, or once, always in the person's local time zone.
/// Weekdays use `Calendar` numbering: 1 = Sunday, 2 = Monday … 7 = Saturday.
public enum ProactiveSchedule: Codable, Sendable, Equatable, Hashable {
    case daily(hour: Int, minute: Int)
    /// Monday through Friday (`ProactiveSchedule.workWeek`).
    case weekdays(hour: Int, minute: Int)
    /// `weekdays` in `1...7`, sorted and deduplicated; empty falls back to Monday.
    case weekly(weekdays: [Int], hour: Int, minute: Int)
    /// `day` in `1...31`; months without that day fire on their last day.
    case monthly(day: Int, hour: Int, minute: Int)
    /// `minutes` in `15...1440`.
    case interval(minutes: Int)
    case once(at: Date)

    public static let workWeek = [2, 3, 4, 5, 6]
    public static let intervalRange = 15...1440

    /// The same schedule with every value inside its valid range.
    public var normalized: ProactiveSchedule {
        switch self {
        case .daily(let hour, let minute):
            return .daily(hour: Self.clampHour(hour), minute: Self.clampMinute(minute))
        case .weekdays(let hour, let minute):
            return .weekdays(hour: Self.clampHour(hour), minute: Self.clampMinute(minute))
        case .weekly(let weekdays, let hour, let minute):
            return .weekly(weekdays: Self.normalizedWeekdays(weekdays), hour: Self.clampHour(hour), minute: Self.clampMinute(minute))
        case .monthly(let day, let hour, let minute):
            return .monthly(day: min(max(day, 1), 31), hour: Self.clampHour(hour), minute: Self.clampMinute(minute))
        case .interval(let minutes):
            return .interval(minutes: Self.clampInterval(minutes))
        case .once:
            return self
        }
    }

    public static func normalizedWeekdays(_ weekdays: [Int]) -> [Int] {
        let valid = Array(Set(weekdays.filter { (1...7).contains($0) })).sorted()
        return valid.isEmpty ? [2] : valid
    }

    public static func clampInterval(_ minutes: Int) -> Int {
        min(max(minutes, intervalRange.lowerBound), intervalRange.upperBound)
    }

    static func clampHour(_ value: Int) -> Int { min(max(value, 0), 23) }
    static func clampMinute(_ value: Int) -> Int { min(max(value, 0), 59) }

    /// The times in plain everyday words, for lists and cards.
    public func humanSummary(language: String, calendar: Calendar = .autoupdatingCurrent) -> String {
        let de = RoutineText.isGerman(language)
        switch normalized {
        case .daily(let hour, let minute):
            let time = RoutineText.time(hour, minute)
            return de ? "Täglich um \(time)" : "Every day at \(time)"
        case .weekdays(let hour, let minute):
            let time = RoutineText.time(hour, minute)
            return de ? "Werktags um \(time)" : "Weekdays at \(time)"
        case .weekly(let weekdays, let hour, let minute):
            let time = RoutineText.time(hour, minute)
            if weekdays == ProactiveSchedule.workWeek {
                return de ? "Werktags um \(time)" : "Weekdays at \(time)"
            }
            if weekdays == Array(1...7) {
                return de ? "Täglich um \(time)" : "Every day at \(time)"
            }
            // Monday first, as people read a week.
            let names = RoutineText.mondayFirst(weekdays).map { RoutineText.weekdayShort($0, de: de) }.joined(separator: ", ")
            return de ? "\(names) um \(time)" : "\(names) at \(time)"
        case .monthly(let day, let hour, let minute):
            let time = RoutineText.time(hour, minute)
            return de ? "Am \(day). jeden Monats um \(time)" : "Monthly on day \(day) at \(time)"
        case .interval(let minutes):
            if minutes % 60 == 0 {
                let hours = minutes / 60
                if hours == 1 { return de ? "Stündlich" : "Every hour" }
                return de ? "Alle \(hours) Stunden" : "Every \(hours) hours"
            }
            return de ? "Alle \(minutes) Minuten" : "Every \(minutes) minutes"
        case .once(let date):
            let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            let time = RoutineText.time(c.hour ?? 0, c.minute ?? 0)
            let day = c.day ?? 1, month = c.month ?? 1, year = c.year ?? 1970
            if de { return String(format: "Einmalig am %02d.%02d.%04d um ", day, month, year) + time }
            return "Once on \(day) \(RoutineText.monthShort(month)) \(year) at \(time)"
        }
    }
}

/// Small deterministic text helpers shared by schedules and the prepared texts (no `L(...)`: product text in
/// both languages is chosen by `language`, as in `MorningBriefBuilder`).
enum RoutineText {
    static func isGerman(_ language: String?) -> Bool {
        (language ?? "").lowercased().hasPrefix("de")
    }

    static func resolvedGerman(_ language: String?, calendar: Calendar) -> Bool {
        let raw = (language ?? calendar.locale?.identifier ?? Locale.current.identifier).lowercased()
        return raw.hasPrefix("de")
    }

    static func time(_ hour: Int, _ minute: Int) -> String {
        String(format: "%02d:%02d", hour, minute)
    }

    static func weekdayShort(_ weekday: Int, de: Bool) -> String {
        let en = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        let ge = ["So", "Mo", "Di", "Mi", "Do", "Fr", "Sa"]
        let index = min(max(weekday, 1), 7) - 1
        return de ? ge[index] : en[index]
    }

    static func monthShort(_ month: Int) -> String {
        let names = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        return names[min(max(month, 1), 12) - 1]
    }

    /// Calendar weekdays (1 = Sunday) in Monday-first order.
    static func mondayFirst(_ weekdays: [Int]) -> [Int] {
        weekdays.sorted { ($0 + 5) % 7 < ($1 + 5) % 7 }
    }

    /// One line, collapsed whitespace, no control or bidi characters, at most `limit` characters.
    static func cleanLine(_ raw: String, fallback: String, limit: Int = 100) -> String {
        let scrubbed = String(String.UnicodeScalarView(raw.unicodeScalars.filter { !isUnsafeScalar($0) || $0 == "\n" || $0 == "\t" }))
        let collapsed = scrubbed
            .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return fallback }
        return String(collapsed.prefix(limit))
    }

    /// Control characters, bidi overrides/isolates and zero-width characters.
    static func isUnsafeScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x00...0x1F, 0x7F...0x9F: return true
        case 0x200B...0x200F, 0x202A...0x202E, 0x2066...0x2069, 0x061C, 0xFEFF: return true
        default: return false
        }
    }

    static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).hexString
    }
}
