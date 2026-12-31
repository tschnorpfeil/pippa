import Foundation

extension PippaMCPTools {
    // MARK: Calendar

    func calendarRead(_ input: ToolInput) async -> PippaMCPToolResult {
        let query = input.query?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let query, !(2...100).contains(query.count) { return invalid("query must be 2 to 100 characters.") }
        guard query == nil || input.id == nil else { return invalid("Pass query or id, not both.") }
        guard input.period != nil || query != nil else { return invalid("period or query is required.") }
        guard input.period != nil || (input.start == nil && input.end == nil && input.days == nil) else {
            return invalid("start, end and days need a period: dates or next_days.")
        }
        let period = input.period ?? ""
        let list = "calendar_read without id"
        if let id = input.id, id.allSatisfy(\.isWhitespace) { return invalid(GivenIDs.unknown(id, list: list)) }
        if case .blocked(let reply) = await ensure(.calendar) { return reply }
        let request = CalendarToolRequest(period: period, start: input.start, end: input.end, days: input.days, minutes: input.minutes)
        var reply = await CalendarReader.toolReply(request, from: host.integrations, now: host.now(), calendar: host.calendar, id: input.id, query: query)
        // One more look with the singular, as mail_search does ("Zahnarzttermine").
        if let query, reply.isEmpty, let singular = Self.mailSingular(query) {
            let retry = await CalendarReader.toolReply(request, from: host.integrations, now: host.now(), calendar: host.calendar, query: singular)
            if retry.status == .ok, !retry.isEmpty { reply = retry }
        }
        switch reply.status {
        case .ok:
            guard let payload = reply.payload, var digest = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] else {
                return blocked("failed", CalendarReadResult.failureText)
            }
            var next = "The person sees these appointments as a card under your answer. Do not list them again; answer the question in one or two sentences. Copy any day, time or state you mention exactly; do not compute them. If days is empty, nothing is in the calendar for this period."
            if let query {
                digest["query"] = query
                if reply.isEmpty {
                    next = "No appointment in range has these words in its title, place, notes or people. Say so with the range. If the person may have called it something else, try one other word; for another time pass period dates with it."
                } else {
                    next = "These are the appointments in range with these words in title, place, notes or people. The person sees them as a card under your answer: do not list them again; answer in one or two sentences. Copy any day, time or state exactly; do not compute them."
                    if input.period == nil { digest["series"] = "nearest"; next += " Of a repeating appointment (recurring) only the last date and the next two are here: never count them." }
                }
            }
            // With its end a trigger can tell an appointment that is over from one that was called off; Pi has it in `time`.
            if !host.readOnly {
                digest["days"] = (digest["days"] as? [[String: Any]] ?? []).map { day in
                    var day = day
                    day["events"] = (day["events"] as? [[String: Any]] ?? []).map { event in event["span"] == nil ? event.filter { $0.key != "ends" } : event }
                    return day
                }
            }
            if period == CalendarRange.soon {
                // Each day of a series is an appointment of its own here, and what has begun is not about to begin.
                digest["range"] = nil
                digest["days"] = (digest["days"] as? [[String: Any]] ?? []).map { day in
                    var day = day
                    day["events"] = (day["events"] as? [[String: Any]] ?? []).filter { ["active", "tentative"].contains($0["state"] as? String) }
                        .map { event in event.merging(["occurrence": [event["id"], day["date"], event["time"]].compactMap { $0 as? String }.joined(separator: " ")]) { $1 } }
                    return day
                }
            }
            let source = digest.removeValue(forKey: "source") as? String ?? "Calendar on this Mac"
            for day in digest["days"] as? [[String: Any]] ?? [] { for event in day["events"] as? [[String: Any]] ?? [] { GivenIDs.give(event["id"] as? String) } }
            var result = Self.bounded(source: source, data: digest,
                                      next: next, structured: true)
            result.card = reply.card.map(ResultCard.calendar)
            return result
        case .invalidRange:
            return invalid("This period cannot be read. Use a period from the list, or dates (YYYY-MM-DD) with at most 31 days.")
        case .gone:
            return missing(input.id ?? "", L("This appointment is no longer there: it was deleted or moved to another day.", table: "MCP"), list: list)
        case .notInPeriod:
            return blocked("not_in_period", L("This appointment is still in your calendar, but it doesn’t begin in the period Pippa looked at.", table: "MCP"),
                           next: "Repeat the sentence in tell. Do not say it was deleted or moved. To find its day, call calendar_read without id for another period.")
        case .needsAccess: return blocked("needs_access", Self.notYet(.calendar))
        case .denied: return blocked("denied", Self.denied(.calendar), repair: .calendar)
        case .failed: return blocked("failed", CalendarReadResult.failureText)
        }
    }

    // MARK: Reminders

    func remindersRead(_ input: ToolInput) async -> PippaMCPToolResult {
        if let days = input.days, !(1...CalendarRange.maxDays).contains(days) { return invalid("days must be 1 to 31.") }
        let list = "reminders_read without id"
        if let id = input.id, id.allSatisfy(\.isWhitespace) { return invalid(GivenIDs.unknown(id, list: list)) }
        if case .blocked(let reply) = await ensure(.reminders) { return reply }
        let now = host.now(), cal = host.calendar
        let end = input.days.flatMap { cal.date(byAdding: .day, value: $0, to: cal.startOfDay(for: now)) }
        do {
            let fetch: HostFetch<ReminderItem>
            if let id = input.id {
                guard let one = try await host.hostData.reminder(id: id) else {
                    return missing(id, L("This reminder is no longer there.", table: "MCP"), list: list)
                }
                fetch = HostFetch(items: [one], total: 1)
            } else {
                fetch = try await host.hostData.openReminders(dueBefore: end, limit: 40)
            }
            let items = fetch.items.map { item -> [String: Any] in
                var value: [String: Any] = ["title": item.title, "list": item.list]
                if let id = item.id, !id.isEmpty { value["id"] = id; GivenIDs.give(id) }
                if let notes = CalendarDigest.oneLine(item.notes.map(Self.compact), max: 200) { value["notes"] = notes }
                if let priority = item.priority { value["priority"] = priority }
                if item.completed { value["completed"] = true }
                if let due = item.due {
                    value["due"] = Self.dateLabel(due, time: item.dueHasTime, calendar: cal)
                    if due < (item.dueHasTime ? now : cal.startOfDay(for: now)) { value["overdue"] = true }
                }
                return value
            }
            var result = Self.bounded(source: "Reminders on this Mac", data: ["reminders": items, "shown": items.count, "total": fetch.total,
                                                                               "truncated": fetch.total > items.count],
                                      next: "If reminders is not empty, the person sees them as a card under your answer: do not list them again; answer in one or two sentences, copying any due date you mention exactly. If the list is empty, there are no open reminders for this period.", structured: true)
            // The card lists open reminders.
            if fetch.items.contains(where: { !$0.completed }) {
                result.card = .reminders(ReminderCard(days: input.days, reminders: fetch.items, total: fetch.total, now: now, calendar: cal))
            }
            return result
        } catch {
            return failure(error, .reminders)
        }
    }
}
