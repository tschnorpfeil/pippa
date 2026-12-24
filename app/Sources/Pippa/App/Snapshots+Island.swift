import PippaCore
import SwiftUI

/// What the island leaves in a conversation: a question about selected text. The island itself: `IslandSnapshots`.
extension SnapshotArea {
    static let island = SnapshotArea("island") {
        [.chat("chat-selected-text") {
            let text = "Leider müssen wir Ihnen mitteilen, dass sich die Lieferung der bestellten Regale aufgrund von Verzögerungen bei unserem Zulieferer voraussichtlich um etwa zwei Wochen nach hinten verschieben wird.\nSobald uns ein neuer Termin vorliegt, melden wir uns unaufgefordert bei Ihnen.\nFür die Unannehmlichkeiten bitten wir um Entschuldigung.\nMit freundlichen Grüßen\nIhr Regalhaus Beispiel"
            var question = ChatMessage(role: .user, text: IslandSelection.words(.shorten))
            question.selection = SelectedQuote(IslandSnapshots.selected(text), task: .shorten)
            let answer = ChatMessage(role: .assistant, text: "```draft\nDie Regale kommen etwa zwei Wochen später, weil unser Zulieferer im Verzug ist. Den neuen Termin nennen wir Ihnen, sobald er feststeht.\n```")
            ChatModel.shared.showSample([Conversation(id: "selected", title: "Lieferung der Regale", updated: Date(), messages: [question, answer])], current: "selected", answering: false)
        }]
    }
}
