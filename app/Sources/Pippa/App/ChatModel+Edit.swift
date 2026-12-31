import Foundation
import PiRPC
import PippaCore

/// Editing an earlier question, and asking the last one again. An edit says what will be replaced. Sent, the old question
/// and all below it leave the window, but on disk they stay, in the conversation and in Pi's sessions, until the new
/// answer has begun.
extension ChatModel {
    /// What a question took the place of, until its answer begins (`replaced`).
    struct Replaced {
        /// The new question.
        var question: UUID
        /// The conversation before it.
        var old: Conversation
        /// Where the old turn began.
        var index: Int
        /// What had stood in the message field before the edit, and is there again.
        var before: ShareComposer?
        var turn: ArraySlice<ChatMessage> { old.messages[index...] }
        /// The conversation with the old turn in its place again.
        func undone(_ conversation: Conversation) -> Conversation {
            var conversation = conversation
            conversation.messages = Array(conversation.messages.prefix(index)) + turn
            // What the answer to the new question read is in Pi's session all the same.
            let read = conversation.retriedSources?.contains(.chats) == true
            (conversation.retriedSources, conversation.madeBefore) = (old.retriedSources, old.madeBefore)
            if read { conversation.retriedSources = Set(old.retriedSources ?? []).union([.chats]).sorted() }
            return conversation
        }
    }

    /// What sending the message field would replace in the conversation shown.
    struct EditScope: Equatable {
        var index: Int
        var answers: Int
        /// Something below was changed on the Mac: it stays, but its Undo goes with the answer.
        var keepsChanges: Bool
        /// Pippa did something in other apps below: it stays without any Undo, and she may do it again.
        var keepsSteps = false
    }

    var editScope: EditScope? {
        guard let editing, let messages = current?.messages, let index = messages.firstIndex(where: { $0.id == editing }) else { return nil }
        let below = messages[index...].filter { $0.role == .assistant }
        return EditScope(index: index, answers: below.count, keepsChanges: below.contains(where: Self.keepsChanges),
                         keepsSteps: below.contains { $0.run?.appSteps != nil })
    }

    /// Something this answer changed on the Mac is still as it left it: it stays, but its Undo goes with the answer.
    static func keepsChanges(_ answer: ChatMessage) -> Bool {
        answer.receipts.contains { $0.outcome == "done" && $0.undo != "removed" } || (answer.run?.undoable ?? 0) > 0
    }

    /// A question as the message field holds it, to take its place. Text selected in another app is a passage there; what it
    /// is stays known (`selection(quoted:)`).
    static func composer(of question: ChatMessage) -> ShareComposer {
        var along = question.along ?? QuestionContext()
        if let text = question.selection?.text, !along.quotes.contains(text) { along.quotes.insert(text, at: 0) }
        return ShareComposer(text: question.text, files: question.files.map { URL(fileURLWithPath: $0) }, context: along, replaces: question.id)
    }

    /// The person picks up their question again: its words, files and chips go into the message field. What they had typed
    /// there comes back afterwards, unless it is this question (one that failed left its words there).
    func edit(_ message: ChatMessage) {
        guard !isAnswering, message.role == .user, let id = currentID, current?.messages.contains(where: { $0.id == message.id }) == true else { return }
        let own = Self.composer(of: message)
        if editing == nil { beforeEdit[id] = composer.isEmpty || (composer.text, composer.files, composer.context) == (own.text, own.files, own.context) ? nil : composer }
        composer = own
        focusComposerAtEnd()
    }

    /// Nothing is replaced; what stood in the message field before is back.
    func cancelEdit() {
        guard editing != nil else { return }
        composer = currentID.flatMap { beforeEdit.removeValue(forKey: $0) } ?? ShareComposer()
        focusComposerAtEnd()
    }

    /// Takes the old question and all below it out of the window; `question` comes in its place.
    func takeOut(_ old: UUID, in id: String, for question: UUID) {
        guard let at = conversations.firstIndex(where: { $0.id == id }), let index = conversations[at].messages.firstIndex(where: { $0.id == old }) else { return }
        // A PDF made below it would have nowhere to go.
        if pdfConversationID == id { stopPDF() }
        replaced = Replaced(question: question, old: conversations[at], index: index)
        conversations[at].remove(from: index)
        if self[field: id].isEmpty, let before = beforeEdit.removeValue(forKey: id) { self[field: id] = before; replaced?.before = before }
    }

    /// Pi's sessions go back to before the old question, too; the old ones are kept (`ConversationStore.holdSessions`).
    /// Questions asked with older versions have no time: there Pi keeps remembering what is no longer shown.
    func putAsideSessions(for question: UUID) async throws {
        guard !showsSample, let replaced, replaced.question == question, let old = replaced.turn.first, let asked = old.asked else { return }
        var isHeld = false
        file { [self] in
            await releasePi(replaced.old.id)
            isHeld = await store.holdSessions(of: replaced.old.id, before: old.id, asked: asked, text: old.text,
                                              shownBefore: replaced.old.messages.prefix(replaced.index).count { $0.role == .user && $0.text.hasPrefix(old.text) })
        }
        await filing?.value
        if !isHeld { throw CannotReplace() }
    }

    struct CannotReplace: LocalizedError {
        var errorDescription: String? { T("The question couldn’t be replaced. Check that this Mac has free space, then try again.", table: "Answers") }
    }

    /// Once anything of the new turn is there it stays, with all that follows, and the old one goes. What the old one had
    /// told Pi is news again.
    func keepEdit(in id: String) {
        guard !stopRequested, let replaced, replaced.old.id == id, let at = conversations.firstIndex(where: { $0.id == id }),
              conversations[at].messages.dropFirst(replaced.index).contains(where: Self.hasBegun) else { return }
        self.replaced = nil
        let news = news(conversations[at].messages.prefix(replaced.index), without: replaced.turn, in: id)
        undoneNotes[id] = news.undone.isEmpty ? nil : news.undone
        for index in 0..<replaced.index { conversations[at].messages[index].known = news.answers.first { $0.id == conversations[at].messages[index].id }?.knew }
        if !showsSample, let old = replaced.turn.first { store.save(conversations[at], lettingGo: old.id) }
    }

    /// Nothing came of the new question: the old one and its answers are back, and the new words, with those of
    /// follow-ups, in the message field. The same words asked again are back with the old turn.
    func putBack(_ replaced: Replaced, returnsWords: Bool) async {
        let id = replaced.old.id, old = replaced.turn.first
        if !showsSample, let old {
            file { [self] in
                await releasePi(id)
                await store.bringBackSessions(before: old.id)
            }
            await filing?.value
        }
        self.replaced = nil
        guard let at = conversations.firstIndex(where: { $0.id == id }) else { return }
        let new = conversations[at].messages.dropFirst(replaced.index), said = new.filter { $0.role == .user }
        conversations[at] = replaced.undone(conversations[at])
        let isSame = said.first.map { ($0.text, $0.files) == (old?.text ?? "", old?.files ?? []) && $0.along == old?.along } ?? true
        if returnsWords, let first = said.dropFirst(isSame ? 1 : 0).first {
            if !isSame, let before = replaced.before, self[field: id] == before { beforeEdit[id] = before; self[field: id] = ShareComposer() }
            restoreDraft(said.dropFirst(isSame ? 1 : 0).map(\.text).joined(separator: "\n\n"), files: first.files.map { URL(fileURLWithPath: $0) },
                         along: first.along ?? QuestionContext(), to: id, replaces: isSame ? nil : old?.id)
        }
        guard let failure = new.last(where: { $0.role == .assistant })?.error else { return }
        if currentID == id { problem = failure } else { drafts[id] = SavedDraft(input: self[field: id], problem: failure) }
    }

    /// Whether anything of an answer is there: words, a step, an answered question. Thoughts alone are none.
    private static func hasBegun(_ message: ChatMessage) -> Bool {
        message.role == .assistant && (!message.text.allSatisfy(\.isWhitespace) || !message.steps.isEmpty || !(message.answeredQuestions ?? []).isEmpty)
    }
}
