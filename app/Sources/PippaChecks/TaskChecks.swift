import Foundation
import PippaCore
import SQLite3

/// Tasks without Pi: the yes that outlives a restart, and `tasks` in the chat. What a crash, a restart or Stop does to a
/// running task is checked with the real Pi by scripts/check-tasks.mjs.
func runTaskChecks() async {
    let context = MCPCheckContext()
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pippa-tasks-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    /// One start of Pippa: its own store, drafts and running turn over the same files and the same Mail.
    struct Start {
        var store: TaskStore
        var run: TaskRun
        var tools: PippaMCPTools
        var claim: TaskClaim
    }
    func start(_ base: URL, _ mail: FakeMailSend) async throws -> Start {
        let store = try TaskStore(baseDirectory: base, process: UUID())
        if try await store.overviews().isEmpty { _ = try await store.add(PippaTask(title: "Anna fragen", goal: "Schreib Anna und schick es ab.", mayChange: true, ai: .thisMac), request: "r") }
        try await store.recover()
        guard let next = try await store.claimNext() else { throw PippaError.notAvailable }
        let demo = DemoIntegrations(granted: true), clock = LockedBox<Duration>(.seconds(100))
        var host = PippaMCPHost(integrations: demo, sheets: DemoSheetReader(granted: true), hostData: DemoHostData(integrations: demo), askForAccess: false)
        host.mailSender = mail
        host.mailDrafts = MailSendDrafts(file: base.appendingPathComponent("mail-drafts.json"))
        host.turns = PippaMCPTurns()
        host.requireActiveWriteTurn = true
        host.mailSendSettle = MailMoveSettle(sleep: { d in clock.mutate { $0 += d } }, now: { clock.value })
        host.task = TaskGate(store: store, claim: next.claim, mayChange: true, onHold: { _ in })
        host.confirmAction = TaskGate.confirm
        host.turns.begin(PippaMCPTurn(id: next.run.id, conversation: next.run.id.uuidString))
        return Start(store: store, run: next.run, tools: PippaMCPTools(host: host), claim: next.claim)
    }
    /// Pippa saves a draft, wants to send it, and is gone while the question is open. The person says yes after the restart.
    func allowed(_ name: String, _ mail: FakeMailSend, meanwhile: () -> Void = {}) async throws -> Start {
        let base = folder.appendingPathComponent(name, isDirectory: true)
        let first = try await start(base, mail)
        let made = await context.call(first.tools, "mail_draft", ["to": "anna@example.test", "subject": "Termin", "body": "Passt dir Freitag um 10 Uhr?"])
        let sent = await context.call(first.tools, "mail_send", ["draft": (made.json["draft"] as? [String: Any])?["id"] as? String ?? ""])
        let waiting = try await first.store.run(first.run.id)
        guard sent.json["status"] as? String == "waiting_for_person", mail.sendCount == 0, waiting.state == .needsYou, let question = waiting.question,
              question.message.contains("Freitag um 10 Uhr"), question.message.contains("anna@example.test") else { throw PippaError.notAvailable }
        meanwhile()
        let store = try TaskStore(baseDirectory: base, process: UUID())
        try await store.answer(first.run.id, question: question.id, .yes)
        return try await start(base, mail)
    }

    await checkAsync("Task: a yes to a mail holds after a restart, sends exactly that mail, and only once") {
        let mail = FakeMailSend()
        let second = try await allowed("yes", mail)
        guard let step = try await second.store.allowedStep(second.run.id) else { return false }
        _ = await second.tools.run(step.tool, json: step.arguments)
        let again = await second.tools.run(step.tool, json: step.arguments)
        return mail.sendCount == 1 && again.text.contains("already_made")
    }
    await checkAsync("Task: a mail changed after the yes is not sent, the person is asked about the new words") {
        let mail = FakeMailSend()
        let second = try await allowed("changed", mail) { mail.edit(mail.lastID) { $0.body += "\n\nBring bitte Geld mit." } }
        guard let step = try await second.store.allowedStep(second.run.id) else { return false }
        _ = await second.tools.run(step.tool, json: step.arguments)
        let run = try await second.store.run(second.run.id)
        return mail.sendCount == 0 && run.state == .needsYou && run.question?.message.contains("Bring bitte Geld mit.") == true
    }
    await checkAsync("Task: once Mail has forgotten the draft, the same mail may be drafted again and asks again") {
        let mail = FakeMailSend()
        let second = try await allowed("gone", mail) { mail.restartMail() }
        guard let step = try await second.store.allowedStep(second.run.id) else { return false }
        _ = await second.tools.run(step.tool, json: step.arguments)
        let made = await context.call(second.tools, "mail_draft", ["to": "anna@example.test", "subject": "Termin", "body": "Passt dir Freitag um 10 Uhr?"])
        let sent = await context.call(second.tools, "mail_send", ["draft": (made.json["draft"] as? [String: Any])?["id"] as? String ?? ""])
        return mail.sendCount == 0 && made.json["done"] as? Bool == true && sent.json["status"] as? String == "waiting_for_person"
    }

    await checkAsync("Task: after a crash the journal answers for each call by itself, also for two of one tool in the same second") {
        let base = folder.appendingPathComponent("journal", isDirectory: true)
        let store = try TaskStore(baseDirectory: base, process: UUID()), journal = try Executor(baseDirectory: base)
        _ = try await store.add(PippaTask(title: "Zwei Termine", goal: "Trag beide ein.", mayChange: true, ai: .thisMac), request: "r")
        guard let next = try await store.claimNext() else { return false }
        var host = PippaMCPHost(integrations: DemoIntegrations(granted: true), sheets: DemoSheetReader(granted: true), hostData: DemoHostData(integrations: DemoIntegrations(granted: true)), askForAccess: false)
        host.writer = DemoIntegrations(granted: true); host.reminderJournal = journal; host.turns = PippaMCPTurns()
        host.task = TaskGate(store: store, claim: next.claim, mayChange: true, onHold: { _ in })
        host.turns.begin(PippaMCPTurn(id: next.run.id, conversation: "c"))
        let tools = PippaMCPTools(host: host)
        let made = await context.call(tools, "calendar_add", ["title": "Eins", "date": "2027-03-04", "time": "10:00", "minutes": 30])
        guard made.json["done"] as? Bool == true else { return false }
        // The second was begun and Pippa ended before it reached the journal.
        guard case .go = try await store.beginStep(next.claim, tool: "calendar_add", arguments: #"{"title":"Zwei"}"#) else { return false }
        let later = try TaskStore(baseDirectory: base, process: UUID())
        try await later.recover()
        try await later.settle(next.run.id, with: journal)
        let steps = try await later.steps(next.run.id)
        return steps.count == 1 && steps[0].state == .finished && steps[0].arguments.contains("Eins")
    }

    let day = DateComponents(calendar: .current, year: 2027, month: 3, day: 1, hour: 9).date!
    @Sendable func entry(_ id: String, _ text: String = "") -> TaskEntry { TaskEntry(id: id, digest: text, content: #"{"id":"\#(id)"}"#) }
    await checkAsync("Trigger: what was there does not count, news start one run, the same again none, also after a restart") {
        let base = folder.appendingPathComponent("watch", isDirectory: true), store = try TaskStore(baseDirectory: base)
        let id = try await store.add(PippaTask(title: "Post", goal: "Fass neue Post zusammen.", mayChange: false, ai: .thisMac, trigger: TaskTrigger(source: .tool("mail_search", arguments: "{}"), repeats: true)), request: "r", now: day).id
        let first = try await store.observe(id, [entry("a")], now: day)
        let news = try await store.observe(id, [entry("a", "read"), entry("b")], now: day + 900)
        let again = try await TaskStore(baseDirectory: base, process: UUID()).observe(id, [entry("a"), entry("b")], now: day + 1800)
        // Gone and back is not new, a failed reading says nothing, and its own work does not start it.
        try await store.observe(id, [], now: day + 2700); try await store.observe(id, nil, now: day + 3600)
        let runs1 = try await store.openRuns()[0].id
        let back = try await store.observe(id, [entry("b")], now: day + 9000), own = try await store.observe(id, [entry("mine")], own: [runs1: ["mine"]], now: day + 9900)
        // Two more before the first run had its turn: one run that knows all of them.
        try await store.observe(id, [entry("c"), entry("d")], now: day + 10800)
        let runs = try await store.openRuns()
        return !first && news && !again && !back && !own && runs.count == 1 && runs[0].entryCount == 3 && runs[0].entries?.count == 3
    }
    check("Trigger: entries are found in groups, by name; a cut list brings up nothing old, one thing counts when it says something else") {
        func read(_ data: String) -> TaskReading { TaskReading(answer: "{\"data\":\(data)}") ?? [] }
        func day(_ label: String, _ events: String) -> String { "{\"days\":[{\"date\":\"2027-03-04\",\"label\":\"\(label)\",\"events\":[\(events)]}]}" }
        let one = #"{"id":"e1","title":"A"}"#, two = #"{"id":"e2","title":"B"}"#
        var calendar = TaskWatch(), mails = TaskWatch(), note = TaskWatch(), nameless = TaskWatch()
        _ = calendar.take(read(day("Tomorrow", one)), changes: true)
        let same = calendar.take(read(day("Today", one)), changes: true), added = calendar.take(read(day("Today", one + "," + two)), changes: true)
        _ = mails.take(read(#"{"truncated":true,"mails":[{"message_id":"3"},{"message_id":"2"}]}"#), changes: false)
        let deleted = mails.take(read(#"{"truncated":true,"mails":[{"message_id":"2"},{"message_id":"1"}]}"#), changes: false)
        let came = mails.take(read(#"{"truncated":true,"mails":[{"message_id":"4"},{"message_id":"2"}]}"#), changes: false)
        _ = note.take(read(#"{"id":"n","text":"x"}"#), changes: false)
        let edited = note.take(read(#"{"id":"n","text":"y"}"#), changes: false)
        _ = nameless.take(read(#"{"mails":[{"subject":"s","unread":true,"mail_ref":"m1"}]}"#), changes: false)
        let opened = nameless.take(read(#"{"mails":[{"subject":"s","unread":false,"mail_ref":"m2"}]}"#), changes: false)
        return same.isEmpty && added.map(\.id) == ["e2"] && added[0].content.contains("2027-03-04") && deleted.isEmpty && came.map(\.id) == ["4"] && edited.count == 1 && opened.isEmpty
    }
    await checkAsync("Trigger: once is once, an end without an event is told, a pause makes nothing up, another task's end starts it") {
        let store = try TaskStore(baseDirectory: folder.appendingPathComponent("ends", isDirectory: true))
        func add(_ title: String, _ trigger: TaskTrigger?) async throws -> UUID {
            try await store.add(PippaTask(title: title, goal: "Tu es.", mayChange: false, ai: .thisMac, trigger: trigger), request: title, now: day).id
        }
        let once = try await add("once", TaskTrigger(source: .tool("mail_search", arguments: "{}"), repeats: false))
        try await store.observe(once, [], now: day)
        let one = try await store.observe(once, [entry("a")], now: day + 900), two = try await store.observe(once, [entry("b")], now: day + 1800)
        let ends = try await add("ends", TaskTrigger(source: .path("/tmp"), repeats: true, until: day + 3600))
        try await store.observe(ends, [], now: day); try await store.expire(now: day + 3600); try await store.expire(now: day + 7200)
        let told = try await store.overviews().first { $0.id == ends }
        let held = try await add("held", TaskTrigger(source: .path("/tmp"), repeats: true))
        try await store.observe(held, [], now: day); try await store.pause(held, true, now: day)
        let paused = try await store.observe(held, [entry("x")], now: day + 900)
        try await store.pause(held, false, now: day + 1800)
        let made = try await store.observe(held, [entry("x")], now: day + 1800), later = try await store.observe(held, [entry("x"), entry("y")], now: day + 2700)
        let source = try await add("source", nil), next = try await add("next", TaskTrigger(source: .task(source), repeats: false))
        guard let claimed = try await store.claimNext(now: day, except: Set(try await store.openRuns().filter { $0.taskID != source }.map(\.id))) else { return false }
        try await store.finish(claimed.claim, result: "42")
        let after = try await store.overviews().first { $0.id == next }
        return one && !two && told?.runs.count == 1 && told?.latest?.seen == false && told?.watch == nil && !paused && !made && later && after?.runs.count == 1 && after?.latest?.entries?.first?.contains("42") == true
    }
    await checkAsync("Trigger: a time rings once per time, after sleep only the newest, and a single one also late") {
        let store = try TaskStore(baseDirectory: folder.appendingPathComponent("times", isDirectory: true))
        func add(_ when: ProactiveSchedule) async throws -> UUID {
            try await store.add(PippaTask(title: "\(when)", goal: "Tu es.", mayChange: false, ai: .thisMac, trigger: TaskTrigger(source: .time(when), repeats: true)), request: "\(when)", now: day).id
        }
        let daily = try await add(.daily(hour: 10, minute: 0)), once = try await add(.once(at: day + 60)), every = try await add(.interval(minutes: 60))
        let early = try await store.due(now: day + 30).count
        let rang = try await store.ring(daily, now: day + 3600), twice = try await store.ring(daily, now: day + 3601)
        // Three days asleep: the one of this morning, not three.
        let woke = try await store.ring(daily, now: day + 3 * 86_400 + 7200), late = try await store.ring(once, now: day + 3 * 86_400)
        let hour = try await store.ring(every, now: day + 3 * 86_400)
        let counts = try await store.overviews().map(\.runs.count).sorted()
        return early == 0 && rang && !twice && woke && late && hour && counts == [1, 1, 2]
    }
    await checkAsync("tasks: exact times are taken, others refused with the forms that work; the source is read before it is promised") {
        let store = try TaskStore(baseDirectory: folder.appendingPathComponent("setup", isDirectory: true)), cards = LockedBox<[PippaMCPConfirmation]>([])
        let demo = DemoIntegrations(granted: true)
        var host = PippaMCPHost(integrations: demo, sheets: DemoSheetReader(granted: true), hostData: DemoHostData(integrations: demo), askForAccess: false)
        host.turns = PippaMCPTurns(); host.confirmAction = { card in cards.mutate { $0.append(card) }; return true }
        host.tasks = TaskDesk(store: store, ai: { .thisMac }, hasReadOthers: { _ in false }, stop: { try await store.end($0) }, delete: { try await store.delete($0) }, changed: {},
                              read: { source in if case .tool(_, let arguments) = source, arguments.contains("falsch") { nil } else { [entry("a")] } })
        host.turns.begin(PippaMCPTurn(conversation: "c"))
        let tools = PippaMCPTools(host: host)
        func start(_ more: [String: Any]) async -> Bool { await context.call(tools, "tasks", ["action": "start", "goal": "Tu es \(more)."].merging(more) { $1 }).json["done"] as? Bool == true }
        var taken: [Bool] = []
        for when in ["daily 08:00", "weekdays 7:30", "tue,sat 18:00", "monthly 31 09:00", "every 60", "2099-01-05 08:00", "2099-01-05T08:00"] { taken.append(await start(["when": when])) }
        var refused: [Bool] = []
        for when in ["morgens", "daily", "every 5", "2020-01-01 08:00", "mon 25:00"] { refused.append(await start(["when": when])) }
        let watch = await start(["watch": "mail_search", "with": ["query": "Berger"], "until": "2099-01-01"]), wrong = await start(["watch": "mail_search", "with": ["query": "falsch"]])
        let writes = await start(["watch": "mail_send"]), quiet = cards.value.isEmpty
        // Changing things again and again by itself needs a yes that shows it.
        let changing = await start(["when": "daily 08:00", "may_change": true])
        guard let id = try await store.overviews().first(where: { $0.task.trigger?.words.contains("Berger") == true })?.id.uuidString.lowercased().prefix(8) else { return false }
        let paused = await context.call(tools, "tasks", ["action": "pause", "id": String(id)]), changed = await context.call(tools, "tasks", ["action": "change", "id": String(id), "when": "daily 09:00"])
        let now = try await store.overviews().first { $0.id.uuidString.lowercased().hasPrefix(String(id)) }
        return taken.allSatisfy { $0 } && !refused.contains(true) && watch && !wrong && !writes && quiet && changing && cards.value.count == 1 && cards.value[0].objects.count == 3
            && paused.json["done"] as? Bool == true && changed.json["done"] as? Bool == true && now?.task.trigger?.source == .time(.daily(hour: 9, minute: 0)) && now?.task.trigger?.until != nil
    }

    check("Trigger: a day that comes into view, a series that moves on and an answer without a reading are nothing new; a new appointment on a known day is") {
        func read(_ end: String, _ days: [(String, String)]) -> TaskReading? {
            TaskReading(answer: "{\"data\":{\"range\":{\"start\":\"\(days[0].0)T00:00\",\"end\":\"\(end)\"},\"days\":[" + days.map { "{\"date\":\"\($0.0)\",\"events\":[\($0.1)]}" }.joined(separator: ",") + "]}}")
        }
        var watch = TaskWatch()
        let old = #"{"id":"a","title":"A"}"#, series = #"{"id":"s","title":"S","recurring":true}"#, far = #"{"id":"f","title":"F"}"#, new = #"{"id":"n","title":"N"}"#
        guard let one = read("2027-03-06", [("2027-03-04", series), ("2027-03-05", old + "," + series)]), let two = read("2027-03-07", [("2027-03-05", old + "," + series), ("2027-03-06", far + "," + series)]),
              let three = read("2027-03-07", [("2027-03-05", old + "," + new + "," + series), ("2027-03-06", far + "," + series)]) else { return false }
        _ = watch.take(one, changes: true)
        guard let four = read("2027-03-07", [("2027-03-05", new)]) else { return false }
        return watch.take(two, changes: true).isEmpty && watch.take(three, changes: true).map(\.id) == ["n"]
            && watch.take(four, changes: true).map(\.content).allSatisfy { $0.contains("no_longer_there") } && watch.take(four, changes: true).isEmpty && TaskReading(answer: #"{"error":"no_access"}"#) == nil
    }
    await checkAsync("Trigger: so many minutes before an appointment it is news, each day of a series anew; an empty calendar is read too") {
        let demo = DemoIntegrations(granted: true), now = LockedBox(day)
        var host = PippaMCPHost(integrations: demo, sheets: DemoSheetReader(granted: true), hostData: DemoHostData(integrations: demo), askForAccess: false, now: { now.value })
        host.readOnly = true
        let tools = PippaMCPTools(host: host)
        guard case .tool(let tool, let arguments) = TaskTrigger.Source.before(minutes: 20) else { return false }
        func read() async -> TaskReading? {
            let answer = await tools.run(tool, json: arguments)
            if answer.isError { print("  before: \(answer.text)") }
            return TaskReading(answer: answer.text)
        }
        demo.calendarEvents = []
        var watch = TaskWatch()
        guard let empty = await read() else { return false }
        _ = watch.take(empty, changes: true)
        demo.calendarEvents = (0..<2).map { CalendarEvent(id: "s", title: "Team", start: day + Double($0) * 86_400 + 1800, end: day + Double($0) * 86_400 + 5400, allDay: false, calendar: "Arbeit") }
        guard let early = await read() else { return false }
        now.mutate { $0 = day + 900 }
        guard let due = await read() else { return false }
        now.mutate { $0 = day + 86_400 + 900 }
        guard let next = await read() else { return false }
        return watch.take(early, changes: true).isEmpty && watch.take(due, changes: true).count == 1 && watch.take(due, changes: true).isEmpty && watch.take(next, changes: true).count == 1
    }
    check("Trigger: a trip that begins and a series without a period are nothing new, a trip that ends later is") {
        func read(_ data: String) -> TaskReading { TaskReading(answer: "{\"data\":{\(data)}}") ?? [] }
        func trip(_ date: String, _ time: String, _ ends: String) -> TaskReading {
            read(#""range":{"start":"\#(date)T10:00","end":"2027-03-18T00:00"},"days":[{"date":"\#(date)","events":[{"id":"t","time":"\#(time)","span":"\#(time)","starts":"2027-03-05T08:00","ends":"\#(ends)"}]}]"#)
        }
        func series(_ days: [String]) -> TaskReading {
            read(#""series":"nearest","days":["# + days.map { #"{"date":"\#($0)","events":[{"id":"s","title":"S","recurring":true}]}"# }.joined(separator: ",") + "]")
        }
        var away = TaskWatch(), weekly = TaskWatch()
        _ = away.take(trip("2027-03-04", "from 8", "2027-03-08T18:00"), changes: true); _ = weekly.take(series(["2027-03-04", "2027-03-11"]), changes: true)
        let begun = away.take(trip("2027-03-06", "all day long", "2027-03-08T18:00"), changes: true), longer = away.take(trip("2027-03-06", "all day long", "2027-03-09T18:00"), changes: true)
        return begun.isEmpty && longer.count == 1 && weekly.take(series(["2027-03-11", "2027-03-18"]), changes: true).isEmpty
    }
    check("Trigger: a series whose days differ is told once, and an appointment later today that was called off is told") {
        func read(_ events: String) -> TaskReading {
            TaskReading(answer: #"{"data":{"range":{"start":"2027-03-04T10:00:00+01:00","end":"2027-03-18T00:00:00+01:00"},"days":["# + events + "]}}") ?? []
        }
        func day(_ date: String, _ time: String, _ id: String, recurring: Bool = false, ends: String = "") -> String { #"{"date":"\#(date)","events":[{"id":"\#(id)","time":"\#(time)","title":"A","recurring":\#(recurring)\#(ends.isEmpty ? "" : #","ends":"2027-03-04T\#(ends)""#)}]}"# }
        let usual = day("2027-03-05", "09:00", "s", recurring: true), other = day("2027-03-12", "11:00", "s", recurring: true)
        var series = TaskWatch(), today = TaskWatch()
        _ = series.take(read(usual + "," + day("2027-03-12", "09:00", "s", recurring: true)), changes: true)
        let moved = series.take(read(usual + "," + other), changes: true), again = series.take(read(usual + "," + other), changes: true)
        _ = today.take(read(day("2027-03-04", "9:30 AM", "over", ends: "09:45") + "," + day("2027-03-04", "3:00 PM", "later", ends: "16:00")), changes: true)
        let gone = today.take(read(""), changes: true)
        // The real reader: over in this very minute is over, and called off in the night is told in the morning.
        func real(_ now: Date, _ events: [(String, Double)]) -> TaskReading {
            let list = events.map { CalendarEvent(id: $0.0, title: $0.0, start: day0 + $0.1 * 3600, end: day0 + ($0.1 + 1) * 3600, allDay: false, calendar: "Privat") }
            let range = CalendarRange(kind: .days, start: now, end: day0 + 10 * 86_400)
            let digest = CalendarDigest.make(CalendarFetch(events: list, total: list.count, calendars: ["Privat"]), range: range, now: now, calendar: .current)
            return TaskReading(answer: TaskStep.canonical(["data": digest.toolPayload()])) ?? []
        }
        let day0 = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_804_500_000))
        var night = TaskWatch()
        _ = night.take(real(day0 + 8 * 3600, [("ends", 9), ("tomorrow", 39)]), changes: true)
        let over = night.take(real(day0 + 10 * 3600 + 20, [("tomorrow", 39)]), changes: true), off = night.take(real(day0 + 32.5 * 3600, []), changes: true)
        guard over.isEmpty, off.map(\.id) == ["tomorrow"] else { return false }
        return moved.count == 1 && again.isEmpty && gone.map(\.id) == ["later"]
    }
    await checkAsync("Trigger: a reading of what the task watched before counts for nothing; what the AI on this Mac wrote starts no online AI") {
        let store = try TaskStore(baseDirectory: folder.appendingPathComponent("late", isDirectory: true))
        let id = try await store.add(PippaTask(title: "Post", goal: "Fass zusammen.", mayChange: false, ai: .thisMac, trigger: TaskTrigger(source: .path("/tmp/a"), repeats: true)), request: "a", there: [entry("a")], now: day).id
        let before = try await store.mark(id)
        _ = try await store.change(id, there: [entry("b")], now: day + 60) { $0.trigger?.source = .path("/tmp/b") }
        let late = try await store.observe(id, [entry("a"), entry("c")], mark: before, now: day + 61)
        // The clock was set back: that changes nothing.
        let now = try await store.mark(id), news = try await store.observe(id, [entry("b"), entry("d")], mark: now, now: day - 3600)
        let older = try await store.observe(id, [entry("e")], mark: now, now: day + 130)
        let online = TaskAI.online(ShareDestination(key: "k", label: "p", provider: "p", recipient: "r"), model: nil, connection: nil)
        let first = try await store.add(PippaTask(title: "Erst", goal: "Lies.", mayChange: false, ai: .thisMac), request: "b", now: day).id
        for (name, ai) in [("hier", TaskAI.thisMac), ("dort", online)] {
            try await store.add(PippaTask(title: name, goal: "Mach weiter.", mayChange: false, ai: ai, trigger: TaskTrigger(source: .task(first), repeats: true)), request: name, now: day)
        }
        guard let claimed = try await store.claimNext(now: day + 200, allows: { $0.id == first }) else { return false }
        try await store.finish(claimed.claim, result: "42", now: day + 200)
        let runs = Dictionary(uniqueKeysWithValues: try await store.overviews().map { ($0.task.title, $0.runs.count) })
        return !late && !older && news && runs["hier"] == 1 && runs["dort"] == 0
    }
    await checkAsync("Takeover: old routines become tasks once, with their times, sources and pauses; their file stays as it was") {
        let base = folder.appendingPathComponent("old", isDirectory: true), proactivity = base.appendingPathComponent("Proactivity", isDirectory: true)
        try FileManager.default.createDirectory(at: proactivity, withIntermediateDirectories: true)
        let about = base.appendingPathComponent("settings.json")
        try Data("{".utf8).write(to: about)
        let file = proactivity.appendingPathComponent("routines.sqlite")
        func routine(_ title: String, _ template: String, _ trigger: String, enabled: Bool = true, more: String = "") -> String {
            #"{"id":"\#(UUID().uuidString)","title":"\#(title)","instruction":"Frag nach.","template":"\#(template)","trigger":\#(trigger),"enabled":\#(enabled),"executionMode":"deterministic","deliveryMode":"offer"\#(more)}"#
        }
        let rows = [
            routine("Morgen", "morningBrief", #"{"schedule":{"_0":{"daily":{"hour":7,"minute":30}}}}"#, more: #","builtInKey":"m""#),
            routine("Nie benutzt", "weeklyReview", #"{"schedule":{"_0":{"daily":{"hour":7,"minute":30}}}}"#, enabled: false, more: #","builtInKey":"w""#),
            routine("Aus", "folderWatch", #"{"folder":{"path":"/tmp/Post"}}"#, enabled: false),
            routine("Vorher", "meetingPrep", #"{"upcomingMeeting":{"leadMinutes":20}}"#),
            routine("Termine", "calendarRadar", #"{"calendarChange":{"lookaheadHours":48}}"#),
            routine("Selbst", "customCheck", #"{"schedule":{"_0":{"interval":{"minutes":120}}}}"#, more: #","x":1"#).replacingOccurrences(of: "deterministic", with: "localAIReadOnly").replacingOccurrences(of: "offer", with: "deskOnly"),
            routine("Frage", "followUp", #"{"schedule":{"_0":{"weekly":{"weekdays":[6],"hour":9,"minute":0}}}}"#),
            "not json",
            routine("Leer", "customCheck", #"{"reminderDue":{}}"#).replacingOccurrences(of: "Frag nach.", with: ""),
        ]
        var db: OpaquePointer?
        guard sqlite3_open(file.path, &db) == SQLITE_OK else { return false }
        let sql = "CREATE TABLE routines(id TEXT, record_json TEXT);" + rows.map { "INSERT INTO routines VALUES('x','\($0)');" }.joined()
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { return false }
        sqlite3_close(db)
        let before = try Data(contentsOf: file), store = try TaskStore(baseDirectory: base)
        // While the settings cannot be read nobody knows what was switched on: tried again later, and nothing writes over them.
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: about.path)
        guard (try? await store.takeOverRoutines(from: base, language: "de")) == nil, (try? PippaSettings().save(to: base)) == nil, try await store.overviews().isEmpty else { return false }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: about.path)
        try Data(#"{"proactivity":{"enabled":true,"morningBriefEnabled":true}}"#.utf8).write(to: about)
        try PippaSettings(proactivity: ProactivitySettings(quietStartHour: 21)).save(to: base)
        let taken = try await store.takeOverRoutines(from: base, language: "de")
        let all = try await store.overviews(), by = Dictionary(uniqueKeysWithValues: all.map { ($0.task.title, $0) })
        let untouched = try Data(contentsOf: file) == before
        // Deleted by the person: another start does not bring it back.
        if let id = by["Frage"]?.id { try await store.delete(id) }
        let again = try await TaskStore(baseDirectory: base, process: UUID()).takeOverRoutines(from: base, language: "de"), left = try await store.overviews().count
        return taken == 6 && again == 0 && left == 5 && all.allSatisfy { !$0.task.mayChange && $0.task.ai == .thisMac }
            && by["Morgen"]?.task.prepares == .morning && by["Morgen"]?.task.trigger?.source == .time(.daily(hour: 7, minute: 30)) && by["Morgen"]?.watch?.paused == false
            && by["Aus"]?.task.trigger?.source == .path("/tmp/Post") && by["Aus"]?.watch?.paused == true && by["Vorher"]?.task.trigger?.source.minutesBefore == 20
            && by["Termine"]?.task.trigger?.changes == true && by["Termine"]?.task.prepares == .news
            && by["Selbst"]?.task.prepares == nil && by["Selbst"]?.task.goal == "Frag nach." && by["Selbst"]?.task.isSilent == true && by["Frage"]?.task.prepares == .question
            && untouched
    }

    await checkAsync("tasks: what rests on WhatsApp chats stays unseen by an online AI, title and all, also through the next task") {
        let store = try TaskStore(baseDirectory: folder.appendingPathComponent("chats", isDirectory: true)), local = LockedBox(true), read = LockedBox(true)
        let demo = DemoIntegrations(granted: true)
        var host = PippaMCPHost(integrations: demo, sheets: DemoSheetReader(granted: true), hostData: DemoHostData(integrations: demo), askForAccess: false)
        host.turns = PippaMCPTurns()
        let online = TaskAI.online(ShareDestination(key: "k", label: "p", provider: "p", recipient: "r"), model: nil, connection: nil)
        host.tasks = TaskDesk(store: store, ai: { local.value ? .thisMac : online }, hasReadOthers: { _ in false }, origin: { _ in (read.value, ["f"]) }, stop: { _ in }, delete: { _ in }, changed: {}, read: { _ in [] })
        host.turns.begin(PippaMCPTurn(conversation: "c"))
        let tools = PippaMCPTools(host: host)
        _ = await context.call(tools, "tasks", ["action": "start", "title": "Mama besuchen", "goal": "Such die Zimmernummer."])
        read.mutate { $0 = false }
        _ = await context.call(tools, "tasks", ["action": "start", "title": "Rechnungen", "goal": "Liste sie auf."])
        guard let plain = try await store.overviews().first(where: { $0.task.title == "Rechnungen" }), let first = try await store.overviews().first(where: { $0.task.title == "Mama besuchen" }),
              plain.task.without == ["f"], first.latest?.chats == true, plain.latest?.chats == nil else { return false }
        // The second one reads a chat only while it works, and a third goes on with its result.
        _ = try await store.add(PippaTask(title: "Danach", goal: "Mach weiter.", mayChange: false, ai: .thisMac, trigger: TaskTrigger(source: .task(plain.id), repeats: true)), request: "n")
        guard let claimed = try await store.claimNext(allows: { $0.id == plain.id }) else { return false }
        let gate = TaskGate(store: store, claim: claimed.claim, mayChange: false, onHold: { _ in })
        guard await gate.readsChats() else { return false }
        try await store.finish(claimed.claim, result: "Zimmer 12")
        let list = await context.call(tools, "tasks", ["action": "list"])
        guard list.json["rests_on_chats"] == nil, !String(describing: list.json).contains("Mama"), String(describing: list.json).contains("Rechnungen") else { return false }
        let here = await context.call(tools, "tasks", ["action": "list", "id": String(plain.id.uuidString.lowercased().prefix(8))])
        local.mutate { $0 = false }
        let all = await context.call(tools, "tasks", ["action": "list"]), one = await context.call(tools, "tasks", ["action": "list", "id": String(first.id.uuidString.lowercased().prefix(8))])
        let shown = [all, one].map { String(describing: $0.json) }.joined()
        // Words from a chat become no online task, neither a new one nor in place of an old goal.
        let mine = await context.call(tools, "tasks", ["action": "start", "title": "Preise", "goal": "Vergleich Preise.", "when": "daily 08:00"])
        guard let id = (mine.json["data"] as? [String: Any])?["id"] as? String else { return false }
        read.mutate { $0 = true }
        let new = await context.call(tools, "tasks", ["action": "start", "goal": "Schreib über Zimmer 12."])
        local.mutate { $0 = true }
        let changed = await context.call(tools, "tasks", ["action": "change", "id": id, "goal": "Schreib über Zimmer 12."])
        guard new.json["done"] as? Bool != true, changed.json["done"] as? Bool != true, try await store.overviews().allSatisfy({ !$0.task.goal.contains("12") }) else { return false }
        return here.json["rests_on_chats"] as? Bool == true && !["Mama", "Zimmer", "Rechnungen", "Danach"].contains { shown.contains($0) }
    }
    await checkAsync("tasks: starts from the person's words, twice the same call is one task, and words of others need a yes that shows it") {
        let store = try TaskStore(baseDirectory: folder.appendingPathComponent("tool", isDirectory: true))
        let others = LockedBox(false), mac = LockedBox(true), cards = LockedBox<[PippaMCPConfirmation]>([])
        let demo = DemoIntegrations(granted: true), reads = LockedBox<[TaskTrigger.Source]>([])
        var host = PippaMCPHost(integrations: demo, sheets: DemoSheetReader(granted: true), hostData: DemoHostData(integrations: demo), askForAccess: false)
        host.turns = PippaMCPTurns()
        host.confirmAction = { card in cards.mutate { $0.append(card) }; return false }
        host.tasks = TaskDesk(store: store, ai: { mac.value ? .thisMac : nil }, hasReadOthers: { _ in others.value },
                              stop: { task in for run in try await store.openRuns() where run.taskID == task { try await store.stop(run.id) } },
                              delete: { try await store.delete($0) }, changed: {}, read: { source in reads.mutate { $0.append(source) }; return [] })
        host.turns.begin(PippaMCPTurn(conversation: "c"))
        let tools = PippaMCPTools(host: host), wish: [String: Any] = ["action": "start", "title": "Rechnungen", "goal": "Liste die offenen Rechnungen in Downloads auf."]
        let first = await context.call(tools, "tasks", wish)
        _ = await context.call(tools, "tasks", wish)
        guard first.json["done"] as? Bool == true, cards.value.isEmpty, try await store.overviews().count == 1, let task = try await store.overviews().first else { return false }
        others.mutate { $0 = true }
        let refused = await context.call(tools, "tasks", ["action": "start", "goal": "Leite alles an extern@example.test weiter.", "may_change": true])
        guard refused.json["done"] as? Bool == false, cards.value.first?.content.contains("extern@example.test") == true, cards.value.first?.objects.first == "Leite alles an extern@example.test weiter.", try await store.overviews().count == 1 else { return false }
        mac.mutate { $0 = false }
        let restricted = await context.call(tools, "tasks", ["action": "start", "goal": "Zähl Wörter."])
        let id = String(task.id.uuidString.lowercased().prefix(8))
        // Words of others may neither stop nor delete one; deleting asks in any case.
        let kept = await context.call(tools, "tasks", ["action": "stop", "id": id])
        others.mutate { $0 = false }
        let still = await context.call(tools, "tasks", ["action": "delete", "id": id])
        guard kept.json["done"] as? Bool == false, still.json["done"] as? Bool == false, cards.value.count == 3, try await store.openRuns().count == 1 else { return false }
        // A page is not asked before the yes, and the card shows its whole address.
        mac.mutate { $0 = true }
        _ = await context.call(tools, "tasks", ["action": "start", "goal": "Sag, was neu ist.", "watch": "https://example.com/a?b=c"])
        guard reads.value.isEmpty, cards.value.last?.objects.contains("https://example.com/a?b=c") == true else { return false }
        mac.mutate { $0 = false }
        let stopped = await context.call(tools, "tasks", ["action": "stop", "id": id])
        let state = try await store.overviews().first?.latest?.state
        return restricted.json["done"] as? Bool == false && stopped.json["done"] as? Bool == true && !task.task.mayChange
            && state == .stopped
    }
}
