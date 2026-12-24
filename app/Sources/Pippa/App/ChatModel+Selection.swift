import AppKit
import PippaCore

/// What the person does with a passage they selected in an answer.
extension ChatModel {
    /// Quotes `passage` in the message field, under what is typed there already, and waits for the question about it.
    func askAbout(quote passage: String) {
        guard let quote = AnswerSelection.quote(passage) else { return }
        let typed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = (typed.isEmpty ? "" : typed + "\n\n") + quote + "\n\n"
        focusComposerAtEnd()
    }

    /// The keyboard goes to the message field, after its last word.
    func focusComposerAtEnd() {
        composerFocus += 1
        // A text field that gets the keyboard selects all it holds: the next letter would replace the quote.
        Task { @MainActor [draft] in
            for _ in 0..<20 {
                let fields = NSApp.windows.compactMap { $0.firstResponder as? NSTextView }.filter { $0.isEditable && $0.string == draft }
                if !fields.isEmpty { return fields.forEach { $0.setSelectedRange(NSRange(location: (draft as NSString).length, length: 0)) } }
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
    }

    /// Reads an answer aloud, or stops.
    func readAloud(_ message: ChatMessage) {
        if !ReadAloud.shared.toggle(message.id, text: message.text) {
            problem = T("This Mac has no voice for the language of this answer. You can add one in System Settings › Accessibility › Spoken Content.", table: "Answers")
        }
    }

    /// Adds `passage` to Reminders. The click is the person's word for it; the receipt under the answer offers Undo.
    func addReminder(_ passage: String, from message: UUID) {
        guard let id = currentID, let answer = conversations.first(where: { $0.id == id })?.messages.first(where: { $0.id == message }),
              let reminder = AnswerSelection.reminder(passage, checkedDates: answer.checkedDates ?? []) else { return }
        Task {
            let (receipt, tell) = await PippaMCPService.addReminder(reminder, conversation: id)
            // Nothing was added: why, over the message field. A receipt is for what is there, or may be.
            guard let receipt, receipt.outcome != "failed", receipt.outcome != "cancelled" else {
                if currentID == id { problem = tell ?? T("Pippa couldn’t add this reminder.", table: "Answers") }
                return
            }
            update(message, in: id) { $0.receipts.append(receipt) }
            save(id)
            if receipt.outcome == "done", offeredSteps?.message == message { offeredSteps?.steps.removeAll { $0.kind == .reminder } }
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
                .announcement: ReceiptRow.title(receipt), .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
        }
    }
}
