import AppKit
import PippaCore
import SwiftUI

/// The person's day on the start page: at most five lines, each with one thing to do. Stands below the composer, so
/// nothing above it moves when the day arrives or changes.
struct DayCard: View {
    @ObservedObject var today: TodayModel
    @ObservedObject var day: DayModel
    /// Too narrow for a line's title and its details side by side.
    var isNarrow: Bool

    init(today: TodayModel, isNarrow: Bool) {
        self.today = today; day = today.day; self.isNarrow = isNarrow
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if day.presence == .asks { asks } else { header; content }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .raised(Radius.card)
        .animation(Theme.arrive, value: day.day)
        .animation(Theme.arrive, value: day.isSettled)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(T("Today", table: "Today"))
    }

    private var header: some View {
        HStack(spacing: Space.m) {
            Text(T("Today", table: "Today")).font(Typo.callout.weight(.semibold)).foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            Text(Date().formatted(Date.FormatStyle(locale: RoutineUI.locale).weekday(.wide).day().month(.wide)))
                .font(Typo.footnote).foregroundStyle(Theme.ink2).lineLimit(1)
            Spacer(minLength: Space.m)
            GhostButton(title: T("Hide my day from the start page", table: "Today"), symbol: "eye.slash", compact: true) { today.setShowsDay(false) }
        }
        .padding(.leading, Space.card).padding(.trailing, Space.m).padding(.vertical, Space.m)
    }

    @ViewBuilder private var content: some View {
        if let now = day.day {
            if let quiet = now.quiet {
                row(symbol: "sun.max", title: quiet.title, detail: quiet.detail)
            }
            ForEach(now.lines) { line in
                SettingsDivider()
                DayRow(line: line, isNarrow: isNarrow) { act(line) }
                    .transition(.opacity)
            }
        } else {
            // The first look takes a moment at most: words only when it takes longer than the page waits for it.
            row(symbol: "calendar", title: T("Looking at your day…", table: "Today"), detail: "")
                .opacity(day.isSettled ? 1 : 0)
                .accessibilityHidden(!day.isSettled)
        }
    }

    private func row(symbol: String, title: String, detail: String) -> some View {
        VStack(spacing: 0) {
            SettingsDivider()
            DayRow(line: DayLine(id: "note", kind: .allDay, title: title, detail: detail), symbol: symbol, isNarrow: isNarrow) {}
        }
    }

    /// Before the first yes: what would show, that it stays here, and a no that counts for good.
    private var asks: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(T("Start with your day?", table: "Today")).font(Typo.callout.weight(.semibold)).foregroundStyle(Theme.ink)
                    .accessibilityAddTraits(.isHeader)
                Text(T("Your next event, due reminders and new documents would stand here, with their titles. Everything stays on this Mac.", table: "Today"))
                    .font(Typo.footnote).foregroundStyle(Theme.ink2).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Space.s) {
                ActionPill(title: T("Show My Day", table: "Today"), primary: true) { today.setShowsDay(true) }
                ActionPill(title: T("No Thanks", table: "Today")) { today.setShowsDay(false) }
            }
        }
        .padding(Space.card)
    }

    private func act(_ line: DayLine) {
        switch line.action {
        case .join(let link)?: NSWorkspace.shared.open(link.url)
        case .openReminders?:
            if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.reminders") {
                NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
            }
        case .openDocument(let id)?:
            let desk = ProactivityCoordinator.shared
            if let matter = desk.openMatters.first(where: { $0.id == id }) { desk.openInChat(matter, autoSend: false, surface: .panel) }
        case .openForYou?: ProactivityCoordinator.shared.openDesk()
        case .retry?: day.retry()
        case nil: break
        }
    }
}

/// One line: a symbol, what it is, when, and its one button. Only the line that is on now carries the accent.
private struct DayRow: View {
    var line: DayLine
    var symbol: String?
    var isNarrow: Bool
    var act: () -> Void

    var body: some View {
        HStack(spacing: Space.ml) {
            Image(systemName: symbol ?? icon)
                .font(Typo.callout.weight(.medium)).foregroundStyle(line.isPressing ? Theme.accent : Theme.ink2).frame(width: 18)
                .accessibilityHidden(true)
            let layout = isNarrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: 1)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Space.m))
            layout {
                Text(line.title).font(Typo.callout.weight(.medium)).foregroundStyle(Theme.ink)
                if !line.detail.isEmpty {
                    // The time and the host are short and always whole; a long title gives way.
                    Text(line.detail).font(Typo.footnote).foregroundStyle(Theme.ink2).monospacedDigit().layoutPriority(1)
                }
            }
            .lineLimit(1)
            .help(line.detail.isEmpty ? line.title : line.title + "\n" + line.detail)
            Spacer(minLength: 0)
            if let label {
                ActionPill(title: label, primary: line.isPressing, action: act)
                    .accessibilityLabel(label + ", " + line.title)
                    .help(hint)
            }
        }
        .padding(.horizontal, Space.card).padding(.vertical, isNarrow ? Space.m : 0)
        .frame(minHeight: 40)
        .accessibilityElement(children: .contain)
    }

    private var icon: String {
        switch line.kind {
        case .event: if case .join? = line.action { "video" } else { "calendar" }
        case .allDay: "calendar"
        case .reminders: "checklist"
        case .documents: "doc.text"
        case .forYou: "tray"
        case .problem: "exclamationmark.triangle"
        }
    }

    private var label: String? {
        switch line.action {
        case .join(let link)?: link.isKnownService ? T("Join", table: "Today") : T("Open Link", table: "Today")
        case .openReminders?, .openDocument?: T("Open", table: "Views")
        case .openForYou?: T("Show", table: "Today")
        case .retry?: T("Try Again", table: "App")
        case nil: nil
        }
    }

    private var hint: String {
        switch line.action {
        case .join(let link)?: T("Opens %@", table: "Today", link.host)
        case .openReminders?: T("Open Reminders", table: "Today")
        default: ""
        }
    }
}
