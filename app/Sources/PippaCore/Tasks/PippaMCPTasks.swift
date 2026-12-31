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
                stop: @escaping @Sendable (UUID) async throws -> Void, delete: @escaping @Sendable (UUID) async throws -> Void,
                changed: @escaping @Sendable () -> Void,
                read: @escaping @Sendable (TaskTrigger.Source) async -> TaskReading?) {
        self.store = store; self.ai = ai; self.hasReadOthers = hasReadOthers; self.stop = stop; self.delete = delete; self.changed = changed; self.read = read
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
          "description": "Background work, now or later. start: goal=everything it needs (none: tell news only), may_change unless only reading; when=daily 08:00 | mon,thu 18:00 | monthly 1 09:00 | every 60 | date time | before 30 (appointments), or watch=read tool (with=arguments), path or task id. list+id: result.",
          "inputSchema": ["type": "object", "properties": ["action": ["enum": ["start", "list", "change", "pause", "resume", "stop", "delete"]], "id": text,
                                                           "title": text, "goal": text, "may_change": ["type": "boolean"], "when": text, "watch": text, "with": ["type": "object"], "changes": ["type": "boolean"], "once": ["type": "boolean"], "until": text], "required": ["action"]],
          "annotations": PippaActionClasses.annotations(name)]]
    }

    func call(_ arguments: [String: Any]) async -> PippaMCPToolResult {
        let unknown = arguments.keys.filter { !["action", "id", "title", "goal", "done_when", "may_change", "when", "watch", "with", "changes", "once", "until"].contains($0) }.sorted()
        guard unknown.isEmpty else { return invalid("Unknown arguments: \(unknown.joined(separator: ", ")).") }
        let others = await desk.hasReadOthers(context.turn?.writes.conversation)
        do {
            switch arguments["action"] as? String {
            case "start": return try await start(arguments, others: others)
            case "list": return try await list(arguments["id"] as? String)
            case "change": return try await change(arguments, others: others)
            case let action? where action == "pause" || action == "resume":
                guard let task = try await find(arguments["id"] as? String), task.trigger != nil else { return invalid("Unknown id, or this task does not start by itself. Use list first.") }
                // Going on again is a change like any other: words of others need the person's yes.
                if action == "resume", others, let refused = await ask(L("Let this task start by itself again?", table: "MCP"), task, confirm: L("Resume", table: "MCP")) { return refused }
                try await desk.store.pause(task.id, action == "pause")
                desk.changed()
                return done(["task": task.title, "action": action], next: "Say in one short sentence that it is done.")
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
                return done(["task": task.title, "action": action], next: "Say in one short sentence that it is done.")
            default: return invalid("action must be start, list, change, pause, resume, stop or delete.")
            }
        } catch let wrong as TaskWhen.Wrong { return invalid(wrong.why)
        } catch { return PippaMCPTools.notDispatched("unavailable", error: "Pippa's task list could not be read or saved. Nothing changed.") }
    }

    private func start(_ arguments: [String: Any], others: Bool) async throws -> PippaMCPToolResult {
        let goal = (arguments["goal"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines), conversation = context.turn?.writes.conversation
        let trigger = try await trigger(arguments), prepares: TaskPrepared? = goal.isEmpty && trigger?.isWatch == true ? .news : nil
        guard !goal.isEmpty || prepares != nil else { return invalid("goal is required.") }
        guard let ai = prepares == nil ? await desk.ai() : .thisMac else {
            return PippaMCPTools.notDispatched("unavailable", error: "This AI has no Mac access, so it cannot work on a task by itself. The person can allow it in Settings, AI.")
        }
        let task = PippaTask(title: (arguments["title"] as? String) ?? (goal.isEmpty ? trigger?.words ?? "" : goal), goal: goal, doneWhen: arguments["done_when"] as? String,
                             mayChange: arguments["may_change"] as? Bool ?? false, ai: ai, prepares: prepares, trigger: trigger, conversation: conversation)
        guard !Self.sharesChats(task) else { return invalid(Self.chatsStay) }
        // The first reading is what is there now; only what comes later is new. It also shows at once whether the source can be read.
        var there: TaskReading?
        if let trigger, trigger.isWatch {
            there = await desk.read(trigger.source)
            guard there != nil else { return invalid("The source could not be read with these arguments. Call it yourself first and use the arguments that work.") }
        }
        // A change that keeps happening by itself needs one yes, whoever worded it.
        if others || trigger?.repeats == true && task.mayChange,
           let refused = await ask(trigger == nil ? L("Start this task?", table: "MCP") : L("Set up this task?", table: "MCP"), task, confirm: trigger == nil ? L("Start", table: "MCP") : L("Set Up", table: "MCP")) { return refused }
        let request = [context.turn?.id.uuidString ?? UUID().uuidString, TaskStep.canonical(arguments)].joined(separator: "|")
        let made = try await desk.store.add(task, request: TaskStep.digest(request))
        if let there { try await desk.store.observe(made.task.id, there) }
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
        let trigger = try await trigger(arguments, from: old.trigger)
        var task = old
        if let title = arguments["title"] as? String { task.title = title }
        if let goal = arguments["goal"] as? String {
            task.goal = goal
            // What Pippa did without an AI becomes work for the one that answers here.
            if task.prepares != nil, task.prepares != .question {
                guard let ai = await desk.ai() else { return invalid("This AI has no Mac access, so it cannot work on a task by itself.") }
                task.prepares = nil; task.ai = ai
            }
        }
        if let doneWhen = arguments["done_when"] as? String { task.doneWhen = doneWhen }
        if let change = arguments["may_change"] as? Bool { task.mayChange = change }
        task.trigger = trigger
        guard task != old else { return invalid("Nothing to change: name what should be different.") }
        guard !Self.sharesChats(task) else { return invalid(Self.chatsStay) }
        guard old.trigger != nil || trigger != nil else { return invalid("This task was started once. Start a new one instead.") }
        var there: TaskReading?
        if let trigger, trigger != old.trigger, trigger.isWatch {
            there = await desk.read(trigger.source)
            guard there != nil else { return invalid("The source could not be read with these arguments. Nothing changed.") }
        }
        if others || trigger?.repeats == true && task.mayChange,
           let refused = await ask(L("Change this task?", table: "MCP"), task, confirm: L("Change", table: "MCP")) { return refused }
        let new = task
        let made = try await desk.store.change(old.id) { $0.title = new.title; $0.goal = new.goal; $0.doneWhen = new.doneWhen; $0.mayChange = new.mayChange; $0.trigger = new.trigger }
        if let there { try await desk.store.observe(old.id, there) }
        desk.changed()
        var data: [String: Any] = ["id": Self.short(made.id), "title": made.title, "may_change": made.mayChange]
        data["starts"] = made.trigger?.words
        return done(data, next: "Say in one short sentence what is different now.")
    }

    /// Chats never go to an online AI, not as news either.
    private static func sharesChats(_ task: PippaTask) -> Bool {
        guard case .tool(PippaMCPWhatsAppTool.name, _)? = task.trigger?.source else { return false }
        return task.prepares == nil && task.ai != .thisMac
    }
    private static let chatsStay = "WhatsApp chats stay on this Mac, so an online AI cannot work on them. Without goal Pippa herself says what is new there."

    /// The whole task on a card: its name, what starts it, what it may do, and its goal.
    private func ask(_ title: String, _ task: PippaTask, confirm: String) async -> PippaMCPToolResult? {
        let rights = task.mayChange ? L("It may change what Pippa can undo. Sending always asks.", table: "MCP") : L("It only reads.", table: "MCP")
        let card = PippaMCPConfirmation(tool: Self.name, actionClass: .external, title: title, objects: [task.title, task.trigger?.words, rights].compactMap { $0 },
                                        content: [task.goal, task.doneWhen].compactMap { $0 }.joined(separator: "\n\n"),
                                        confirmLabel: confirm, declineLabel: L("Not Now", table: "MCP"))
        return await PippaMCPTools(host: host).gate(Self.name, .external, card: card, context: context)
    }

    private func trigger(_ arguments: [String: Any], from old: TaskTrigger? = nil) async throws -> TaskTrigger? {
        let when = arguments["when"] as? String, watch = arguments["watch"] as? String
        guard when == nil || watch == nil else { throw TaskWhen.Wrong(why: "Use when or watch, not both.") }
        var source = old?.source
        if let when, let minutes = TaskWhen.before(when) { source = .before(minutes: minutes)
        } else if let when { source = .time(try TaskWhen.schedule(when, calendar: host.calendar)) }
        if let watch {
            if watch.hasPrefix("/") || watch.hasPrefix("~") {
                source = .path((watch as NSString).expandingTildeInPath)
            } else if let task = try await find(watch) { source = .task(task.id)
            } else {
                let tool = watch.replacingOccurrences(of: "mcp__pippa__", with: "")
                // What is on the screen or asked of Pippa herself is no source.
                guard PippaActionClasses.of(tool) == .read, PippaMCPTools.toolNames.contains(tool) || tool == PippaMCPWhatsAppTool.name, !["front_read", "compute"].contains(tool) else {
                    throw TaskWhen.Wrong(why: "watch is a tool that only reads, such as mail_search or calendar_read, a path, or a task id.")
                }
                source = .tool(tool, arguments: TaskStep.canonical(arguments["with"] as? [String: Any] ?? [:]))
            }
        } else if let with = arguments["with"] as? [String: Any], case .tool(let tool, _)? = source { source = .tool(tool, arguments: TaskStep.canonical(with)) }
        guard let source else {
            guard arguments["until"] == nil else { throw TaskWhen.Wrong(why: "until needs when or watch.") }
            return nil
        }
        var until = old?.until
        if let text = arguments["until"] as? String { until = try TaskWhen.end(text, now: host.now(), calendar: host.calendar) }
        var changes = arguments["changes"] as? Bool ?? old?.changes ?? false
        // One file has no new entries, only another content.
        if case .path(let path) = source { var folder: ObjCBool = false; if FileManager.default.fileExists(atPath: path, isDirectory: &folder), !folder.boolValue { changes = true } }
        return TaskTrigger(source: source, changes: changes, repeats: (arguments["once"] as? Bool).map { !$0 } ?? old?.repeats ?? true, until: until)
    }

    /// All tasks by title and state; one with `id` also with what it asks and what came of it, which may quote mails and pages.
    private func list(_ id: String?) async throws -> PippaMCPToolResult {
        let all = try await desk.store.overviews()
        if let id {
            guard let task = try await find(id), let overview = all.first(where: { $0.id == task.id }) else { return invalid("Unknown id. Use list without id first.") }
            var value: [String: Any] = ["id": Self.short(task.id), "title": task.title, "goal": task.goal, "state": Self.state(overview)]
            let run = overview.latest
            value["question"] = run?.question.map { [$0.title, $0.message].filter { !$0.isEmpty }.joined(separator: "\n") }
            value["starts"] = task.trigger?.words
            value["result"] = run?.result.map { String($0.prefix(8000)) }
            return PippaMCPToolResult(text: PippaMCPTools.json(["data": value, "untrusted": true]), isError: false)
        }
        let tasks = all.prefix(20).map { ["id": Self.short($0.id), "title": $0.task.title, "state": Self.state($0)] }
        return PippaMCPToolResult(text: PippaMCPTools.json(["data": ["tasks": tasks]]), isError: false)
    }

    private static func state(_ task: TaskOverview) -> String {
        if let run = task.latest, !run.state.isFinal { return run.state.rawValue }
        return task.watch.map { $0.paused ? "paused" : "waits_for_trigger" } ?? task.latest?.state.rawValue ?? ""
    }
    private func find(_ id: String?) async throws -> PippaTask? {
        guard let id = id?.lowercased(), id.count >= 4 else { return nil }
        let matches = try await desk.store.overviews().map(\.task).filter { $0.id.uuidString.lowercased().hasPrefix(id) }
        return matches.count == 1 ? matches[0] : nil
    }
    static func short(_ id: UUID) -> String { String(id.uuidString.lowercased().prefix(8)) }
    private func done(_ data: [String: Any], next: String) -> PippaMCPToolResult {
        PippaMCPToolResult(text: PippaMCPTools.json(["done": true, "data": data, "next": next]), isError: false)
    }
    private func invalid(_ why: String) -> PippaMCPToolResult { PippaMCPTools.notDispatched("invalid_arguments", error: why, next: "Correct the call and try again.") }
}
