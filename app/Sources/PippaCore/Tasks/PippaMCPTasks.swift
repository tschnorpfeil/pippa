import Foundation

/// What `tasks` needs from the app. `PippaMCPHost.tasks` is `nil` in a run and for a restricted online AI: neither may
/// set anything up.
public struct TaskDesk: Sendable {
    public var store: TaskStore
    /// The AI that answers this conversation, which the task keeps. `nil`: it may not work on its own.
    public var ai: @Sendable () async -> TaskAI?
    /// Something in this conversation was read from a mail, a file, a page or an app. Then a task needs a yes on a card
    /// that shows it: such text may cause a task, never word one by itself.
    public var hasReadOthers: @Sendable (_ conversation: String?) async -> Bool
    /// Through the engine, which also ends what is running.
    public var stop: @Sendable (_ task: UUID) async throws -> Void
    public var delete: @Sendable (_ task: UUID) async throws -> Void
    public var changed: @Sendable () -> Void

    /// Tools whose results hold no words of others.
    public static let ownTools: Set<String> = ["ask", "remember", "compute", "calendar_add", "reminder_add", "save_document", PippaMCPTasks.name]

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
          "description": "Work in the background, while the person does something else. start: goal=all it needs to know, may_change if it needs changes. Others: id from list.",
          "inputSchema": ["type": "object", "properties": ["action": ["type": "string", "enum": ["start", "list", "stop", "delete"]], "id": text,
                                                           "title": text, "goal": text, "done_when": text, "may_change": ["type": "boolean"]], "required": ["action"]],
          "annotations": PippaActionClasses.annotations(name)]]
    }

    func call(_ arguments: [String: Any]) async -> PippaMCPToolResult {
        let unknown = arguments.keys.filter { !["action", "id", "title", "goal", "done_when", "may_change"].contains($0) }.sorted()
        guard unknown.isEmpty else { return invalid("Unknown arguments: \(unknown.joined(separator: ", ")).") }
        do {
            switch arguments["action"] as? String {
            case "start": return try await start(arguments)
            case "list": return try await list()
            case let action? where action == "stop" || action == "delete":
                guard let task = try await find(arguments["id"] as? String) else { return invalid("Unknown id. Use list first.") }
                if action == "stop" { try await desk.stop(task.id) } else { try await desk.delete(task.id) }
                desk.changed()
                return done(["task": task.title, "action": action], next: "Say in one short sentence that it is done.")
            default: return invalid("action must be start, list, stop or delete.")
            }
        } catch { return PippaMCPTools.notDispatched("unavailable", error: "Pippa's task list could not be read or saved. Nothing changed.") }
    }

    private func start(_ arguments: [String: Any]) async throws -> PippaMCPToolResult {
        guard let goal = (arguments["goal"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !goal.isEmpty else { return invalid("goal is required.") }
        guard let ai = await desk.ai() else {
            return PippaMCPTools.notDispatched("unavailable", error: "This AI has no Mac access, so it cannot work on a task by itself. The person can allow it in Settings, AI.")
        }
        let conversation = context.turn?.writes.conversation
        let task = PippaTask(title: (arguments["title"] as? String) ?? goal, goal: goal, doneWhen: arguments["done_when"] as? String,
                             mayChange: arguments["may_change"] as? Bool ?? false, ai: ai, conversation: conversation)
        if await desk.hasReadOthers(conversation) {
            let rights = task.mayChange ? L("It may change what Pippa can undo. Sending always asks.", table: "MCP") : L("It only reads.", table: "MCP")
            let card = PippaMCPConfirmation(tool: Self.name, actionClass: .external, title: L("Start this task?", table: "MCP"), objects: [rights],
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

    private func list() async throws -> PippaMCPToolResult {
        let tasks = try await desk.store.overviews().prefix(20).map { overview -> [String: Any] in
            var value: [String: Any] = ["id": Self.short(overview.id), "title": overview.task.title]
            guard let run = overview.latest else { return value }
            value["state"] = run.state.rawValue
            value["question"] = run.question?.title
            value["result"] = run.result.map { String($0.prefix(400)) }
            return value
        }
        // Results may quote mails and pages.
        return PippaMCPToolResult(text: PippaMCPTools.json(["data": ["tasks": Array(tasks)], "untrusted": true]), isError: false)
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
