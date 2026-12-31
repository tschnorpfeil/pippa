import Foundation

/// What `tasks` needs from the app. `PippaMCPHost.tasks` is `nil` in a run and for a restricted online AI: neither may
/// set anything up.
public struct TaskDesk: Sendable {
    public var store: TaskStore
    /// The AI that answers this conversation, which the task keeps. `nil`: it may not work on its own.
    public var ai: @Sendable () async -> TaskAI?
    /// Something in this conversation was read from a mail, a file, a page or an app. Then a task needs a yes on a card
    /// that shows it: such text may cause a task, never word one by itself. Asked once per call of `tasks`.
    public var hasReadOthers: @Sendable (_ conversation: String?) async -> Bool
    /// What a task takes along from its conversation: whether that has read WhatsApp chats, and the saved facts left out of it.
    public var origin: @Sendable (_ conversation: String?) async -> (chats: Bool, without: [String]?)
    /// Through the engine, which also ends what is running.
    public var stop: @Sendable (_ task: UUID) async throws -> Void
    public var delete: @Sendable (_ task: UUID) async throws -> Void
    public var changed: @Sendable () -> Void
    /// The entries of a source now. `nil`: it cannot be read.
    public var read: @Sendable (_ source: TaskTrigger.Source) async -> TaskReading?

    /// Whether the result of a call may hold words of others. A task's result may quote a mail; its title may not.
    public static func readsOthers(_ tool: String, arguments: String) -> Bool {
        guard tool == PippaMCPTasks.name else { return !["ask", "remember", "compute", "calendar_add", "reminder_add", "save_document"].contains(tool) }
        let values = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? [String: Any]
        return values == nil || values?["action"] as? String == "list" && values?["id"] != nil
    }

    public init(store: TaskStore, ai: @escaping @Sendable () async -> TaskAI?, hasReadOthers: @escaping @Sendable (String?) async -> Bool,
                origin: @escaping @Sendable (String?) async -> (chats: Bool, without: [String]?) = { _ in (false, nil) },
                stop: @escaping @Sendable (UUID) async throws -> Void, delete: @escaping @Sendable (UUID) async throws -> Void,
                changed: @escaping @Sendable () -> Void,
                read: @escaping @Sendable (TaskTrigger.Source) async -> TaskReading?) {
        self.store = store; self.ai = ai; self.hasReadOthers = hasReadOthers; self.origin = origin; self.stop = stop; self.delete = delete; self.changed = changed; self.read = read
    }
}

/// `tasks`: Pippa sets up, lists, stops and deletes tasks from ordinary sentences. The page shows and changes the same records.
public struct PippaMCPTasks {
    public static let name = "tasks"
    let desk: TaskDesk
    let host: PippaMCPHost
    let context: PippaMCPRequestContext

    public static func toolList() -> [[String: Any]] {
        let text: [String: Any] = ["type": "string"]
        return [["name": name, "title": "Tasks",
          "description": "Background work. start: goal=all it needs (none: just news), may_change unless it only reads, sites=web hosts; when=daily 08:00 | mon,thu 18:00 | monthly 1 09:00 | every 60 | before 30 (min, appointments) | date time, or watch=read tool (with=args), path, https page, task id. list+id: result.",
          "inputSchema": ["type": "object", "properties": ["action": ["enum": ["start", "list", "change", "pause", "resume", "stop", "delete"]], "id": text,
                                                           "title": text, "goal": text, "sites": text, "may_change": ["type": "boolean"], "when": text, "watch": text, "with": ["type": "object"], "once": ["type": "boolean"], "until": text], "required": ["action"]],
          "annotations": PippaActionClasses.annotations(name)]]
    }

    func call(_ arguments: [String: Any]) async -> PippaMCPToolResult {
        let unknown = arguments.keys.filter { !["action", "id", "title", "goal", "done_when", "sites", "may_change", "when", "watch", "with", "once", "until"].contains($0) }.sorted()
        guard unknown.isEmpty else { return invalid("Unknown arguments: \(unknown.joined(separator: ", ")).") }
        let others = await desk.hasReadOthers(context.turn?.writes.conversation)
        do {
            switch arguments["action"] as? String {
            case "start": return try await start(arguments, others: others)
            case "list": return try await list(arguments["id"] as? String)
            case "change": return try await change(arguments, others: others)
            case let action? where action == "pause" || action == "resume":
                guard let task = try await find(arguments["id"] as? String), task.trigger != nil else { return invalid("Unknown id, or this task does not start by itself. Use list first.") }
                // Both are changes like any other: words of others need the person's yes.
                if others, let refused = action == "resume" ? await ask(L("Let this task start by itself again?", table: "MCP"), task, confirm: L("Resume", table: "MCP"))
                    : await ask(L("Pause this task?", table: "MCP"), task, confirm: L("Pause", table: "MCP")) { return refused }
                try await desk.store.pause(task.id, action == "pause")
                desk.changed()
                return done(["task": await title(task), "action": action], next: "Say in one short sentence that it is done.")
            case let action? where action == "stop" || action == "delete":
                guard let task = try await find(arguments["id"] as? String) else { return invalid("Unknown id. Use list first.") }
                // Deleting is final. Stopping is what the person said, unless others had a say in this conversation.
                if action == "delete" || others {
                    let stop = action == "stop"
                    let card = PippaMCPConfirmation(tool: Self.name, actionClass: .external,
                        title: stop ? L("Stop this task?", table: "MCP") : L("Delete this task and its result?", table: "MCP"), objects: [task.title], content: task.goal,
                        confirmLabel: stop ? L("Stop", table: "MCP") : L("Delete", table: "MCP"), declineLabel: L("Keep", table: "MCP"))
                    if let refused = await PippaMCPTools(host: host).gate(Self.name, .external, card: card, context: context) { return refused }
                }
                if action == "stop" { try await desk.stop(task.id) } else { try await desk.delete(task.id) }
                desk.changed()
                return done(["task": await title(task), "action": action], next: "Say in one short sentence that it is done.")
            default: return invalid("action must be start, list, change, pause, resume, stop or delete.")
            }
        } catch let wrong as TaskWhen.Wrong { return invalid(wrong.why)
        } catch TaskStoreError.invalidRequest { return invalid("This does not fit together, or its time is over. Nothing changed; name a coming time or a shorter goal.")
        } catch { return PippaMCPTools.notDispatched("unavailable", error: "Pippa's task list could not be read or saved. Nothing changed.") }
    }

    private func start(_ arguments: [String: Any], others: Bool) async throws -> PippaMCPToolResult {
        let goal = (arguments["goal"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines), conversation = context.turn?.writes.conversation
        let trigger = try await trigger(arguments, goal: goal), prepares: TaskPrepared? = goal.isEmpty && trigger?.isWatch == true ? .news : nil
        guard !goal.isEmpty || prepares != nil else { return invalid("goal is required.") }
        guard let ai = prepares == nil ? await desk.ai() : .thisMac else {
            return PippaMCPTools.notDispatched("unavailable", error: "This AI has no Mac access, so it cannot work on a task by itself. The person can allow it in Settings, AI.")
        }
        var task = PippaTask(title: (arguments["title"] as? String) ?? (goal.isEmpty ? trigger?.words ?? "" : goal), goal: goal, doneWhen: arguments["done_when"] as? String,
                             mayChange: arguments["may_change"] as? Bool ?? false, ai: ai, prepares: prepares, trigger: trigger, sites: try Self.sites(arguments), conversation: conversation)
        guard task.sites == nil || task.browses else { return invalid("Only a task that starts now and once can use the browser. Leave out sites, or leave out when and watch.") }
        let origin = await desk.origin(conversation)
        task.without = origin.without
        if origin.chats { task.chats = true }
        try await staysHere(task)
        // An address says something to whoever runs the page, so it is asked only after the yes that shows it.
        let page = trigger?.asksAPage == true, kind = trigger == nil ? L("Start this task?", table: "MCP") : L("Set up this task?", table: "MCP")
        let confirm = trigger == nil ? L("Start", table: "MCP") : L("Set Up", table: "MCP")
        if page, let refused = await ask(kind, task, confirm: confirm) { return refused }
        // The first reading is what is there now; only what comes later is new. It also shows at once whether the source can be read.
        var there: TaskReading?
        if let trigger, trigger.isWatch {
            there = await desk.read(trigger.source)
            guard there != nil else { return page ? Self.noPage : invalid("The source could not be read with these arguments. Call it yourself first and use the arguments that work.") }
        }
        // A change that keeps happening by itself needs one yes, whoever worded it.
        // The websites it may open are allowed on this card and nowhere else.
        if !page, others || task.sites != nil || trigger?.repeats == true && task.mayChange, let refused = await ask(kind, task, confirm: confirm) { return refused }
        guard !stopped else { return Self.stoppedAnswer }
        let request = [context.turn?.id.uuidString ?? UUID().uuidString, TaskStep.canonical(arguments)].joined(separator: "|")
        let made = try await desk.store.add(task, request: TaskStep.digest(request), there: there)
        desk.changed()
        if let trigger {
            var data: [String: Any] = ["id": Self.short(made.task.id), "title": made.task.title, "may_change": made.task.mayChange, "starts": trigger.words, "once": !trigger.repeats]
            data["already_there"] = there?.entries.count
            return done(data, next: "It is set up and starts by itself; what is there already does not count as new. Say in one or two sentences when it starts and what it then does.")
        }
        return done(["id": Self.short(made.task.id), "title": made.task.title, "may_change": made.task.mayChange],
                    next: "It runs in the background now, not in this answer. Say so in one sentence; do not do the work here as well.")
    }

    /// Only what is named changes. A run that has begun goes on as it was asked for.
    private func change(_ arguments: [String: Any], others: Bool) async throws -> PippaMCPToolResult {
        guard let old = try await find(arguments["id"] as? String) else { return invalid("Unknown id. Use list first.") }
        let trigger = try await trigger(arguments, goal: arguments["goal"] as? String ?? old.goal, from: old.trigger)
        var task = old
        if let title = arguments["title"] as? String { task.title = title }
        if let goal = arguments["goal"] as? String {
            task.goal = goal
            // What Pippa did without an AI becomes work for the one that answers here.
            if task.prepares != nil, task.prepares != .question {
                // Which AI works on a task is settled when it is made; an online one gets no task that never left the Mac.
                guard await desk.ai() == .thisMac else { return invalid("Pippa does this task without an AI. Start a new task with this goal, and delete this one if the person no longer wants it.") }
                task.prepares = nil
            }
        }
        if let doneWhen = arguments["done_when"] as? String { task.doneWhen = doneWhen }
        if let change = arguments["may_change"] as? Bool { task.mayChange = change }
        task.trigger = trigger
        guard task != old else { return invalid("Nothing to change: name what should be different.") }
        let origin = await desk.origin(context.turn?.writes.conversation)
        if origin.chats { task.chats = true }
        if let more = origin.without { task.without = Set(task.without ?? []).union(more).sorted() }
        try await staysHere(task)
        guard old.trigger != nil || trigger != nil else { return invalid("This task was started once. Start a new one instead.") }
        let page = trigger != old.trigger && trigger?.asksAPage == true
        if page, let refused = await ask(L("Change this task?", table: "MCP"), task, confirm: L("Change", table: "MCP")) { return refused }
        var there: TaskReading?
        if let trigger, trigger != old.trigger, trigger.isWatch {
            there = await desk.read(trigger.source)
            guard there != nil else { return page ? Self.noPage : invalid("The source could not be read with these arguments. Nothing changed.") }
        }
        if !page, others || trigger?.repeats == true && task.mayChange,
           let refused = await ask(L("Change this task?", table: "MCP"), task, confirm: L("Change", table: "MCP")) { return refused }
        guard !stopped else { return Self.stoppedAnswer }
        let new = task
        let made = try await desk.store.change(old.id, there: there) {
            $0.title = new.title; $0.goal = new.goal; $0.doneWhen = new.doneWhen; $0.mayChange = new.mayChange; $0.trigger = new.trigger; $0.prepares = new.prepares; $0.chats = new.chats; $0.without = new.without
        }
        desk.changed()
        var data: [String: Any] = ["id": Self.short(made.id), "title": await title(made), "may_change": made.mayChange]
        data["starts"] = made.trigger?.words
        return done(data, next: "Say in one short sentence what is different now.")
    }

    /// The person pressed Stop while a source was read or a card stood open.
    private var stopped: Bool { context.writes.snapshot.cancelled }
    private static let stoppedAnswer = PippaMCPTools.notDispatched("cancelled", tell: PippaMCPWriteTools.stoppedText)
    private static let noPage = PippaMCPTools.notDispatched("unavailable", error: "This page could not be read, or it shows nothing without a browser. Nothing was set up or changed.",
                                                            next: "Tell the person so. Do not try again in this answer.")

    /// Chats never go to an online AI, not as news and not in what the AI on this Mac wrote about them.
    private func staysHere(_ task: PippaTask) async throws {
        if task.chats == true, task.isOnline || task.prepares == .question {
            throw TaskWhen.Wrong(why: "This conversation has read WhatsApp chats, which stay on this Mac, and this task may go to an online AI. The person can ask for it in a new conversation.")
        }
        guard task.isOnline else { return }
        if task.readsChats { throw TaskWhen.Wrong(why: "WhatsApp chats stay on this Mac, so an online AI cannot work on them. Without goal Pippa herself says what is new there.") }
        if case .task(let id)? = task.trigger?.source, try await desk.store.task(id).resultStaysHere {
            throw TaskWhen.Wrong(why: "The AI on this Mac works on that task, and its result stays on this Mac. An online AI cannot go on with it.")
        }
    }

    /// The whole task on a card: its name, what starts it, what it may do, and its goal.
    private func ask(_ title: String, _ task: PippaTask, confirm: String) async -> PippaMCPToolResult? {
        let rights = task.mayChange ? L("It may change what Pippa can undo. Sending always asks.", table: "MCP") : L("It only reads.", table: "MCP")
        let sites = task.sites.map { L("It may open these websites: %@. Clicks, forms and every other website ask.", table: "MCP", $0.joined(separator: ", ")) }
        let card = PippaMCPConfirmation(tool: Self.name, actionClass: .external, title: title, objects: [task.title, task.trigger?.words, task.trigger?.address, sites, rights].compactMap { $0 },
                                        content: [task.goal, task.doneWhen].compactMap { $0 }.joined(separator: "\n\n"),
                                        confirmLabel: confirm, declineLabel: L("Not Now", table: "MCP"))
        return await PippaMCPTools(host: host).gate(Self.name, .external, card: card, context: context)
    }

    static let maxSites = 6
    /// Exact hosts, as the card then shows them. An address stands for its host; nothing stands for more than one.
    static func sites(_ arguments: [String: Any]) throws -> [String]? {
        guard let raw = arguments["sites"] else { return nil }
        let list = (raw as? String)?.split { $0 == "," || $0.isWhitespace }.map(String.init) ?? raw as? [String]
        guard let list, list.count <= maxSites else { throw TaskWhen.Wrong(why: "sites names at most \(maxSites) hosts, such as www.example.org, shop.example.org.") }
        let hosts = try list.map { text -> String in
            let text = text.trimmingCharacters(in: .whitespaces)
            guard !text.contains("*"), let url = URL(string: text.contains("://") ? text : "https://" + text), PippaMCPBrowserTool.isAllowedURL(url),
                  let host = PippaMCPBrowserTool.normalizedHost(url) else { throw TaskWhen.Wrong(why: "sites needs exact public hosts, such as www.example.org.") }
            return host
        }
        return hosts.isEmpty ? nil : Array(Set(hosts)).sorted()
    }

    private func trigger(_ arguments: [String: Any], goal: String, from old: TaskTrigger? = nil) async throws -> TaskTrigger? {
        let when = arguments["when"] as? String, watch = arguments["watch"] as? String
        guard when == nil || watch == nil else { throw TaskWhen.Wrong(why: "Use when or watch, not both.") }
        var source = old?.source
        if let when, let minutes = TaskWhen.before(when) { source = .before(minutes: minutes)
        } else if let when { source = .time(try TaskWhen.schedule(when, now: host.now(), calendar: host.calendar)) }
        if let watch {
            if let task = try await find(watch) { source = .task(task.id) } else { source = try TaskWhen.source(watch, with: arguments["with"] as? [String: Any]) }
        } else if let with = arguments["with"] as? [String: Any], case .tool(let tool, _)? = source { source = .tool(tool, arguments: TaskStep.canonical(with)) }
        guard let source else {
            guard arguments["until"] == nil else { throw TaskWhen.Wrong(why: "until needs when or watch.") }
            return nil
        }
        var until = old?.until
        if let text = arguments["until"] as? String { until = try TaskWhen.end(text, now: host.now(), calendar: host.calendar) }
        // Also what says something else than before, marked as such; only a folder that Pippa merely tells about is about new files.
        var changes = true, folder: ObjCBool = false
        if case .path(let path) = source, goal.isEmpty, FileManager.default.fileExists(atPath: path, isDirectory: &folder) { changes = !folder.boolValue }
        return TaskTrigger(source: source, changes: changes, repeats: (arguments["once"] as? Bool).map { !$0 } ?? old?.repeats ?? true, until: until)
    }

    /// All tasks by title and state; one with `id` also with what it asks and what came of it, which may quote mails and pages.
    private func list(_ id: String?) async throws -> PippaMCPToolResult {
        let known = try await desk.store.overviews(), all = await visible(known)
        if let id {
            guard let task = try await find(id), let overview = all.first(where: { $0.id == task.id }) else { return invalid("Unknown id. Use list without id first.") }
            var value: [String: Any] = ["id": Self.short(task.id), "title": task.title, "goal": task.goal, "state": Self.state(overview)]
            let run = overview.latest
            guard await desk.ai() == .thisMac || !task.resultStaysHere else {
                value["result"] = "Made by the AI on this Mac, so it stays there. The person sees it in For You, Tasks."
                return PippaMCPToolResult(text: PippaMCPTools.json(["data": value]), isError: false)
            }
            value["question"] = run?.question.map { host.vault.cleanRecord([$0.title, $0.message].filter { !$0.isEmpty }.joined(separator: "\n")) }
            value["starts"] = task.trigger?.words
            value["result"] = run?.result.map { String($0.prefix(8000)) }
            var answer: [String: Any] = ["data": value, "untrusted": true]
            if task.chats == true || run?.chats == true {
                guard await host.readsChats(context.turn?.writes.conversation) else { return Self.stoppedAnswer }
                answer["rests_on_chats"] = true
            }
            return PippaMCPToolResult(text: PippaMCPTools.json(answer), isError: false)
        }
        var tasks: [[String: String]] = []
        for item in all.prefix(20) { tasks.append(["id": Self.short(item.id), "title": await title(item.task), "state": Self.state(item)]) }
        var answer: [String: Any] = ["data": ["tasks": tasks]]
        if all.count < known.count { answer["next"] = "\(known.count - all.count) more rest on WhatsApp chats, which stay on this Mac. The person sees them in For You, Tasks." }
        return PippaMCPToolResult(text: PippaMCPTools.json(answer), isError: false)
    }

    /// A title that may hold something from a chat is said only where chats were read already. So looking at the list or
    /// stopping a task leaves an ordinary conversation what it was.
    private func title(_ task: PippaTask) async -> String {
        guard task.chats == true, await !desk.origin(context.turn?.writes.conversation).chats else { return task.title }
        return "(from a conversation with WhatsApp chats; list with id shows it)"
    }

    /// An online AI does not see a task that holds something from WhatsApp chats, not even its title.
    private func visible(_ all: [TaskOverview]) async -> [TaskOverview] {
        guard await desk.ai() != .thisMac else { return all }
        return all.filter { !$0.task.restsOnChats && !$0.runs.contains { $0.chats == true } }
    }

    private static func state(_ task: TaskOverview) -> String {
        if let run = task.latest, !run.state.isFinal { return run.state.rawValue }
        return task.watch.map { $0.paused ? "paused" : "waits_for_trigger" } ?? task.latest?.state.rawValue ?? ""
    }
    private func find(_ id: String?) async throws -> PippaTask? {
        guard let id = id?.lowercased(), id.count >= 4 else { return nil }
        let matches = await visible(try await desk.store.overviews()).map(\.task).filter { $0.id.uuidString.lowercased().hasPrefix(id) }
        return matches.count == 1 ? matches[0] : nil
    }
    static func short(_ id: UUID) -> String { String(id.uuidString.lowercased().prefix(8)) }
    private func done(_ data: [String: Any], next: String) -> PippaMCPToolResult {
        PippaMCPToolResult(text: PippaMCPTools.json(["done": true, "data": data, "next": next]), isError: false)
    }
    private func invalid(_ why: String) -> PippaMCPToolResult { PippaMCPTools.notDispatched("invalid_arguments", error: why, next: "Correct the call and try again.") }
}
