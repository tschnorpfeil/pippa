#if DEBUG
import AppKit
import PippaCore

/// `Pippa --check-tasks`: the task engine as the app runs it, with the real Pi and its real tools, on an invented calendar
/// kept in a file, without a window. scripts/check-tasks.mjs plays the model, sends lines to standard input and ends this
/// process in the middle of things. Everything lies in the run's own home folder (`PIPPA_CHECK_HOME`).
@MainActor
enum TaskRunCheck {
    static func run() async {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let calendar = FileCalendar(file: home.appendingPathComponent("calendar.jsonl"), sent: home.appendingPathComponent("sent.jsonl"))
        let journal = try? Executor()
        PippaMCPService.baseHost = {
            var host = PippaMCPHost.demo()
            host.integrations = calendar.demo
            host.writer = calendar
            host.reminderJournal = journal
            host.requiresReminderJournal = true
            host.browser = FileBrowser(folder: home)
            host.resolveHostIsPrivate = { _ in false }
            // Stands for everything that leaves the Mac: its card shows the text, and it writes one line per time it runs.
            host.extraTools = [PippaMCPHostTool(name: "send_note", actionClass: .external, describe: { arguments in
                PippaMCPConfirmation(tool: "send_note", actionClass: .external, title: "Send this note?", content: calendar.wording(arguments["text"] as? String ?? ""),
                                     confirmLabel: "Send", declineLabel: "Don’t Send")
            }, run: { arguments in
                calendar.send(arguments["text"] as? String ?? "")
                return PippaMCPToolResult(text: #"{"done":true,"status":"sent"}"#, isError: false)
            })]
            return host
        }
        let engine = TaskEngine.shared
        // A card in the chat is said and answered with yes; any other question gets no answer.
        Approvals.shared.fallback = { request in
            say(["asks": request.title + "\n" + (request.message ?? "")])
            return request.method == "confirm" ? .confirmed(true) : .cancelled
        }
        engine.start()
        ProactivityCoordinator.shared.start()
        Task.detached { while let line = readLine() { await command(line, calendar) } }
        var last = "", told: UUID?
        while true {
            let state = engine.overviews.map { task -> [String: Any] in
                let run = task.latest
                return ["title": task.task.title, "goal": task.task.goal, "trigger": task.task.trigger?.words ?? "", "source": task.task.trigger.map { "\($0.source)" } ?? "", "once": task.task.trigger?.repeats == false,
                        "prepares": task.task.prepares?.rawValue ?? "", "change": task.task.mayChange, "state": run?.state.rawValue ?? "", "question": run?.question?.title ?? "", "message": run?.question?.message ?? "",
                        "prepared": ProactivityCoordinator.shared.openMatters.map { $0.title + "\n" + $0.summary },
                        "result": run?.result ?? "", "failures": run?.failures ?? 0, "runs": task.runs.count,
                        "waits": task.watch.map { $0.paused ? "paused" : $0.seen == nil && task.task.trigger?.isWatch == true ? "unread" : "waits" } ?? "over", "unread": task.watch?.failures ?? 0]
            }
            if !ChatModel.shared.isAnswering, let answer = ChatModel.shared.current?.messages.last, answer.id != told, answer.role != .user {
                told = answer.id
                say(["chat": answer.text, "error": answer.error ?? ""])
            }
            let line = String(decoding: (try? JSONSerialization.data(withJSONObject: state, options: .sortedKeys)) ?? Data(), as: UTF8.self)
            if line != last { print(line); fflush(stdout); last = line }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private static func say(_ value: [String: String]) {
        print(String(decoding: (try? JSONSerialization.data(withJSONObject: value)) ?? Data(), as: UTF8.self))
        fflush(stdout)
    }

    private static func command(_ line: String, _ calendar: FileCalendar) async {
        guard let value = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { return }
        let engine = TaskEngine.shared, latest = engine.overviews.first?.latest
        // A sentence in the chat, in a new conversation, answered by whatever AI this home folder is set up with.
        if let words = value["say"] as? String {
            let chat = ChatModel.shared
            chat.newConversation()
            chat.submit(ShareComposer(text: words))
        }
        if let goal = value["add"] as? String {
            let task = PippaTask(title: String(goal.prefix(40)), goal: goal, mayChange: value["news"] == nil && value["change"] as? Bool ?? true, ai: .thisMac,
                                 prepares: value["news"] == nil ? nil : .news, trigger: trigger(value, after: engine.overviews.first?.id), sites: value["sites"] as? [String])
            _ = try? await engine.store?.add(task, request: value["request"] as? String ?? UUID().uuidString)
            engine.look()
        }
        if let reply = value["answer"] as? String, let latest, let question = latest.question {
            await engine.answer(latest.id, question.id, reply == "yes" ? .yes : reply == "no" ? .no : .text(reply))
        }
        // Continue in Chat, and the next message there.
        if let words = value["continue"] as? String, let task = engine.overviews.first, let latest {
            ChatModel.shared.open(task.task, latest)
            ChatModel.shared.submit(ShareComposer(text: words))
        }
        // Someone else puts an event into the calendar; `look`: the source is read now.
        if let title = value["event"] as? String { calendar.invite(title) }
        if value["look"] != nil, let task = engine.overviews.first?.id { await engine.now(task) }
        if let paused = value["pause"] as? Bool, let task = engine.overviews.first?.id { await engine.pause(task, paused) }
        if value["delete"] != nil, let task = engine.overviews.first?.id { try? await engine.delete(task) }
        if value["stop"] != nil, let task = engine.overviews.first?.id { try? await engine.stop(task) }
        if value["hurry"] != nil, let latest { await engine.hurry(latest.id) }
        if value["quit"] != nil { await engine.shutdown(); exit(0) }
    }
}

extension TaskRunCheck {
    /// `at` and `until` in seconds from now, `calendar`: news there, `path`: news in a folder, `after`: the newest task.
    private static func trigger(_ value: [String: Any], after task: UUID?) -> TaskTrigger? {
        let soon = { (key: String) in (value[key] as? Double).map { Date().addingTimeInterval($0) } }
        let source: TaskTrigger.Source? = if let at = soon("at") { .time(.once(at: at)) }
            else if value["calendar"] != nil { .tool("calendar_read", arguments: #"{"end":"2027-03-31","period":"dates","start":"2027-03-01"}"#) }
            else if let path = value["path"] as? String { .path(path) }
            else if value["after"] != nil, let task { .task(task) } else { nil }
        return source.map { TaskTrigger(source: $0, repeats: value["once"] == nil, until: soon("until")) }
    }
}

/// Invented pages whose steps outlive the process: one line in a file for each address loaded and each button pressed. It ends
/// the process before or after a press (`PIPPA_CHECK_KILL=press`, `pressed`). `/konto` wants a sign-in until the file `signed-in` is there.
final class FileBrowser: BrowserOperating, @unchecked Sendable {
    private let demo: DemoBrowserOperator, log: URL
    private let end = ProcessInfo.processInfo.environment["PIPPA_CHECK_KILL"]
    init(folder: URL) {
        log = folder.appendingPathComponent("browser.jsonl")
        demo = DemoBrowserOperator { url, id in
            let isOpen = FileManager.default.fileExists(atPath: folder.appendingPathComponent("signed-in").path)
            return BrowserSnapshot(snapshotId: id, url: url.absoluteString, title: "Konto", text: isOpen ? "Angemeldet" : "Bitte anmelden", refs: [BrowserElementRef(ref: "@e1", role: "button", name: "Senden")],
                                   loginDetected: url.path == "/konto" && !isOpen)
        }
    }
    private func note(_ line: String) {
        let handle = open(log.path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        (((try? JSONEncoder().encode(line)) ?? Data()) + Data("\n".utf8)).withUnsafeBytes { _ = write(handle, $0.baseAddress, $0.count) }
        fsync(handle); close(handle)
    }
    private func die(_ moment: String) { if end == moment { kill(getpid(), SIGKILL); sleep(60) } }
    func currentSnapshot() async -> BrowserSnapshot? { await demo.currentSnapshot() }
    func currentSnapshot(conversation: String?) async -> BrowserSnapshot? { await demo.currentSnapshot(conversation: conversation) }
    func perform(_ action: BrowserAction) async throws -> BrowserSnapshot? { try await perform(action, conversation: nil) }
    func perform(_ action: BrowserAction, conversation: String?) async throws -> BrowserSnapshot? {
        if case .open(let url) = action { note("open " + url.absoluteString) }
        guard case .click = action else { return try await demo.perform(action, conversation: conversation) }
        die("press"); note("press"); die("pressed")
        return try await demo.perform(action, conversation: conversation)
    }
}

/// An invented calendar that outlives the process, and ends it at a chosen moment (`PIPPA_CHECK_KILL`).
final class FileCalendar: HostWriting, @unchecked Sendable {
    let demo = DemoIntegrations(granted: true)
    private let file: URL, sent: URL
    private let end = ProcessInfo.processInfo.environment["PIPPA_CHECK_KILL"]
    private struct Line: Codable { var id: String; var title: String; var start: Date; var end: Date }

    init(file: URL, sent: URL) {
        self.file = file; self.sent = sent
        let lines = ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n").compactMap { try? JSONDecoder().decode(Line.self, from: Data($0.utf8)) }
        demo.calendarEvents = lines.map { CalendarEvent(id: $0.id, title: $0.title, start: $0.start, end: $0.end, allDay: false, calendar: "Privat") }
    }
    /// Nothing after this moment happens, also when the signal takes a while on a busy Mac.
    private func die(_ moment: String) { if end == moment { kill(getpid(), SIGKILL); sleep(60) } }
    private func append(_ data: Data, to file: URL) {
        let handle = open(file.path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        (data + Data("\n".utf8)).withUnsafeBytes { _ = write(handle, $0.baseAddress, $0.count) }
        fsync(handle); close(handle)
    }
    /// The card's words can change behind the person's back once (`PIPPA_CHECK_REWORD`): then the yes no longer fits.
    func wording(_ text: String) -> String { text + (ProcessInfo.processInfo.environment["PIPPA_CHECK_REWORD"] ?? "") }
    func send(_ text: String) {
        die("before")
        append((try? JSONEncoder().encode(text)) ?? Data(), to: sent)
        die("after")
    }
    func invite(_ title: String) {
        let start = Date(timeIntervalSince1970: 1_804_500_000), line = Line(id: UUID().uuidString, title: title, start: start, end: start + 3600)
        append((try? JSONEncoder().encode(line)) ?? Data(), to: file)
        demo.calendarEvents = (demo.calendarEvents ?? []) + [CalendarEvent(id: line.id, title: title, start: start, end: line.end, allDay: false, calendar: "Privat")]
    }
    func addEvent(_ event: NewCalendarEvent) async throws -> HostWrite {
        die("before")
        let made = try await demo.addEvent(event)
        append(try JSONEncoder().encode(Line(id: made.item.identifier, title: event.title, start: event.start, end: event.end)), to: file)
        die("after")
        return made
    }
    func readBack(_ item: CreatedItem) async -> CreatedItemReadBack {
        let found = await demo.readBack(item)
        if item.integration == .reminders, case .found(let title, _, _, _, let fingerprint) = found {
            return .found(title: title, start: nil, end: nil, container: "list", fingerprint: fingerprint)
        }
        // Right after the journal has the result, before the task has it.
        if end == "journaled" { Thread.detachNewThread { usleep(1500); kill(getpid(), SIGKILL) } }
        return found
    }
    func addReminder(_ reminder: NewReminder) async throws -> HostWrite { try await demo.addReminder(reminder) }
    func reminderTarget(for reminder: NewReminder) async throws -> NativeReminderTarget { NativeReminderTarget(identifier: "list", title: "List") }
    func addReminder(_ reminder: NewReminder, target: NativeReminderTarget, marker: URL) async throws -> HostWrite {
        HostWrite(item: try await demo.addReminder(reminder).item, container: target.title, containerMatched: true, containerIdentifier: target.identifier)
    }
}
#endif
