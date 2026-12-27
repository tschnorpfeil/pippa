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

    /// Changes the text of a finished answer: the one text that is shown, copied, exported, sent on and saved. Pi hears of it
    /// with the next question, so the text it knows stays beside it until then.
    private func change(_ message: UUID, _ apply: (inout ChatMessage) -> Void) {
        guard let id = conversation(ofFinished: message) else { return }
        update(message, in: id) { message in
            let before = message.text
            apply(&message)
            guard message.text != before else { return }
            let known = message.known ?? before
            message.known = known == message.text ? nil : known
        }
        saveSoon(id)
    }

    /// Ticks or clears one box. The tick goes into the answer's own text, so Copy, a restart and an export have it.
    func tick(_ index: Int, done: Bool, in message: UUID) {
        change(message) { if let text = MarkdownBlock.tick(index, done: done, in: $0.text) { $0.text = text } }
    }

    /// Puts the person's version of a draft into the answer; the first wording is kept beside it until they are back at it.
    func edit(_ edit: DraftEdit, in message: UUID) {
        change(message) { message in
            guard let new = MarkdownBlock.replaceDraft(edit.block, with: edit.written, in: message.text) else { return }
            // Where the result starts is counted in characters: a draft before that place moves it.
            if let lead = message.lead, new.start < lead { message.lead = max(0, lead + new.text.count - message.text.count) }
            message.text = new.text
            let drafts = (message.drafts ?? []).filter { $0.block != edit.block } + (edit.isChanged ? [edit] : [])
            message.drafts = drafts.isEmpty ? nil : drafts
        }
        // Its name in the panel is its subject.
        if let current, current.messages.contains(where: { $0.id == message }) { ArtifactLibrary.shared.refresh(current, in: self) }
    }

    // MARK: What Pi does not know yet

    /// What a question tells Pi beside its words: what the person undid, and the answers they changed. It stays with the
    /// question that told it (`ChatMessage.told`): when that one goes, Pi forgets it too, and it is news again.
    struct News: Codable, Equatable {
        struct Answer: Codable, Equatable { var id: UUID, knew: String, says: String }
        var undone: [String] = [], answers: [Answer] = []
        var isEmpty: Bool { undone.isEmpty && answers.isEmpty }
        var notes: [String] { answers.flatMap { AnswerChanges(from: $0.knew, to: $0.says).notes } }
    }

    /// `question`: one that is replaced, with all below it.
    /// `online`: for an online AI with Mac access. What may rest on WhatsApp chats is not told there, and stays news for this Mac's.
    func news(in id: String, before question: UUID? = nil, online: Bool = false) -> News {
        let conversation = conversations.first { $0.id == id }
        let messages = conversation?.messages ?? [], stay = messages.prefix { $0.id != question }
        var news = news(stay, without: messages[stay.count...], in: id)
        if online, let conversation {
            // What was undone has a title, and that may come from a chat.
            if Self.localHistorySources(in: messages[...]).union(conversation.retriedSources ?? []).contains(.chats) { news.undone = [] }
            news.answers.removeAll { answer in
                guard let index = messages.firstIndex(where: { $0.id == answer.id }) else { return true }
                return conversation.restsOnChats(at: index)
            }
        }
        return news
    }

    func news(_ stay: ArraySlice<ChatMessage>, without gone: ArraySlice<ChatMessage>, in id: String) -> News {
        let told = gone.compactMap(\.told)
        return News(undone: told.flatMap(\.undone) + (undoneNotes[id] ?? []), answers: stay.compactMap { message in
            // What Pi knew before the first of them said it.
            let knew = told.flatMap(\.answers).first { $0.id == message.id }?.knew ?? message.known
            return knew.flatMap { $0 == message.text ? nil : .init(id: message.id, knew: $0, says: message.text) }
        })
    }

    /// Pi has answered, so it knows. What the person changed since then it does not know yet.
    func told(_ news: News, by question: UUID, in id: String) {
        guard !news.isEmpty else { return }
        let later = Array((undoneNotes[id] ?? []).dropFirst(news.undone.count))
        undoneNotes[id] = later.isEmpty ? nil : later
        for answer in news.answers { update(answer.id, in: id) { $0.known = answer.says == $0.text ? nil : answer.says } }
        update(question, in: id) { $0.told = news }
    }

    // MARK: Ask Again

    /// What goes with an answer that is asked for again.
    struct RetryQuestion: Equatable {
        var conversation: String
        var loses: [String]
        /// Pippa did something in other apps for it (`AppUseWords.stays`).
        var keepsSteps = false
    }

    /// The person ticked or corrected something in this answer, or it changed something on the Mac: nothing happens before they
    /// agree to lose that.
    func asksBeforeRetry(_ answer: ChatMessage, in id: String) -> Bool {
        let changes = answer.known.map { AnswerChanges(from: $0, to: answer.text) }
        var loses: [String] = []
        if let changes, !(changes.ticked + changes.cleared).isEmpty { loses.append(T("your ticks", table: "Artifacts")) }
        if answer.drafts?.isEmpty == false { loses.append(T("your changes to the draft", table: "Artifacts")) }
        if Self.keepsChanges(answer) { loses.append(T("the option to undo Pippa’s changes on your Mac (the changes stay)", table: "Artifacts")) }
        let keepsSteps = answer.run?.appSteps != nil
        guard !loses.isEmpty || keepsSteps else { return false }
        retryQuestion = RetryQuestion(conversation: id, loses: loses, keepsSteps: keepsSteps)
        // Asked from Pippa Island, the question needs its window.
        if startForCheck == nil { ChatWindow.shared.show() }
        return true
    }

    /// Their answer: ask again and let it go.
    func confirmRetry() {
        guard let question = retryQuestion else { return }
        retryQuestion = nil
        retry(in: question.conversation, confirmed: true)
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
                guard self.message(message, in: id) != nil, var receipt = await PippaMCPService.addReminder(title, run: run, conversation: id) else { break }
                // In full: two items may start with the same words.
                receipt.name = title
                update(message, in: id) { [receipt] message in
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
