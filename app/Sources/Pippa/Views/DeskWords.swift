import PippaCore
import SwiftUI

/// Plain words, times and symbols of For You.
@MainActor
enum DeskWords {
    /// The language Pippa's UI runs in.
    static var language: String {
        (Bundle.module.preferredLocalizations.first ?? "en").lowercased().hasPrefix("de") ? "de" : "en"
    }

    static var locale: Locale { Locale(identifier: language) }

    static func icon(_ task: PippaTask) -> String {
        switch task.prepares {
        case .morning: "sun.horizon"
        case .evening: "moon.stars"
        case .week: "calendar"
        case .letters: "doc.text.magnifyingglass"
        case .question: "arrow.turn.down.right"
        case .news, nil:
            switch task.trigger?.source {
            case .time?: "clock"
            case .path?: "folder"
            case .page?: "globe"
            case .task?: "arrow.right.circle"
            case .tool(let tool, _)?: tool.hasPrefix("mail") ? "envelope" : tool.hasPrefix("calendar") ? "calendar" : tool.hasPrefix("reminders") ? "checklist" : "bell"
            case nil: "sparkles"
            }
        }
    }

    static func kindLabel(_ kind: ProactiveMatterKind) -> String {
        switch kind {
        case .morningBrief: T("Morning overview", table: "Views")
        case .watchedFile: T("New file", table: "Views")
        case .followUp: T("Follow-up", table: "Views")
        case .routine: T("Task", table: "Views")
        case .calendarChange: T("Calendar change", table: "Views")
        case .reminderDue: T("Due reminder", table: "Views")
        }
    }

    static func kindIcon(_ kind: ProactiveMatterKind) -> String {
        switch kind {
        case .morningBrief: "sun.horizon"
        case .watchedFile: "folder"
        case .followUp: "arrow.turn.down.right"
        case .routine: "repeat"
        case .calendarChange: "calendar"
        case .reminderDue: "bell"
        }
    }

    /// "2 hours ago", "in 3 hours".
    static func relative(_ date: Date, now: Date = Date()) -> String {
        if abs(date.timeIntervalSince(now)) < 60 { return T("Just now", table: "Views") }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: now)
    }

    /// 24-hour like the routines' own sentences ("Every day at 18:00"), whatever the locale's clock.
    static func time(_ date: Date) -> String {
        let parts = Calendar.autoupdatingCurrent.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// "Thu 08:00", or "08:00" for today.
    static func dayAndTime(_ date: Date) -> String {
        let time = time(date)
        if Calendar.autoupdatingCurrent.isDateInToday(date) { return time }
        return date.formatted(Date.FormatStyle(locale: locale).weekday(.abbreviated)) + " " + time
    }
}
