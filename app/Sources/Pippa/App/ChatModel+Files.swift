import Foundation
import PippaCore

/// The file cards of an answer: what its searches found, Undo on a changed or saved file, and asking about one.
extension ChatModel {
    /// `cards` with one card for everything this answer's searches found; passages are read off the main actor.
    func fileSearchCards(_ cards: [ResultCard], turn: UUID?) async -> [ResultCard] {
        let found = searchResults.sorted { $0.key < $1.key }.map(\.value)
        searchResults = [:]
        guard let first = found.first else { return cards }
        let merged = found.dropFirst().reduce(first) { $0.merged(with: $1) }
        let card = await Task.detached(priority: .userInitiated) { merged.withPassages() }.value
        return [.fileSearch(card)] + cards
    }

    /// Takes back what one card shows, only if the file is unchanged since Pippa wrote it; the card keeps the outcome.
    func undoFile(card path: String, run: UUID) {
        guard let id = currentID, let message = conversations.first(where: { $0.id == id })?.messages.first(where: { message in
            message.cards.contains { Self.shows($0, path: path, run: run) }
        }) else { return }
        let key = "\(run.uuidString)#\(path)"
        guard !undoing.contains(key) else { return }
        undoing.insert(key)
        Task {
            let outcome = await PippaMCPService.undoFile(path, run: run)
            undoing.remove(key)
            let summary = await PippaMCPService.runSummary(message.run?.run)
            var spoken: String?
            update(message.id, in: id) { message in
                for index in message.cards.indices where Self.shows(message.cards[index], path: path, run: run) {
                    switch message.cards[index] {
                    case .fileChange(var card): card.undo = outcome ?? card.undo ?? "failed"; message.cards[index] = .fileChange(card); spoken = FileCardActions.note(card.undo, isNew: false)
                    case .savedDocument(var card): card.undo = outcome ?? card.undo ?? "failed"; message.cards[index] = .savedDocument(card); spoken = FileCardActions.note(card.undo, isNew: true)
                    default: break
                    }
                }
                if let summary { message.run = summary }
            }
            if let spoken { Spoken.say(spoken) }
            if outcome == "removed" { undoneNotes[id, default: []].append((path as NSString).lastPathComponent) }
            save(id)
        }
    }

    /// Undo for the whole answer took files back: their cards say so.
    static func markUndone(_ cards: inout [ResultCard], outcomes: [String: String]) {
        for index in cards.indices {
            switch cards[index] {
            case .fileChange(var card): if let outcome = outcomes[card.path] { card.undo = outcome; cards[index] = .fileChange(card) }
            case .savedDocument(var card): if let outcome = outcomes[card.path] { card.undo = outcome; cards[index] = .savedDocument(card) }
            default: break
            }
        }
    }

    /// Attaches a file to the next question and puts the keyboard there.
    func askAbout(_ file: URL) {
        if !attachments.contains(file) { attachments.append(file) }
        composerFocus += 1
    }

    private static func shows(_ card: ResultCard, path: String, run: UUID) -> Bool {
        switch card {
        case .fileChange(let card): card.path == path && card.run == run
        case .savedDocument(let card): card.path == path && card.run == run
        default: false
        }
    }
}
