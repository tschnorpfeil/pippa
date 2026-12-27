import Foundation
import PippaCore

/// Text from another app that went along with a question. Kept with it, so the person sees what was sent and Try Again
/// asks about the same text.
struct SelectedQuote: Codable, Equatable {
    var app: String
    var bundleID: String
    var text: String
    var task: SelectionTask

    init(_ selection: SelectedText, task: SelectionTask) {
        app = selection.app.name; bundleID = selection.app.bundleID; text = selection.text; self.task = task
    }

    /// Which of the person's sources it counts as. An app Pippa can't tell about could hold text from any of them.
    var sources: Set<SharingSource> { SelectionRules.source(bundleID: bundleID).map { [$0] } ?? Set(SharingSource.allCases) }

    /// The part of a review it becomes for an online AI.
    var piece: SharePiece {
        let source = SelectionRules.source(bundleID: bundleID)
        return SharePiece(sources: source.map { [$0] } ?? [], title: T("Selected text from %@", table: "Island", app), text: text,
                          unknownOrigin: source == nil)
    }
}

extension Collection where Element == ChatMessage {
    /// The selected text a passage is, when the question about it was picked up again (`ChatModel.edit`).
    func selection(quoted quote: String) -> SelectedQuote? { lazy.compactMap(\.selection).first { $0.text == quote } }
}

/// Questions about text the person selected in another app (`IslandSelection`).
extension ChatModel {
    /// Sends `words` and the selected text, in a new conversation unless one is named. The AI on this Mac, or one with Mac
    /// access, gets the text as marked data; any other online AI gets it only through the review the person knows.
    /// Returns the conversation, `nil` when nothing went out.
    @discardableResult
    func ask(_ words: String, about quote: SelectedQuote, files: [URL] = [], in conversation: String? = nil, replacing: UUID? = nil) -> String? {
        guard !isAnswering, !words.isEmpty, !quote.text.isEmpty else { return nil }
        let settings = SettingsModel.shared.inferenceSettings
        let destination = ShareDestination.active(settings)
        if conversation == nil { newConversation() }
        if settings.isRestrictedOnline(destination) {
            guard let destination else { return nil }
            let question = quote.task.isText ? words + "\n\n" + T("Answer with only the finished text, as a draft.", table: "Island") : words
            startReview(destination, handoff: false, composer: ShareComposer(text: question, files: files))
            guard let review = review?.id else { return nil }
            desk.reading()
            desk.add([quote.piece], to: review, rules: settings.sharing)
            return currentID
        }
        let id = conversation ?? UUID().uuidString.lowercased()
        let message = SelectionPrompt.message(words, task: quote.task, text: quote.text, app: quote.app)
        // The app in front needs no line of its own: the message says where the text is from.
        let news = news(in: id, before: replacing, online: destination != nil)
        let prompt = Self.prompt(message, files: files.map(\.path), frontApp: nil, undone: news.undone, changed: news.notes)
        ask(words, files: files.map(\.path), outgoing: .local(prompt), in: id, destination: destination?.label, tells: news, replacing: replacing)
        if let index = conversations.firstIndex(where: { $0.id == id }),
           let question = conversations[index].messages.last(where: { $0.role == .user })?.id {
            update(question, in: id) { $0.selection = quote }
            save(id)
        }
        return id
    }
}
