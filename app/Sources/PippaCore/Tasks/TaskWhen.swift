import Foundation

/// The times `tasks` takes: few exact forms, because the AI has already understood the sentence. What does not fit is
/// refused with the forms that do.
enum TaskWhen {
    struct Wrong: Error { let why: String }
    private static let forms = "Use daily 08:00, weekdays 08:00, mon,thu 18:00, monthly 1 09:00, every 60 (minutes), before 30 (minutes before each appointment) or 2027-01-05 08:00."
    private static let days = ["sun": 1, "mon": 2, "tue": 3, "wed": 4, "thu": 5, "fri": 6, "sat": 7]

    static func schedule(_ text: String, now: Date, calendar: Calendar) throws -> ProactiveSchedule {
        let words = text.lowercased().replacingOccurrences(of: "([0-9])t([0-9])", with: "$1 $2", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = words.first, let last = words.last, words.count >= 2 else { throw Wrong(why: "when is not clear. " + forms) }
        if first == "every", words.count == 2, let minutes = Int(last) {
            guard ProactiveSchedule.intervalRange.contains(minutes) else { throw Wrong(why: "every takes 15 to 1440 minutes.") }
            return .interval(minutes: minutes)
        }
        let clock = last.split(separator: ":").compactMap { Int($0) }
        guard clock.count >= 2, (0...23).contains(clock[0]), (0...59).contains(clock[1]) else { throw Wrong(why: "The time is missing. " + forms) }
        let (hour, minute) = (clock[0], clock[1])
        switch (first, words.count) {
        case ("daily", 2): return .daily(hour: hour, minute: minute)
        case ("weekdays", 2): return .weekdays(hour: hour, minute: minute)
        case ("monthly", 3): if let day = Int(words[1]), (1...31).contains(day) { return .monthly(day: day, hour: hour, minute: minute) }
        case (_, 2):
            if let day = DayDate(iso: first), let date = calendar.date(from: DateComponents(year: day.year, month: day.month, day: day.day, hour: hour, minute: minute)) {
                guard date > now else { throw Wrong(why: "That moment is over. It is \(DayDate(now, calendar: calendar).iso) today.") }
                return .once(at: date)
            }
            let named = first.split(separator: ",").map { days[String($0.prefix(3))] }
            if !named.isEmpty, !named.contains(nil) { return .weekly(weekdays: named.compactMap { $0 }, hour: hour, minute: minute) }
        default: break
        }
        throw Wrong(why: "when is not clear. " + forms)
    }

    /// "before 30": minutes before each appointment.
    static func before(_ text: String) -> Int? {
        let words = text.lowercased().split(whereSeparator: \.isWhitespace)
        return words.count >= 2 && words[0] == "before" ? Int(words[1]) : nil
    }

    /// What can be watched: a path, a page or any tool that only reads.
    static func source(_ watch: String, with: [String: Any]?) throws -> TaskTrigger.Source {
        if watch.hasPrefix("/") || watch.hasPrefix("~") { return .path((watch as NSString).expandingTildeInPath) }
        if watch.lowercased().hasPrefix("http") {
            guard TaskPage.address(watch) != nil else { throw Wrong(why: "Only public addresses that begin with https:// can be watched.") }
            return .page(watch)
        }
        let tool = watch.replacingOccurrences(of: "mcp__pippa__", with: "")
        // What is on the screen or asked of Pippa herself is no source.
        guard PippaActionClasses.of(tool) == .read, PippaMCPTools.toolNames.contains(tool) || tool == PippaMCPWhatsAppTool.name, !["front_read", "compute"].contains(tool) else {
            throw Wrong(why: "watch is a tool that only reads, such as mail_search or calendar_read, a path or an https address.")
        }
        return .tool(tool, arguments: TaskStep.canonical(with ?? [:]))
    }

    /// A day counts to its end.
    static func end(_ text: String, now: Date, calendar: Calendar) throws -> Date {
        let words = text.split(whereSeparator: { $0.isWhitespace || $0 == "T" }).map(String.init)
        guard let first = words.first, let day = DayDate(iso: first), let start = calendar.date(from: DateComponents(year: day.year, month: day.month, day: day.day)) else {
            throw Wrong(why: "until is a day, YYYY-MM-DD, or with a time, YYYY-MM-DD HH:MM.")
        }
        let clock = words.dropFirst().first?.split(separator: ":").compactMap { Int($0) } ?? []
        let end = clock.count >= 2 ? calendar.date(bySettingHour: min(clock[0], 23), minute: min(clock[1], 59), second: 0, of: start) : calendar.date(byAdding: .day, value: 1, to: start)
        guard let end, end > now else { throw Wrong(why: "until is already over.") }
        return end
    }
}

extension TaskTrigger {
    public var isWatch: Bool { switch source { case .tool, .path, .page: true; case .time, .task: false } }

    var asksAPage: Bool { address != nil }
    /// The whole address of a page: what stands in it goes to whoever runs it.
    var address: String? { if case .page(let page) = source { page } else { nil } }

    /// What starts the task, for a card, the page and Pi.
    public var words: String {
        var text: String
        switch source {
        case .time(let schedule): text = schedule.humanSummary(language: Bundle.module.preferredLocalizations.first ?? "en")
        case .path(let path): text = L("When something is new in %@", table: "MCP", (path as NSString).lastPathComponent)
        case .page(let page): text = L("When something is new at %@", table: "MCP", URL(string: page)?.host() ?? page)
        case .task: text = L("When another task is done", table: "MCP")
        case .tool where source.minutesBefore != nil: text = L("%lld minutes before appointments", table: "MCP", source.minutesBefore ?? 0)
        case .tool(let tool, let arguments):
            let values = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? [String: Any] ?? [:]
            // Words the person said, such as a sender; a fixed choice of the reader ("next_days") means nothing to them.
            let schema = PippaMCPTools.toolList().first { $0["name"] as? String == tool }?["inputSchema"] as? [String: Any]
            let choices = (schema?["properties"] as? [String: [String: Any]] ?? [:]).filter { $0.value["enum"] != nil }
            let filter = values.keys.filter { choices[$0] == nil && $0 != "path" }.sorted().compactMap { values[$0] as? String }.filter { !$0.isEmpty }
            let days = filter.compactMap { DayDate(iso: $0) }.sorted().map { $0.localNoon.formatted(date: .abbreviated, time: .omitted) }.joined(separator: " – ")
            let said = (filter.filter { DayDate(iso: $0) == nil } + [days]).filter { !$0.isEmpty }.joined(separator: ", ")
            let place = switch tool {
            case let name where name.hasPrefix("mail"): "Mail"
            case let name where name.hasPrefix("calendar"): L("Calendar", table: "MCP")
            case let name where name.hasPrefix("reminders"): L("Reminders", table: "MCP")
            case let name where name.hasPrefix("notes"): L("Notes", table: "MCP")
            case let name where name.hasPrefix("contacts"): L("Contacts", table: "MCP")
            case let name where name.hasPrefix("photos"): L("Photos", table: "MCP")
            case PippaMCPWhatsAppTool.name: "WhatsApp"
            default: (values["path"] as? String).map { ($0 as NSString).lastPathComponent } ?? tool
            }
            text = L("When something is new in %@", table: "MCP", place) + (said.isEmpty ? "" : " (" + said + ")")
        }
        if let until {
            // A day counts to its end, so midnight is said as the day before.
            let midnight = Calendar.current.startOfDay(for: until) == until
            text += " · " + L("until %@", table: "MCP", (midnight ? until.addingTimeInterval(-1) : until).formatted(date: .abbreviated, time: midnight ? .omitted : .shortened))
        }
        return text
    }
}
