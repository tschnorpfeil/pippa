import AppKit
import PippaCore

/// What "@" can offer from this Mac, read by the same readers as the tools and only where macOS already allows it.
/// Nothing here opens a permission dialog, except `allow`, which runs when the person chooses that row.
@MainActor
final class MentionSources {
    enum Source: String, CaseIterable { case people, events, reminders, mail, tabs }
    enum State {
        case loading
        case ready([Mention])
        /// macOS was never asked, or said no.
        case locked(denied: Bool)
        /// The app that has it is not open.
        case closed
        case failed
    }

    private(set) var states: [Source: State] = [:]
    /// Something new arrived.
    var changed: () -> Void = {}
    private let host: () -> PippaMCPHost
    private let files: (String) async -> [FileNameSearch.Found]
    private var loaded = Date.distantPast
    private var isSample = false
    private static let safari = FrontApp(name: "Safari", bundleID: FrontApp.safari, pid: 0)

    init(host: @escaping () -> PippaMCPHost = { PippaMCPService.currentHost },
         files: @escaping (String) async -> [FileNameSearch.Found] = MentionSources.spotlight) {
        self.host = host; self.files = files
    }

    static func spotlight(_ text: String) async -> [FileNameSearch.Found] {
        ProcessInfo.processInfo.environment["PIPPA_DEMO"] == "1" ? [] : await FileNameSearch.find(text)
    }

    /// Reads everything once when "@" is typed; what is less than a minute old stays.
    func load(now: Date = Date()) {
        guard now.timeIntervalSince(loaded) > 60 else { return }
        loaded = now
        for source in Source.allCases { load(source) }
    }

    private func load(_ source: Source) {
        if case .ready = states[source] {} else { states[source] = .loading }
        Task {
            states[source] = await read(source)
            changed()
        }
    }

    private func read(_ source: Source) async -> State {
        let host = host()
        switch await access(source, host, ask: false) {
        case .granted: break
        case .notDetermined: return .locked(denied: false)
        case .denied: return .locked(denied: true)
        case .unavailable: return .closed
        }
        do {
            let now = host.now()
            switch source {
            // By name only, as it is typed (`people`).
            case .people: return .ready([])
            case .events:
                let end = host.calendar.date(byAdding: .day, value: 14, to: now) ?? now
                return .ready(try await host.integrations.events(in: DateInterval(start: now, end: end), limit: 80).events
                    .filter { $0.status != .cancelled && !$0.declined }.map { Self.mention($0, host.calendar) })
            case .reminders: return .ready(try await host.hostData.openReminders(dueBefore: nil, limit: 100).items.compactMap { Self.mention($0, host.calendar) })
            case .mail: return .ready(try await host.hostData.searchMail("", unread: false, limit: 30).items.compactMap { Self.mention($0) })
            case .tabs: return .ready(SafariTab.listed(try await host.front.listSafariTabs()).compactMap { Self.mention($0.tab, id: $0.id) })
            }
        } catch {
            UserMessage.record(error, context: "erwaehnung-" + source.rawValue)
            return .failed
        }
    }

    private func access(_ source: Source, _ host: PippaMCPHost, ask: Bool) async -> IntegrationAccess {
        switch source {
        case .people: await host.contacts.access(ask: ask)
        case .events: ask ? await host.integrations.requestAccess(.calendar) : await host.integrations.access(.calendar)
        case .reminders: ask ? await host.integrations.requestAccess(.reminders) : await host.integrations.access(.reminders)
        case .mail: ask ? await host.integrations.requestAccess(.mail) : await host.integrations.access(.mail)
        case .tabs: await host.front.frontAccess(Self.safari, ask: ask)
        }
    }

    /// The person chose a source macOS has not allowed: now macOS may ask, or its settings open.
    func allow(_ source: Source) {
        if case .locked(denied: true) = states[source] { NSWorkspace.shared.open(source.repair.settingsURL); return }
        states[source] = .loading
        changed()
        Task {
            _ = await access(source, host(), ask: true)
            states[source] = await read(source)
            changed()
        }
    }

    func people(_ text: String) async -> [Mention] {
        guard case .ready(let sample) = states[.people], text.count >= 2 else { return [] }
        if isSample { return sample }
        return ((try? await host().contacts.search(query: text, limit: 6)) ?? []).compactMap(Self.mention)
    }

    func files(_ text: String) async -> [FileNameSearch.Found] { isSample ? [] : await files(text) }

    // MARK: What a row stands for

    // Each carries an id of its own, so its reader opens exactly this one. What has none is not offered.

    static func mention(_ event: CalendarEvent, _ calendar: Calendar) -> Mention {
        let day = PippaDates.iso(event.start, calendar)
        return Mention(kind: .event, title: event.title, detail: PippaDates.label(event.start, time: !event.allDay),
                       open: ["tool": "mcp__pippa__calendar_read", "period": "dates", "start": day, "end": day, "id": event.id], key: event.id)
    }

    static func mention(_ reminder: ReminderItem, _ calendar: Calendar) -> Mention? {
        guard let id = reminder.id, !id.isEmpty else { return nil }
        return Mention(kind: .reminder, title: reminder.title, detail: reminder.due.map { PippaDates.label($0, time: reminder.dueHasTime) } ?? reminder.list,
                       open: ["tool": "mcp__pippa__reminders_read", "id": id])
    }

    static func mention(_ mail: MailHeader) -> Mention? {
        guard let id = mail.messageID.flatMap(MailReplySource.canonicalMessageID) else { return nil }
        let sender = mail.sender.split(separator: "<").first.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"")) } ?? ""
        return Mention(kind: .mail, title: mail.subject.isEmpty ? T("No subject", table: "Composer") : mail.subject,
                       detail: [sender.isEmpty ? mail.sender : sender, mail.date.map { PippaDates.label($0, time: false) }].compactMap { $0 }.joined(separator: " · "),
                       open: ["tool": "mcp__pippa__mail_read", "message_id": id], key: "")
    }

    static func mention(_ person: ContactSummary) -> Mention? {
        guard let id = person.id, !id.isEmpty else { return nil }
        // The reader wants words too, 120 characters at most; the id decides.
        let words = [person.name, person.organization ?? "", person.emails.first ?? ""].map(Mention.line).first { !$0.isEmpty } ?? id
        return Mention(kind: .person, title: person.name, detail: person.organization ?? person.emails.first ?? "",
                       open: ["tool": "mcp__pippa__contacts_search", "query": String(words.prefix(120)), "id": id])
    }

    static func mention(_ tab: SafariTab, id: String) -> Mention? {
        guard let url = URL(string: tab.url), let host = url.host(), ["http", "https"].contains(url.scheme ?? "") else { return nil }
        return Mention(kind: .tab, title: tab.title.isEmpty ? host : tab.title, detail: host.hasPrefix("www.") ? String(host.dropFirst(4)) : host,
                       open: ["tool": "mcp__pippa__front_read", "id": id], key: tab.url)
    }

    /// Checks and snapshots: nothing is read from this Mac.
    func showForSnapshot(_ states: [Source: State]) { self.states = states; loaded = .distantFuture; isSample = true }
}

extension MentionSources.Source {
    var title: String {
        switch self {
        case .people: T("Contacts", table: "Composer")
        case .events: T("Calendar", table: "Composer")
        case .reminders: T("Reminders", table: "Composer")
        case .mail: T("Mail", table: "Composer")
        case .tabs: T("Safari", table: "Composer")
        }
    }
    /// The heading over its rows.
    var section: String {
        switch self {
        case .people: T("People", table: "Composer")
        case .events: T("Appointments", table: "Composer")
        case .reminders: T("Reminders", table: "Composer")
        case .mail: T("Mails", table: "Composer")
        case .tabs: T("Safari Tabs", table: "Composer")
        }
    }
    var repair: PermissionRepairTarget {
        switch self {
        case .people: .contacts
        case .events: .calendar
        case .reminders: .reminders
        case .mail, .tabs: .automation
        }
    }
}

extension Mention.Kind {
    var symbol: String {
        switch self {
        case .person: "person"
        case .event: "calendar"
        case .reminder: "checklist"
        case .mail: "envelope"
        case .tab: "safari"
        }
    }
}

extension Mention {
    /// Opens it where it lives; `nil` for a person (Contacts has no exact way in). Reminders opens as an app only.
    @MainActor var show: (() -> Void)? {
        guard ProcessInfo.processInfo.environment["PIPPA_DEMO"] != "1" else { return nil }
        let target: URL? = switch kind {
        case .event: URL(string: "ical://ekevent/\(key.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? key)?method=show&options=more")
        case .mail: open["message_id"].flatMap { "<\($0)>".addingPercentEncoding(withAllowedCharacters: .alphanumerics) }.flatMap { URL(string: "message://" + $0) }
        case .tab: URL(string: key).flatMap { ["http", "https"].contains($0.scheme ?? "") ? $0 : nil }
        case .reminder: NSWorkspace.shared.urlForApplication(withBundleIdentifier: Integration.reminders.bundleIdentifier)
        case .person: nil
        }
        return target.map { target in { NSWorkspace.shared.open(target) } }
    }
}

/// Dates as the lists behind @ say them: in the app's language, near ones as "Today, 14:00".
@MainActor
enum PippaDates {
    static func iso(_ date: Date, _ calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func label(_ date: Date, time: Bool) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: Bundle.module.preferredLocalizations.first ?? "en")
        let calendar = Calendar.current
        if calendar.isDateInToday(date) || calendar.isDateInTomorrow(date) || calendar.isDateInYesterday(date) {
            formatter.dateStyle = .medium
            formatter.timeStyle = time ? .short : .none
            formatter.doesRelativeDateFormatting = true
        } else {
            formatter.setLocalizedDateFormatFromTemplate(time ? "EEEdMMMjmm" : "EEEdMMM")
        }
        return formatter.string(from: date)
    }
}
