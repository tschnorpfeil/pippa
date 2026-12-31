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

    /// Whether the result of a call may hold words of others. A task's result may quote a mail; its title may not.
    public static func readsOthers(_ tool: String, arguments: String) -> Bool {
        guard tool == PippaMCPTasks.name else { return !["ask", "remember", "compute", "calendar_add", "reminder_add", "save_document"].contains(tool) }
        let values = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? [String: Any]
        return values == nil || values?["action"] as? String == "list" && values?["id"] != nil
    }

    public init(store: TaskStore, ai: @escaping @Sendable () async -> TaskAI?, hasReadOthers: @escaping @Sendable (String?) async -> Bool,
                stop: @escaping @Sendable (UUID) async throws -> Void, delete: @escaping @Sendable (UUID) async throws -> Void,
                changed: @escaping @Sendable () -> Void) {
        self.store = store; self.ai = ai; self.hasReadOthers = hasReadOthers; self.stop = stop; self.delete = delete; self.changed = changed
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
          "description": "Work in the background, beside the chat. start: goal=all it needs to know, may_change unless it only reads. Others: id from list; list with id: result.",
          "inputSchema": ["type": "object", "properties": ["action": ["type": "string", "enum": ["start", "list", "stop", "delete"]], "id": text,
                                                           "title": text, "goal": text, "done_when": text, "may_change": ["type": "boolean"]], "required": ["action"]],
          "annotations": PippaActionClasses.annotations(name)]]
    }

    func call(_ arguments: [String: Any]) async -> PippaMCPToolResult {
        let unknown = arguments.keys.filter { !["action", "id", "title", "goal", "done_when", "may_change"].contains($0) }.sorted()
        guard unknown.isEmpty else { return invalid("Unknown arguments: \(unknown.joined(separator: ", ")).") }
        let others = await desk.hasReadOthers(context.turn?.writes.conversation)
        do {
            switch arguments["action"] as? String {
            case "start": return try await start(arguments, others: others)
            case "list": return try await list(arguments["id"] as? String)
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
            default: return invalid("action must be start, list, stop or delete.")
            }
        } catch { return PippaMCPTools.notDispatched("unavailable", error: "Pippa's task list could not be read or saved. Nothing changed.") }
    }

    private func start(_ arguments: [String: Any], others: Bool) async throws -> PippaMCPToolResult {
        guard let goal = (arguments["goal"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !goal.isEmpty else { return invalid("goal is required.") }
        guard let ai = await desk.ai() else {
            return PippaMCPTools.notDispatched("unavailable", error: "This AI has no Mac access, so it cannot work on a task by itself. The person can allow it in Settings, AI.")
        }
        let conversation = context.turn?.writes.conversation
        let task = PippaTask(title: (arguments["title"] as? String) ?? goal, goal: goal, doneWhen: arguments["done_when"] as? String,
                             mayChange: arguments["may_change"] as? Bool ?? false, ai: ai, conversation: conversation)
        if others {
            let rights = task.mayChange ? L("It may change what Pippa can undo. Sending always asks.", table: "MCP") : L("It only reads.", table: "MCP")
            let card = PippaMCPConfirmation(tool: Self.name, actionClass: .external, title: L("Start this task?", table: "MCP"), objects: [task.title, rights],
                                            content: [task.goal, task.doneWhen].compactMap { $0 }.joined(separator: "\n\n"),
                                            confirmLabel: L("Start", table: "MCP"), declineLabel: L("Don’t Start", table: "MCP"))
            if let refused = await PippaMCPTools(host: host).gate(Self.name, .external, card: card, context: context) { return refused }
        }
        let request = [context.turn?.id.uuidString ?? UUID().uuidString, TaskStep.canonical(arguments)].joined(separator: "|")
        let made = try await desk.store.add(task, request: TaskStep.digest(request))
        desk.changed()
        return done(["id": Self.short(made.task.id), "title": made.task.title, "may_change": made.task.mayChange],
                    next: "It runs in the background now, not in this answer. Say so in one sentence; do not do the work here as well.")
    }

    /// All tasks by title and state; one with `id` also with what it asks and what came of it, which may quote mails and pages.
    private func list(_ id: String?) async throws -> PippaMCPToolResult {
        let all = try await desk.store.overviews()
        if let id {
            guard let task = try await find(id), let run = all.first(where: { $0.id == task.id })?.latest else { return invalid("Unknown id. Use list without id first.") }
            var value: [String: Any] = ["id": Self.short(task.id), "title": task.title, "goal": task.goal, "state": run.state.rawValue]
            value["question"] = run.question.map { [$0.title, $0.message].filter { !$0.isEmpty }.joined(separator: "\n") }
            value["result"] = run.result.map { String($0.prefix(8000)) }
            return PippaMCPToolResult(text: PippaMCPTools.json(["data": value, "untrusted": true]), isError: false)
        }
        let tasks = all.prefix(20).map { ["id": Self.short($0.id), "title": $0.task.title, "state": $0.latest?.state.rawValue ?? ""] }
        return PippaMCPToolResult(text: PippaMCPTools.json(["data": ["tasks": tasks]]), isError: false)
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
