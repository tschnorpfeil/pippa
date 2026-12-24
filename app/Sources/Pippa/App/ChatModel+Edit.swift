import Foundation
import PiRPC
import PippaCore

/// Editing an earlier question. It says what will be replaced. Sent, the old question and all below it leave the window,
/// but on disk they stay, in the conversation and in Pi's sessions, until the new answer has begun.
extension ChatModel {
    /// What an edited question took the place of, until its answer begins (`replaced`).
    struct Replaced {
        var conversation: String
        /// The new question.
        var question: UUID
        var messages: [ChatMessage]
        var index: Int
        var retriedSources: [SharingSource]?
        /// What had stood in the message field before the edit, and is there again.
        var before: ShareComposer?
        /// The conversation with the old turn in its place again.
        func undone(_ conversation: Conversation) -> Conversation {
            var conversation = conversation
            conversation.messages = conversation.messages.prefix(index) + messages
            conversation.retriedSources = retriedSources
            return conversation
        }
    }

    /// What sending the message field would replace in the conversation shown.
    struct EditScope: Equatable {
        var index: Int
        var answers: Int
        /// Something below was changed on the Mac: it stays, but its Undo goes with the answer.
        var keepsChanges: Bool
    }

    var editScope: EditScope? {
        guard let editing, let messages = current?.messages, let index = messages.firstIndex(where: { $0.id == editing }) else { return nil }
        let below = messages[index...].filter { $0.role == .assistant }
        return EditScope(index: index, answers: below.count, keepsChanges: below.contains { answer in
            answer.receipts.contains { $0.outcome == "done" && $0.undo != "removed" } || (answer.run?.undoable ?? 0) > 0
        })
    }

    /// The person picks up their question again: its words, files and chips go into the message field. Text selected in
    /// another app comes back as a passage; what it is stays known (`selection(quoted:)`). What they had typed there comes
    /// back afterwards.
    func edit(_ message: ChatMessage) {
        guard !isAnswering, message.role == .user, let id = currentID, current?.messages.contains(where: { $0.id == message.id }) == true else { return }
        if editing == nil { beforeEdit[id] = composer.isEmpty ? nil : composer }
        var along = message.along ?? QuestionContext()
        if let text = message.selection?.text, !along.quotes.contains(text) { along.quotes.insert(text, at: 0) }
        composer = ShareComposer(text: message.text, files: message.files.map { URL(fileURLWithPath: $0) }, context: along, replaces: message.id)
        focusComposerAtEnd()
    }

    /// Nothing is replaced; what stood in the message field before is back.
    func cancelEdit() {
        guard editing != nil else { return }
        composer = currentID.flatMap { beforeEdit.removeValue(forKey: $0) } ?? ShareComposer()
        focusComposerAtEnd()
    }

    /// Takes the edited question and all below it out of the window; `question` comes in its place.
    func takeOut(_ old: UUID, in id: String, for question: UUID) {
        guard let at = conversations.firstIndex(where: { $0.id == id }), let index = conversations[at].messages.firstIndex(where: { $0.id == old }) else { return }
        // A PDF made below it would have nowhere to go.
        if pdfConversationID == id { stopPDF() }
        var taken = Replaced(conversation: id, question: question, messages: Array(conversations[at].messages[index...]), index: index, retriedSources: conversations[at].retriedSources)
        conversations[at].remove(from: index)
        if currentID == id, composer.isEmpty, let before = beforeEdit.removeValue(forKey: id) { composer = before; taken.before = before }
        replaced = taken
    }

    /// Pi's sessions go back to before the old question, too; the old ones are kept (`ConversationStore.holdSessions`).
    /// Questions asked with older versions have no time: there Pi keeps remembering what is no longer shown.
    func putAsideSessions(for question: UUID) async throws {
        guard !showsSample, let replaced, replaced.question == question, let old = replaced.messages.first, let asked = old.asked else { return }
        var isHeld = false
        file { [self] in
            await releasePi(replaced.conversation)
            isHeld = await store.holdSessions(of: replaced.conversation, before: asked, text: old.text, as: question)
        }
        await filing?.value
        if !isHeld { throw CannotReplace() }
    }

    struct CannotReplace: LocalizedError {
        var errorDescription: String? { T("The question couldn’t be replaced. Check that this Mac has free space, then try again.", table: "Answers") }
    }

    /// Once anything of the new turn is there it stays, with all that follows, and the old one goes.
    func keepEdit(in id: String) {
        guard let replaced, replaced.conversation == id, let conversation = conversations.first(where: { $0.id == id }),
              conversation.messages.dropFirst(replaced.index).contains(where: Self.hasBegun) else { return }
        self.replaced = nil
        if !showsSample { store.save(conversation, lettingGo: replaced.question) }
    }

    /// Nothing came of the edited question: the old one and its answers are back, and the new words, with those of
    /// follow-ups, in the message field.
    func putBack(_ replaced: Replaced, returnsWords: Bool) async {
        let id = replaced.conversation
        if !showsSample {
            file { [self] in
                await releasePi(id)
                await store.bringBackEdited(replaced.question)
            }
            await filing?.value
        }
        self.replaced = nil
        guard let at = conversations.firstIndex(where: { $0.id == id }) else { return }
        let new = conversations[at].messages.dropFirst(replaced.index), failure = new.last { $0.role == .assistant }?.error
        conversations[at] = replaced.undone(conversations[at])
        if let before = replaced.before, currentID == id, composer == before { beforeEdit[id] = before; composer = ShareComposer() }
        if returnsWords, let question = new.first {
            restoreDraft(new.filter { $0.role == .user }.map(\.text).joined(separator: "\n\n"), files: question.files.map { URL(fileURLWithPath: $0) },
                         along: question.along ?? QuestionContext(), to: id, replaces: replaced.messages.first?.id)
        }
        if currentID == id, let failure { problem = failure }
    }

    /// Whether anything of an answer is there: words, a step, an answered question. Thoughts alone are none.
    private static func hasBegun(_ message: ChatMessage) -> Bool {
        message.role == .assistant && (!message.text.allSatisfy(\.isWhitespace) || !message.steps.isEmpty || !(message.answeredQuestions ?? []).isEmpty)
    }
}
