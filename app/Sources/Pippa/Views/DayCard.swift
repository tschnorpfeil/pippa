import AppKit
import PippaCore
import SwiftUI

/// The person's day on the start page: at most five lines, each with one thing to do. Stands right below the
/// composer, so nothing above it moves when the day arrives or changes.
struct DayCard: View {
    @ObservedObject var today: TodayModel
    @ObservedObject var day: DayModel

    init(today: TodayModel) { self.today = today; day = today.day }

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
            Menu {
                Button(T("Hide My Day", table: "Today")) { today.setShowsDay(false) }
            } label: {
                Image(systemName: "ellipsis").font(Typo.footnote.weight(.semibold)).foregroundStyle(Theme.ink2)
                    .frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help(T("More", table: "Today"))
            .accessibilityLabel(T("More", table: "Today"))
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
                DayRow(line: line) { act(line) }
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
            DayRow(line: DayLine(id: "note", kind: .allDay, title: title, detail: detail), symbol: symbol) {}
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
                ActionPill(title: T("No Thanks", table: "Today")) { today.setShowsDay(false) }
                ActionPill(title: T("Show My Day", table: "Today"), primary: true) { today.setShowsDay(true) }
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
    var act: () -> Void

    var body: some View {
        let hosts: [String] = if case .join(let link)? = line.action { link.shownHosts } else { [] }
        // Beside each other only when both fit whole: a long place or host never takes the title's room. The button comes
        // only with the name its link leads to; that gets a line of its own and is cut in front, else both stay away.
        ViewThatFits(in: .horizontal) {
            row { HStack(alignment: .firstTextBaseline, spacing: Space.m) { title; detail(hosts.first) } }
            row { stack { title.givesWay(); detail(hosts.first) } }
            ForEach(hosts, id: \.self) { host in
                row { stack { title.givesWay(); detail().givesWay(); small(host) } }
            }
            row(hasButton: hosts.isEmpty) { stack { title.givesWay(); detail().givesWay() } }
        }
        .lineLimit(1)
        .accessibilityElement(children: .contain)
    }

    private func row<Words: View>(hasButton: Bool = true, @ViewBuilder _ words: () -> Words) -> some View {
        HStack(spacing: Space.ml) {
            Image(systemName: symbol ?? icon)
                .font(Typo.callout.weight(.medium)).foregroundStyle(line.isPressing ? Theme.accent : Theme.ink2).frame(width: 18)
                .accessibilityHidden(true)
            words()
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(line.detail.isEmpty ? line.title : line.title + "\n" + line.detail)
            if hasButton, let label {
                ActionPill(title: label, primary: line.isPressing, action: act)
                    .accessibilityLabel(label + ", " + line.title)
                    .help(hint)
            }
        }
        .padding(.horizontal, Space.card).padding(.vertical, Space.s)
        .frame(minHeight: 40)
    }

    private func stack<Words: View>(@ViewBuilder _ words: () -> Words) -> some View { VStack(alignment: .leading, spacing: 1) { words() } }

    @ViewBuilder private var title: some View {
        // The end of a file's name tells more than its middle.
        let name = Text(line.title).font(Typo.callout.weight(.medium)).foregroundStyle(Theme.ink).truncationMode(line.kind == .documents ? .middle : .tail)
        // The button asks about the file; its name opens it.
        if case .openDocument(let id)? = line.action {
            Button { ProactivityCoordinator.shared.openFile(of: id) } label: { name }
                .buttonStyle(.plain).pointerStyle(.link)
                .help(T("Opens the file", table: "Today"))
        } else { name }
    }

    @ViewBuilder private func detail(_ host: String? = nil) -> some View {
        if !line.detail.isEmpty { small([line.detail, host].compactMap(\.self).joined(separator: " · ")) }
    }

    private func small(_ text: String) -> some View { Text(text).font(Typo.footnote).foregroundStyle(Theme.ink2).monospacedDigit() }

    private var icon: String {
        switch line.kind {
        case .call: "video"
        case .event, .allDay: "calendar"
        case .reminders: "checklist"
        case .documents: "doc.text"
        case .forYou: "tray"
        case .problem: "exclamationmark.triangle"
        }
    }

    private var label: String? {
        switch line.action {
        case .join(let link)?: link.isKnownService ? T("Join", table: "Today") : T("Open Link", table: "Today")
        case .openReminders?: T("Open", table: "Views")
        case .openDocument?: T("Ask About It", table: "Today")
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

private extension View {
    /// Takes the room there is and asks for none, so what can be cut never decides whether a row fits.
    func givesWay() -> some View { frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .leading) }
}
