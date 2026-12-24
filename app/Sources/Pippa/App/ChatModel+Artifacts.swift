import Foundation
import PippaCore

/// What the person does with an answer: ticks its checklists, corrects its drafts, hands items to Reminders.
extension ChatModel {
    /// The conversation this finished answer is in. An answer still being written is not worked with: its text and
    /// receipts are replaced when it ends.
    private func conversation(ofFinished message: UUID) -> String? {
        guard let conversation = conversations.first(where: { $0.messages.contains { $0.id == message } }),
              !(isAnswering && answeringID == conversation.id && conversation.messages.last?.id == message) else { return nil }
        return conversation.id
    }

    private func message(_ message: UUID, in id: String) -> ChatMessage? {
        conversations.first { $0.id == id }?.messages.first { $0.id == message }
    }

    /// Ticks or clears one box. The tick goes into the answer's own text, so Copy, a restart and an export have it.
    func tick(_ index: Int, done: Bool, in message: UUID) {
        guard let id = conversation(ofFinished: message) else { return }
        update(message, in: id) { if let text = MarkdownBlock.tick(index, done: done, in: $0.text) { $0.text = text } }
        save(id)
    }

    /// Keeps what the person made of a draft; one back in its first wording has no edit.
    func edit(_ edit: DraftEdit, in message: UUID) {
        guard let id = conversation(ofFinished: message) else { return }
        update(message, in: id) { message in
            var drafts = (message.drafts ?? []).filter { $0.block != edit.block }
            if edit.isChanged { drafts.append(edit) }
            message.drafts = drafts.isEmpty ? nil : drafts
        }
        save(id)
    }

    /// Beside the Undo buttons (`undoing`): this answer's items are on their way to Reminders.
    static func remindersKey(_ message: UUID) -> String { undoKey(message, -2) }

    /// The open items of a checklist become reminders, one after the other, by the writer Pi's own tool uses: each has
    /// its receipt and Undo under the answer. Only on the person's click. Items already there are left out.
    func addReminders(_ items: [String], from message: UUID) {
        let key = Self.remindersKey(message)
        guard let id = conversation(ofFinished: message), let before = self.message(message, in: id), !undoing.contains(key) else { return }
        let titles = Checklist.remaining(items, receipts: before.receipts)
        guard !titles.isEmpty else { return }
        // The answer's own run: Undo for the whole answer takes these back too.
        let run = before.run?.run ?? UUID()
        undoing.insert(key)
        Task {
            for title in titles {
                // Deleted or asked again meanwhile: nothing more is added for an answer that is gone.
                guard self.message(message, in: id) != nil, let receipt = await PippaMCPService.addReminder(title, run: run, conversation: id) else { break }
                update(message, in: id) { message in
                    if message.run == nil { message.run = RunSummary(run: run) }
                    // A second try takes the place of the first one that failed.
                    if let failed = message.receipts.firstIndex(where: { $0.action == receipt.action && $0.outcome == "failed" && $0.name == receipt.name }) {
                        message.receipts[failed] = receipt
                    } else {
                        message.receipts.append(receipt)
                    }
                }
                save(id)
                // What stopped this one (no permission, no list) stops the next as well.
                if receipt.outcome != "done" { break }
            }
            if let summary = await PippaMCPService.runSummary(run) { update(message, in: id) { $0.run = summary } }
            undoing.remove(key)
            save(id)
        }
    }
}
