import Foundation
import PippaCore

private func berlin(_ localeID: String = "de_DE") -> Calendar {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "Europe/Berlin")!
    cal.locale = Locale(identifier: localeID)
    return cal
}

private func at(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int, _ cal: Calendar) -> Date {
    cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
}

private func event(_ id: String, _ title: String, _ start: Date, minutes: Int = 60, allDay: Bool = false,
                   status: CalendarEvent.Status = .confirmed, declined: Bool = false, location: String? = nil) -> CalendarEvent {
    CalendarEvent(id: id, title: title, start: start, end: start.addingTimeInterval(TimeInterval(minutes * 60)), allDay: allDay,
                  calendar: "Privat", status: status, declined: declined, location: location)
}

private func mcpCall(_ tools: PippaMCPTools, _ method: String, _ params: [String: Any] = [:]) async -> [String: Any]? {
    let body: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": method, "params": params]
    guard let data = try? JSONSerialization.data(withJSONObject: body), let reply = await tools.handle(data) else { return nil }
    return (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any]
}

private func toolPayload(_ reply: [String: Any]?) -> (isError: Bool, payload: [String: Any]) {
    let result = reply?["result"] as? [String: Any] ?? [:]
    let text = ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
    let payload = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
    return (result["isError"] as? Bool ?? false, payload)
}

/// Offline checks for what tasks do without an AI: schedule math, the texts of a day, settings and read-only isolation.
public func runRoutineChecks() async {
    let cal = berlin()

    // MARK: Settings and gate

    check("Routines: unknown muted kinds never break settings.json and new kinds round-trip") {
        let json = #"{"enabled": true, "dailyCap": 2, "mutedKinds": ["watched_file", "from_the_future", "calendar_change", 7]}"#
        let decoded = try JSONDecoder().decode(ProactivitySettings.self, from: Data(json.utf8))
        let strings = #"{"enabled": true, "mutedKinds": ["watched_file", "from_the_future", "routine", "reminder_due"]}"#
        let decodedStrings = try JSONDecoder().decode(ProactivitySettings.self, from: Data(strings.utf8))
        let roundTrip = try JSONDecoder().decode(ProactivitySettings.self,
                                                 from: JSONEncoder().encode(ProactivitySettings(mutedKinds: [.routine, .calendarChange])))
        // A malformed list (mixed types) is ignored, never fatal; a list of strings keeps every known kind.
        return decoded.dailyCap == 2
            && decodedStrings.mutedKinds == [.watchedFile, .routine, .reminderDue]
            && roundTrip.mutedKinds == [.routine, .calendarChange]
            && ProactiveMatterKind(rawValue: "calendar_change") == .calendarChange
            && ProactivitySettings(dailyCap: 9).dailyCap == 2 && ProactivitySettings(quietStartHour: 40).quietStartHour == 23
    }

    // MARK: Model

    check("Routines: schedules normalize into their ranges") {
        ProactiveSchedule.weekly(weekdays: [6, 2, 2, 9, 0], hour: 30, minute: -5).normalized == .weekly(weekdays: [2, 6], hour: 23, minute: 0)
            && ProactiveSchedule.weekly(weekdays: [], hour: 9, minute: 0).normalized == .weekly(weekdays: [2], hour: 9, minute: 0)
            && ProactiveSchedule.monthly(day: 40, hour: 9, minute: 0).normalized == .monthly(day: 31, hour: 9, minute: 0)
            && ProactiveSchedule.monthly(day: 0, hour: 9, minute: 0).normalized == .monthly(day: 1, hour: 9, minute: 0)
            && ProactiveSchedule.interval(minutes: 1).normalized == .interval(minutes: 15)
            && ProactiveSchedule.interval(minutes: 99_999).normalized == .interval(minutes: 1440)
    }

    check("Routines: schedules read as everyday English and German") {
        func s(_ t: ProactiveSchedule, _ l: String) -> String { t.humanSummary(language: l, calendar: cal) }
        let pairs: [(ProactiveSchedule, String, String)] = [
            (.daily(hour: 8, minute: 0), "Every day at 08:00", "Täglich um 08:00"),
            (.weekdays(hour: 8, minute: 0), "Weekdays at 08:00", "Werktags um 08:00"),
            (.weekly(weekdays: [6, 2], hour: 9, minute: 0), "Mon, Fri at 09:00", "Mo, Fr um 09:00"),
            (.weekly(weekdays: [1, 2], hour: 9, minute: 30), "Mon, Sun at 09:30", "Mo, So um 09:30"),
            (.monthly(day: 1, hour: 9, minute: 0), "Monthly on day 1 at 09:00", "Am 1. jeden Monats um 09:00"),
            (.interval(minutes: 120), "Every 2 hours", "Alle 2 Stunden"),
            (.interval(minutes: 60), "Every hour", "Stündlich"),
            (.interval(minutes: 30), "Every 30 minutes", "Alle 30 Minuten"),
            (.once(at: at(2026, 11, 27, 14, 0, cal)), "Once on 27 Nov 2026 at 14:00", "Einmalig am 27.11.2026 um 14:00"),
        ]
        let wrong = pairs.filter { s($0.0, "en") != $0.1 || s($0.0, "de-DE") != $0.2 }
        for w in wrong { print("  summary: \(s(w.0, "en")) | \(s(w.0, "de"))") }
        return wrong.isEmpty
    }

    // MARK: Schedule math

    check("Routines: slot keys are local YYYY-MM-DD-HHmm") {
        ProactiveScheduleCalculator.slotKey(for: at(2026, 3, 9, 8, 5, cal), calendar: cal) == "2026-03-09-0805"
    }

    check("Routines: daily, weekdays, weekly and once fire at the next local time") {
        let friday = at(2026, 11, 27, 9, 0, cal)   // Friday
        let daily = ProactiveScheduleCalculator.nextFireDate(for: .daily(hour: 8, minute: 0), after: friday, calendar: cal)
        let weekdays = ProactiveScheduleCalculator.nextFireDate(for: .weekdays(hour: 8, minute: 0), after: friday, calendar: cal)
        let weekly = ProactiveScheduleCalculator.nextFireDate(for: .weekly(weekdays: [4, 1], hour: 10, minute: 0), after: friday, calendar: cal)
        let onceFuture = ProactiveScheduleCalculator.nextFireDate(for: .once(at: friday.addingTimeInterval(60)), after: friday, calendar: cal)
        let oncePast = ProactiveScheduleCalculator.nextFireDate(for: .once(at: friday), after: friday, calendar: cal)
        let interval = ProactiveScheduleCalculator.nextFireDate(for: .interval(minutes: 5), after: friday, calendar: cal)
        return daily == at(2026, 11, 28, 8, 0, cal) && weekdays == at(2026, 11, 30, 8, 0, cal)
            && weekly == at(2026, 11, 29, 10, 0, cal) && onceFuture == friday.addingTimeInterval(60) && oncePast == nil
            && interval == friday.addingTimeInterval(15 * 60)
    }

    check("Routines: DST spring forward 2026-03-29 02:30 Berlin fires once at the next existing time that day") {
        let before = at(2026, 3, 28, 12, 0, cal)
        guard let fire = ProactiveScheduleCalculator.nextFireDate(for: .daily(hour: 2, minute: 30), after: before, calendar: cal) else { return false }
        let c = cal.dateComponents([.year, .month, .day, .hour], from: fire)
        let next = ProactiveScheduleCalculator.nextFireDate(for: .daily(hour: 2, minute: 30), after: fire, calendar: cal)
        return c.year == 2026 && c.month == 3 && c.day == 29 && c.hour == 3 && next == at(2026, 3, 30, 2, 30, cal)
    }

    check("Routines: DST fall back 2026-10-25 02:30 Berlin fires only the first 02:30, never the repeated hour") {
        let before = at(2026, 10, 24, 12, 0, cal)
        guard let fire = ProactiveScheduleCalculator.nextFireDate(for: .daily(hour: 2, minute: 30), after: before, calendar: cal) else { return false }
        // The first 02:30 is still summer time: 00:30 UTC.
        let firstUTC = Date(timeIntervalSince1970: 1_792_888_200)   // 2026-10-25T00:30:00Z
        let oneMinLater = firstUTC.addingTimeInterval(60)         // 02:31 CEST (before the repeated 02:30 CET!)
        let nextAfterFire = ProactiveScheduleCalculator.nextFireDate(for: .daily(hour: 2, minute: 30), after: fire, calendar: cal)
        let nextAfterMinute = ProactiveScheduleCalculator.nextFireDate(for: .daily(hour: 2, minute: 30), after: oneMinLater, calendar: cal)
        let dueAfterRepeat = ProactiveScheduleCalculator.evaluateDue(
            schedule: .daily(hour: 2, minute: 30), lastSlotKey: ProactiveScheduleCalculator.slotKey(for: fire, calendar: cal), lastRunAt: fire,
            createdAt: before, now: fire.addingTimeInterval(3600 + 60), calendar: cal)
        // Intervals during the fall-back hour use UTC slot keys so the second 02:30 (01:30 UTC) still fires.
        let intervalFirst = ProactiveScheduleCalculator.evaluateDue(
            schedule: .interval(minutes: 60), lastSlotKey: nil, lastRunAt: firstUTC.addingTimeInterval(-3600),
            createdAt: before, now: firstUTC, calendar: cal)
        let intervalSecond = ProactiveScheduleCalculator.evaluateDue(
            schedule: .interval(minutes: 60), lastSlotKey: intervalFirst?.slotKey, lastRunAt: firstUTC,
            createdAt: before, now: firstUTC.addingTimeInterval(3600), calendar: cal)
        return fire == firstUTC && nextAfterFire == at(2026, 10, 26, 2, 30, cal) && nextAfterMinute == at(2026, 10, 26, 2, 30, cal)
            && dueAfterRepeat == nil && intervalFirst?.slotKey == "u-2026-10-25-0030"
            && intervalSecond?.slotKey == "u-2026-10-25-0130" && intervalSecond?.slotKey != intervalFirst?.slotKey
    }

    check("Routines: monthly day 31 clamps to 28 Feb 2026, 29 Feb 2028 and 30 April") {
        let feb2026 = ProactiveScheduleCalculator.nextFireDate(for: .monthly(day: 31, hour: 9, minute: 0), after: at(2026, 2, 1, 0, 0, cal), calendar: cal)
        let feb2028 = ProactiveScheduleCalculator.nextFireDate(for: .monthly(day: 31, hour: 9, minute: 0), after: at(2028, 2, 1, 0, 0, cal), calendar: cal)
        let april = ProactiveScheduleCalculator.nextFireDate(for: .monthly(day: 31, hour: 9, minute: 0), after: at(2026, 4, 1, 0, 0, cal), calendar: cal)
        let afterJan = ProactiveScheduleCalculator.nextFireDate(for: .monthly(day: 31, hour: 9, minute: 0), after: at(2026, 1, 31, 9, 0, cal), calendar: cal)
        let first = ProactiveScheduleCalculator.nextFireDate(for: .monthly(day: 1, hour: 9, minute: 0), after: at(2026, 11, 26, 12, 0, cal), calendar: cal)
        return feb2026 == at(2026, 2, 28, 9, 0, cal) && feb2028 == at(2028, 2, 29, 9, 0, cal) && april == at(2026, 4, 30, 9, 0, cal)
            && afterJan == at(2026, 2, 28, 9, 0, cal) && first == at(2026, 12, 1, 9, 0, cal)
    }

    check("Routines: after three days asleep only the newest slot within 12 h catches up, older ones are skipped") {
        let daily = ProactiveSchedule.daily(hour: 8, minute: 0)
        let created = at(2026, 11, 1, 7, 0, cal)
        let lastRun = at(2026, 11, 22, 8, 0, cal)
        let lastKey = ProactiveScheduleCalculator.slotKey(for: lastRun, calendar: cal)
        let wake = at(2026, 11, 25, 10, 0, cal)
        let due = ProactiveScheduleCalculator.evaluateDue(schedule: daily, lastSlotKey: lastKey, lastRunAt: lastRun, createdAt: created, now: wake, calendar: cal)
        let again = ProactiveScheduleCalculator.evaluateDue(schedule: daily, lastSlotKey: due?.slotKey, lastRunAt: wake, createdAt: created,
                                                            now: wake.addingTimeInterval(60), calendar: cal)
        let late = ProactiveScheduleCalculator.evaluateDue(schedule: daily, lastSlotKey: lastKey, lastRunAt: lastRun, createdAt: created,
                                                           now: at(2026, 11, 25, 21, 0, cal), calendar: cal)
        let beforeCreation = ProactiveScheduleCalculator.evaluateDue(schedule: daily, lastSlotKey: nil, lastRunAt: nil,
                                                                     createdAt: at(2026, 11, 25, 9, 0, cal), now: wake, calendar: cal)
        // Created half a second after 08:00:00 must not fire the 08:00:00 slot.
        let subSecondAfterSlot = ProactiveScheduleCalculator.evaluateDue(schedule: daily, lastSlotKey: nil, lastRunAt: nil,
                                                                         createdAt: at(2026, 11, 25, 8, 0, cal).addingTimeInterval(0.5),
                                                                         now: wake, calendar: cal)
        // Hourly-ish weekly slots within the window still yield a single, newest slot.
        let weekdays = ProactiveScheduleCalculator.evaluateDue(schedule: .weekdays(hour: 8, minute: 0), lastSlotKey: nil, lastRunAt: nil,
                                                               createdAt: created, now: at(2026, 11, 30, 9, 0, cal), calendar: cal)
        return due?.slotKey == "2026-11-25-0800" && due?.slotDate == at(2026, 11, 25, 8, 0, cal)
            && due?.nextFireDate == at(2026, 11, 26, 8, 0, cal) && due?.disableAfterFire == false
            && again == nil && late == nil && beforeCreation == nil && subSecondAfterSlot == nil && weekdays?.slotKey == "2026-11-30-0800"
    }

    check("Routines: once fires a single time and asks to be switched off; intervals wait for their time") {
        let target = at(2026, 11, 26, 14, 0, cal)
        let created = at(2026, 11, 26, 9, 0, cal)
        let early = ProactiveScheduleCalculator.evaluateDue(schedule: .once(at: target), lastSlotKey: nil, lastRunAt: nil, createdAt: created,
                                                            now: target.addingTimeInterval(-60), calendar: cal)
        let due = ProactiveScheduleCalculator.evaluateDue(schedule: .once(at: target), lastSlotKey: nil, lastRunAt: nil, createdAt: created,
                                                          now: target.addingTimeInterval(120), calendar: cal)
        let ranAlready = ProactiveScheduleCalculator.evaluateDue(schedule: .once(at: target), lastSlotKey: due?.slotKey, lastRunAt: target,
                                                                 createdAt: created, now: target.addingTimeInterval(600), calendar: cal)
        let rescheduledTarget = at(2026, 11, 27, 15, 0, cal)
        let rescheduledOnce = ProactiveScheduleCalculator.evaluateDue(schedule: .once(at: rescheduledTarget), lastSlotKey: due?.slotKey, lastRunAt: target,
                                                                      createdAt: created, now: rescheduledTarget.addingTimeInterval(60), calendar: cal)
        let tooOld = ProactiveScheduleCalculator.evaluateDue(schedule: .once(at: target), lastSlotKey: nil, lastRunAt: nil, createdAt: created,
                                                             now: target.addingTimeInterval(25 * 3600), calendar: cal)
        let intervalWait = ProactiveScheduleCalculator.evaluateDue(schedule: .interval(minutes: 30), lastSlotKey: nil, lastRunAt: nil,
                                                                   createdAt: created, now: created.addingTimeInterval(29 * 60), calendar: cal)
        let intervalDue = ProactiveScheduleCalculator.evaluateDue(schedule: .interval(minutes: 30), lastSlotKey: nil, lastRunAt: nil,
                                                                  createdAt: created, now: created.addingTimeInterval(30 * 60), calendar: cal)
        let intervalAfterSleep = ProactiveScheduleCalculator.evaluateDue(schedule: .interval(minutes: 30), lastSlotKey: "x",
                                                                         lastRunAt: created, createdAt: created,
                                                                         now: created.addingTimeInterval(3 * 86_400), calendar: cal)
        return early == nil && due?.disableAfterFire == true && due?.slotKey == "2026-11-26-1400" && due?.nextFireDate == nil
            && ranAlready == nil && rescheduledOnce?.slotKey == "2026-11-27-1500" && rescheduledOnce?.disableAfterFire == true
            && tooOld == nil && intervalWait == nil
            && intervalDue?.nextFireDate == created.addingTimeInterval(60 * 60)
            && intervalAfterSleep?.slotDate == created.addingTimeInterval(3 * 86_400)
    }

    // MARK: Builders

    let thursday = at(2026, 11, 26, 18, 0, cal)
    let friday9 = at(2026, 11, 27, 9, 0, cal)

    check("Routines: Evening Preview lists tomorrow and what is open, quiet when nothing is there") {
        let input = RoutineDigestInput(
            now: thursday,
            events: [event("a", "Zahnarzt", friday9, location: "Praxis"), event("b", "Abgesagt", friday9, status: .cancelled),
                     event("c", "Heute", at(2026, 11, 26, 19, 0, cal)), event("d", "Abgelehnt", friday9, declined: true)],
            reminders: [ReminderItem(title: "Miete überweisen", list: "Privat", due: at(2026, 11, 25, 9, 0, cal)),
                        ReminderItem(title: "Nächste Woche", list: "Privat", due: at(2026, 12, 3, 9, 0, cal))],
            calendar: cal, language: "de")
        guard let draft = EveningPreviewBuilder.draft(input) else { return false }
        let again = EveningPreviewBuilder.draft(input)
        let empty = EveningPreviewBuilder.draft(RoutineDigestInput(now: thursday, events: [event("c", "Heute", at(2026, 11, 26, 19, 0, cal))],
                                                                   calendar: cal, language: "en"))
        let english = EveningPreviewBuilder.draft(RoutineDigestInput(now: thursday, events: [event("a", "Dentist", friday9)], calendar: cal, language: "en"))
        return draft.kind == .routine && draft.matterKey == "evening-preview:2026-11-27" && draft.title.hasPrefix("Morgen · ")
            && draft.summary.contains("1 Termin morgen") && draft.summary.contains("09:00 Zahnarzt")
            && !draft.summary.contains("Abgesagt") && !draft.summary.contains("Abgelehnt") && !draft.summary.contains("Heute")
            && draft.summary.contains("Miete überweisen (überfällig)") && !draft.summary.contains("Nächste Woche")
            && !draft.preparedPrompt.contains("Zahnarzt") && draft.sourceVersion.count == 64 && again?.sourceVersion == draft.sourceVersion
            && empty == nil && english?.summary.contains("1 appointment tomorrow") == true && english?.title.hasPrefix("Tomorrow · ") == true
    }

    check("Routines: Weekly Review counts days, finds the busiest day and confirmed overlaps, quiet for an empty week") {
        let monday = at(2026, 11, 30, 8, 0, cal)
        let events = [
            event("1", "Team", at(2026, 11, 30, 10, 0, cal), minutes: 60),
            event("2", "Kunde", at(2026, 11, 30, 10, 30, cal), minutes: 60),                       // overlaps Team
            event("3", "Vielleicht", at(2026, 11, 30, 10, 15, cal), minutes: 30, status: .tentative), // not confirmed
            event("4", "Feiertag", at(2026, 11, 30, 0, 0, cal), minutes: 1440, allDay: true),
            event("5", "Mittag", at(2026, 11, 30, 12, 0, cal), minutes: 30),
            event("6", "Review", at(2026, 12, 2, 9, 0, cal)),
            event("7", "Abgelehnt", at(2026, 12, 2, 9, 30, cal), declined: true),
            event("8", "Später", at(2026, 12, 9, 9, 0, cal)),                                       // outside the week
        ]
        let reminders = [ReminderItem(title: "Steuer", list: "Privat", due: at(2026, 11, 20, 9, 0, cal)),
                         ReminderItem(title: "Geschenk", list: "Privat", due: at(2026, 12, 4, 9, 0, cal))]
        guard let draft = WeeklyReviewBuilder.draft(RoutineDigestInput(now: monday, events: events, reminders: reminders, calendar: cal, language: "de"))
        else { return false }
        let overlaps = WeeklyReviewBuilder.overlaps(events)
        let empty = WeeklyReviewBuilder.draft(RoutineDigestInput(now: monday, events: [events[7]], calendar: cal, language: "en"))
        let english = WeeklyReviewBuilder.draft(RoutineDigestInput(now: monday, events: Array(events.prefix(2)), calendar: cal, language: "en"))
        return overlaps.count == 1 && overlaps.first?.first.title == "Team" && overlaps.first?.second.title == "Kunde"
            && draft.matterKey == "weekly-review:2026-11-30" && draft.summary.contains("6 Termine in 7 Tagen")
            && draft.summary.contains("Vollster Tag: ") && draft.summary.contains("(5)") && draft.summary.contains("1 Überschneidung")
            && draft.summary.contains("Team ↔ Kunde") && draft.summary.contains("2 fällige Erinnerungen")
            && draft.summary.contains("davon 1 überfällig") && draft.summary.contains("Steuer (überfällig)") && !draft.summary.contains("Später")
            && !draft.preparedPrompt.contains("Team") && empty == nil
            && english?.summary.contains("1 overlap") == true && english?.summary.contains("Busiest day: ") == true
    }

    // MARK: Read-only isolation

    await checkAsync("Routines: a read-only MCP host lists and runs only readers; writers and online tools are refused before dispatch") {
        var host = PippaMCPHost.demo()
        host.readOnly = true
        let confirmations = LockedBox(0)
        host.confirmAction = { _ in confirmations.mutate { $0 += 1 }; return true }
        host.confirmBrowser = { _, _, _, _ in confirmations.mutate { $0 += 1 }; return true }
        let tools = PippaMCPTools(host: host)
        let initReply = ((await mcpCall(tools, "initialize", ["protocolVersion": "2025-11-25"]))?["result"] as? [String: Any])?["instructions"] as? String ?? ""
        let listed = ((await mcpCall(tools, "tools/list"))?["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
        let names = listed.compactMap { $0["name"] as? String }
        let allRead = !names.isEmpty && names.allSatisfy { PippaActionClasses.of($0) == .read }
        let expectedReaders = PippaMCPTools.toolList().compactMap { $0["name"] as? String }.filter { PippaActionClasses.of($0) == .read }
        var refusedAll = true
        for name in ["calendar_add", "reminder_add", "calendar_update", "mail_draft", "mail_send", "mail_move", "browse", "prepare_files", "save_document"] {
            let (isError, payload) = toolPayload(await mcpCall(tools, "tools/call", ["name": name, "arguments": ["title": "x", "url": "https://example.com"]]))
            let ok = isError && payload["status"] as? String == "read_only" && payload["dispatched"] as? Bool == false
            if !ok { print("  read-only \(name): \(payload)") }
            refusedAll = refusedAll && ok
        }
        let read = toolPayload(await mcpCall(tools, "tools/call", ["name": "calendar_read", "arguments": ["period": "today"]]))
        let budget = (try? JSONSerialization.data(withJSONObject: PippaMCPTools.toolList(), options: [.sortedKeys]))?.count ?? .max
        // The full host keeps every tool listed.
        let full = ((await mcpCall(PippaMCPTools(host: PippaMCPHost.demo()), "tools/list"))?["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
        if !(allRead && names == expectedReaders) || read.isError || confirmations.value != 0 {
            print("  read-only list: \(names) expected \(expectedReaders); read: \(read); confirmations: \(confirmations.value)")
        }
        return allRead && names == expectedReaders && !names.contains("browse") && !names.contains("mail_send")
            && initReply.contains("read-only") && !initReply.contains("Mail drafts")
            && refusedAll && !read.isError && confirmations.value == 0 && budget < 10_300 && full.count == PippaMCPTools.toolNames.count
    }

    await checkAsync("Routines: read-only also filters host extra tools by their class") {
        var host = PippaMCPHost.demo()
        host.readOnly = true
        let ran = LockedBox(0)
        let result = PippaMCPToolResult(text: "{}", isError: false)
        host.extraTools = [
            PippaMCPHostTool(name: "check_reader", actionClass: .read, describe: { _ in nil }, run: { _ in ran.mutate { $0 += 1 }; return result }),
            PippaMCPHostTool(name: "check_writer", actionClass: .undoable, describe: { _ in nil }, run: { _ in ran.mutate { $0 += 1 }; return result }),
            PippaMCPHostTool(name: "check_unclassed", actionClass: nil, describe: { _ in nil }, run: { _ in ran.mutate { $0 += 1 }; return result }),
        ]
        let tools = PippaMCPTools(host: host)
        let names = (((await mcpCall(tools, "tools/list"))?["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        let reader = toolPayload(await mcpCall(tools, "tools/call", ["name": "check_reader"]))
        let writer = toolPayload(await mcpCall(tools, "tools/call", ["name": "check_writer"]))
        let unclassed = toolPayload(await mcpCall(tools, "tools/call", ["name": "check_unclassed"]))
        return names.contains("check_reader") && !names.contains("check_writer") && !names.contains("check_unclassed")
            && !reader.isError && writer.payload["status"] as? String == "read_only" && unclassed.payload["status"] as? String == "read_only"
            && ran.value == 1
    }

}
