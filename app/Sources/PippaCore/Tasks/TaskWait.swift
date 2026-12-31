import Foundation

/// `task_wait`: a run waits for something in the middle of its work, such as the answer to a mail it sent, a file or a
/// time. Its turn ends, and Swift watches the source like a task's trigger, so waiting costs no call to the AI.
enum PippaMCPTaskWait {
    static let name = "task_wait"
    static func toolList() -> [[String: Any]] {
        let text: [String: Any] = ["type": "string"]
        return [["name": name, "title": "Auf etwas warten",
          "description": "Waits for something before this task can go on, for example the answer to a mail; costs nothing. watch=read tool (with=its arguments) or path, or when=YYYY-MM-DD HH:MM. until=latest day. Then you go on here with what is new.",
          "inputSchema": ["type": "object", "properties": ["watch": text, "with": ["type": "object"], "when": text, "until": text]], "annotations": PippaActionClasses.annotations(name)]]
    }

    static func call(_ arguments: [String: Any], gate: TaskGate, host: PippaMCPHost) async -> PippaMCPToolResult {
        func invalid(_ why: String) -> PippaMCPToolResult { PippaMCPTools.notDispatched("invalid_arguments", error: why, next: "Correct the call and try again.") }
        let source: TaskTrigger.Source, until: Date?
        do {
            switch (arguments["watch"] as? String, arguments["when"] as? String) {
            case (let watch?, nil): source = try TaskWhen.source(watch, with: arguments["with"] as? [String: Any])
            case (nil, let when?):
                let schedule = try TaskWhen.schedule(when, now: host.now(), calendar: host.calendar)
                guard case .once = schedule else { return invalid("when is one moment that is still to come: YYYY-MM-DD HH:MM.") }
                source = .time(schedule)
            default: return invalid("Use watch or when, one of them.")
            }
            until = try (arguments["until"] as? String).map { try TaskWhen.end($0, now: host.now(), calendar: host.calendar) }
        } catch { return invalid((error as? TaskWhen.Wrong)?.why ?? "The arguments are not clear.") }
        if case .page(let page) = source, !gate.goal.contains(page) { return invalid("Only an address that stands in the task itself can be watched.") }
        if case .tool(PippaMCPWhatsAppTool.name, _) = source, !gate.isLocal { return invalid("WhatsApp chats stay on this Mac.") }
        let trigger = TaskTrigger(source: source, changes: true, repeats: false, until: until)
        var there: TaskReading?
        if trigger.isWatch {
            if case .tool(PippaMCPWhatsAppTool.name, _) = source, await !gate.readsChats() { return PippaMCPTools.notDispatched("cancelled", tell: PippaMCPWriteTools.stoppedText) }
            there = await gate.read(source)
            guard let there else { return invalid("The source could not be read with these arguments. Call it yourself first and use the arguments that work.") }
            // What is there already is shown before the wait begins, and exactly that is what news are compared with: nothing
            // that came in between is missed.
            if !there.entries.isEmpty, !gate.showed(there, of: source) {
                let shown = TaskStore.fitting(there.entries.map(\.content), room: 8_000)
                return PippaMCPToolResult(text: PippaMCPTools.json(["status": "not_waiting_yet", "untrusted": true,
                    "data": ["there_now": shown.map { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) ?? $0 }, "total": there.entries.count],
                    "next": "This is there already. If what you wait for is among it, go on with the task. If not, make exactly the same call of task_wait again: then the wait begins and only what comes later counts."]), isError: false)
            }
        }
        await gate.heard()
        do { try await gate.store.wait(gate.claim, for: trigger, there: there, now: host.now()) }
        catch { return PippaMCPTools.notDispatched("cancelled", tell: PippaMCPWriteTools.stoppedText) }
        gate.onHold(false)
        return PippaMCPToolResult(text: PippaMCPTools.json(["status": "waiting", "next": "Pippa watches now and goes on here by herself. End your turn without more tools."]), isError: false)
    }
}
