import Foundation

extension FileSearchCard {
    /// The card of an answer with the files it names first (like `MailCard.focused`).
    public static func focused(_ cards: [ResultCard], on answer: String) -> [ResultCard] {
        cards.map { card in if case .fileSearch(let search) = card { .fileSearch(search.focused(on: answer)) } else { card } }
    }
}
