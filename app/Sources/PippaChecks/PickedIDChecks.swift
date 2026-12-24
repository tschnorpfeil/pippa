import Foundation
@testable import PippaCore

/// One event, reminder, contact or tab opened by its id: the page a tab shows now, ids the model made up, and what is no
/// longer what was picked.
func runPickedIDChecks() async {
    func answer(_ host: PippaMCPHost, _ tool: String, _ arguments: [String: Any]) async -> (json: [String: Any], text: String, isError: Bool) {
        let request: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": tool, "arguments": arguments]]
        guard let data = try? JSONSerialization.data(withJSONObject: request), let reply = await PippaMCPTools(host: host).handle(data),
              let result = ((try? JSONSerialization.jsonObject(with: reply)) as? [String: Any])?["result"] as? [String: Any],
              let text = ((result["content"] as? [[String: Any]])?.first)?["text"] as? String else { return ([:], "", true) }
        return ((try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:], text, result["isError"] as? Bool ?? false)
    }
    func safari(_ tabs: [SafariTab], reads: [String]? = nil) -> PippaMCPHost {
        var host = PippaMCPHost.demo()
        host.front = DemoFrontApp(safariTabs: tabs, safariTabContents: Dictionary(uniqueKeysWithValues: tabs.enumerated().map { index, tab in
            ("\(tab.windowIndex):\(tab.tabIndex)", FrontContent(kind: .page, title: reads?[index] ?? tab.title, url: tab.url, text: "MARK-\(index)"))
        }))
        return host
    }
    func tab(_ title: String, _ url: String = "https://bank.example/app", at index: Int = 1) -> SafariTab { SafariTab(windowIndex: 1, tabIndex: index, title: title, url: url) }
    /// The id as the model gets it: from the list.
    func listed(_ tabs: [SafariTab]) async -> [String] {
        let data = await answer(safari(tabs), "front_read", ["tabs": true]).json["data"] as? [String: Any]
        return (data?["tabs"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
    }

    await checkAsync("Picked: only the count of new messages at the start of a tab's title may change; another page there is named, not read") {
        var wrong: [String] = []
        for (then, now) in [("(3) Inbox", "(4) Inbox"), ("Inbox", "(1) Inbox"), ("(99+) Inbox", "Inbox")] {
            guard let id = await listed([tab(then)]).first else { return false }
            if !(await answer(safari([tab(now)]), "front_read", ["id": id])).text.contains("MARK-0") { wrong.append("\(now) not opened") }
        }
        for (then, now) in [("Kontoauszug (2023)", "Kontoauszug (2024)"), ("Rechnung (12)", "Rechnung (13)"), ("Konto (1) Giro", "Konto (2) Giro"), ("Kontoauszug 2023", "Kontoauszug 2024")] {
            guard let id = await listed([tab(then)]).first else { return false }
            let reply = await answer(safari([tab(now)]), "front_read", ["id": id])
            if reply.text.contains("MARK-0") || !reply.isError || (reply.json["tell"] as? String)?.contains("“\(now)”") != true { wrong.append("\(then) → \(now): \(reply.text.prefix(200))") }
        }
        wrong.forEach { print("   ", $0) }
        return wrong.isEmpty
    }
    await checkAsync("Picked: a tab that shows another page by the time it is read says so, and nothing of the page goes on") {
        let page = tab("Giro")
        guard let id = await listed([page]).first else { return false }
        let reply = await answer(safari([page], reads: ["Depot"]), "front_read", ["id": id])
        return reply.isError && !reply.text.contains("MARK-0") && (reply.json["tell"] as? String)?.contains("“Depot”") == true
    }
    await checkAsync("Picked: of a night shift every day, the night that is gone is not replaced by the one before, which ends that day") {
        let calendar = Calendar.current, night = calendar.date(byAdding: .hour, value: 22, to: calendar.startOfDay(for: Date().addingTimeInterval(2 * 86_400)))!
        let shift = CalendarEvent(id: "night-shift", title: "Nachtdienst", start: night, end: night.addingTimeInterval(8 * 3_600), allDay: false, calendar: "Privat")
        let demo = DemoIntegrations(granted: true)
        demo.calendarEvents = [shift]
        let host = PippaMCPHost(integrations: demo, sheets: DemoSheetReader(granted: true), hostData: DemoHostData(integrations: demo))
        func open(_ day: Date) async -> (json: [String: Any], text: String, isError: Bool) {
            let parts = calendar.dateComponents([.year, .month, .day], from: day)
            let date = String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
            _ = QuestionContext.prompt(mentions: [Mention(kind: .event, title: "Nachtdienst", open: ["id": "night-shift"])])
            return await answer(host, "calendar_read", ["period": "dates", "start": date, "end": date, "id": "night-shift"])
        }
        let there = await open(night), gone = await open(night.addingTimeInterval(86_400))
        return !there.isError && there.text.contains("Nachtdienst") && gone.isError && gone.json["status"] as? String == "not_found"
    }
    await checkAsync("Picked: an id Pippa never gave out is an invalid argument, and the answer says to list first and copy the id") {
        var wrong: [String] = []
        let calls: [(tool: String, arguments: [String: Any])] = [("calendar_read", ["period": "today"]), ("reminders_read", [:]), ("contacts_search", ["query": "Berger"]), ("front_read", [:])]
        for (tool, arguments) in calls {
            for id in ["", " ", "1", "2", "tab_2", "Miete"] {
                let reply = await answer(safari([tab("Giro"), tab("Depot", at: 2)]), tool, arguments.merging(["id": id]) { $1 })
                let error = reply.json["error"] as? String ?? ""
                if !reply.isError || reply.json["status"] as? String != "invalid_arguments" || !error.contains(tool) || !error.contains("copy the id") || error.contains("no longer") {
                    wrong.append("\(tool) \"\(id)\": \(reply.text.prefix(220))")
                }
            }
        }
        let filled = await answer(safari([tab("Giro"), tab("Depot", at: 2)]), "front_read", ["tabs": true, "id": ""])
        if filled.isError || !filled.text.contains("Depot") { wrong.append("tabs=true with an empty id gives no list") }
        wrong.prefix(4).forEach { print("   ", $0) }
        return wrong.isEmpty
    }
    await checkAsync("Picked: each list has the ids the readers take, and what is deleted after that is said to be gone") {
        let demo = DemoIntegrations(granted: true)
        demo.calendarEvents = [CalendarEvent(id: "event-given", title: "Zahnarzt", start: Date().addingTimeInterval(86_400), end: Date().addingTimeInterval(90_000), allDay: false, calendar: "Privat")]
        var host = PippaMCPHost(integrations: demo, sheets: DemoSheetReader(granted: true), hostData: DemoHostData(integrations: demo, reminders: [ReminderItem(id: "reminder-given", title: "Miete", list: "Privat")]))
        host.contacts = DemoContactsStore(contacts: [ContactSummary(id: "contact-given", name: "Anna Berger")])
        host.front = safari([tab("Giro")]).front
        let calls: [(tool: String, list: [String: Any], id: String)] = [
            ("calendar_read", ["period": "next_days", "days": 3], "event-given"), ("reminders_read", [:], "reminder-given"),
            ("contacts_search", ["query": "Berger"], "contact-given"), ("front_read", ["tabs": true], await listed([tab("Giro")]).first ?? "-")]
        var wrong: [String] = []
        for (tool, list, id) in calls {
            let all = await answer(host, tool, list)
            if !all.text.contains("\"\(id)\"") { wrong.append("\(tool): no id in the list") }
            var one = list; one["tabs"] = nil; one["id"] = id
            if (await answer(host, tool, one)).isError { wrong.append("\(tool): its own id is refused") }
            let empty = DemoIntegrations(granted: true)
            empty.calendarEvents = []
            var later = PippaMCPHost(integrations: empty, sheets: DemoSheetReader(granted: true), hostData: DemoHostData(integrations: empty, reminders: []))
            later.contacts = DemoContactsStore(contacts: [])
            later.front = DemoFrontApp(safariTabs: [], safariTabContents: [:])
            let gone = await answer(later, tool, one)
            if gone.json["status"] as? String != "not_found" { wrong.append("\(tool): \(gone.text.prefix(160))") }
        }
        wrong.forEach { print("   ", $0) }
        return wrong.isEmpty
    }
}
