import Foundation

extension TaskStore {
    /// These tools write a row in the run journal before they touch anything (`PippaMCPRunRow.dispatch`), so a missing
    /// row proves that nothing happened.
    static let journaled: Set<String> = ["calendar_add", "calendar_update", "reminder_add", "reminder_update", "mail_draft", "mail_move",
                                         "mail_send", "save_document", "prepare_files"]

    /// After an interruption: what the run journal knows about the calls whose end nobody saw. What stays unclear is Pi's to
    /// look up, and the person's to decide before it is made again (`TaskGate.perform`).
    public func settle(_ run: UUID, with journal: Executor, now: Date = Date()) async throws {
        let open = try steps(run).filter { $0.state == .unclear && Self.journaled.contains($0.tool) }
        guard !open.isEmpty else { return }
        let rows = try await journal.runActions(run: run)
        for step in open where now.timeIntervalSince(step.started) < Double(Executor.runRetentionDays - 1) * 86_400 {
            let own = rows.filter { $0.tool == step.tool && $0.state != .planned && $0.created >= step.started.addingTimeInterval(-1) }
            if own.isEmpty { try settleStep(run, key: step.key, happened: false); continue }
            // More than one open call of a tool: its rows do not say whose they are.
            guard open.filter({ $0.tool == step.tool }).count == 1, own.allSatisfy({ $0.state == .done }) else { continue }
            // A move cut off between two batches has more to do; a mail that is moved already is not moved again.
            if step.tool == "mail_move" { try settleStep(run, key: step.key, happened: false); continue }
            try settleStep(run, key: step.key, happened: true,
                           result: PippaMCPTools.json(["done": true, "status": "done", "made": own.map(\.label)]))
        }
    }
}
