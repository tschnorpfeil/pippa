import Foundation
import PiRPC
import PippaCore

/// Editing an earlier question. It says what will be replaced, and replaces it only when the new one is sent.
extension ChatModel {
    /// What an edited question took the place of, until its answer begins.
    struct Replaced {
        var messages: [ChatMessage]
        var index: Int
        var retriedSources: [SharingSource]?
        var cuts: [PiSessionFiles.Cut] = []
        /// What had stood in the message field before the edit, and is there again.
        var before: ShareComposer?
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

    /// Takes the edited question and all below it out of the conversation. `nil`: it is no longer there.
    func takeOut(_ question: UUID?, in id: String) -> Replaced? {
        guard let question, let at = conversations.firstIndex(where: { $0.id == id }),
              let index = conversations[at].messages.firstIndex(where: { $0.id == question }) else { return nil }
        let replaced = Replaced(messages: Array(conversations[at].messages[index...]), index: index, retriedSources: conversations[at].retriedSources)
        conversations[at].remove(from: index)
        return replaced
    }

    /// The conversation as Pi remembers it goes back to before that question, too. Questions asked with older versions
    /// have no time: there Pi keeps remembering what is no longer shown.
    func forget(_ replaced: Replaced, in id: String) async -> [PiSessionFiles.Cut] {
        guard let question = replaced.messages.first, let asked = question.asked else { return [] }
        return await PiSession.shared.rewind(id, to: asked, text: question.text)
    }

    /// Nothing came of the edited question: the old one and its answers are back, the new words in the message field.
    func putBack(_ replaced: Replaced, question: ChatMessage, reply: UUID, in id: String, returnsWords: Bool) async {
        await PiSession.shared.restore(replaced.cuts, in: id)
        guard let at = conversations.firstIndex(where: { $0.id == id }) else { return }
        let failure = conversations[at].messages.first(where: { $0.id == reply })?.error
        conversations[at].messages.removeAll { $0.id == question.id || $0.id == reply }
        conversations[at].messages.insert(contentsOf: replaced.messages, at: min(replaced.index, conversations[at].messages.count))
        conversations[at].retriedSources = replaced.retriedSources
        if let before = replaced.before, currentID == id, composer == before { beforeEdit[id] = before; composer = ShareComposer() }
        if returnsWords { restoreDraft(question.text, files: question.files.map { URL(fileURLWithPath: $0) }, along: question.along ?? QuestionContext(), to: id, replaces: replaced.messages.first?.id) }
        guard currentID == id else { return }
        if let failure { problem = failure }
    }

    /// Whether anything of the answer is there: words, thoughts, a step.
    func hasBegun(_ reply: UUID, in id: String) -> Bool {
        guard let answer = conversations.first(where: { $0.id == id })?.messages.first(where: { $0.id == reply }) else { return false }
        return !answer.text.isEmpty || !answer.steps.isEmpty || !(answer.thinking ?? "").isEmpty || !(answer.answeredQuestions ?? []).isEmpty
    }
}
