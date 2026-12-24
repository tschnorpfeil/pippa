import Combine
import Foundation

/// The words of the running answer for the view that shows them: it reads them in its own rhythm (`AnswerFlow`), so a
/// new word redraws that text and not the window around it.
struct LiveWords {
    /// `nil` once the message is gone.
    var read: @MainActor () -> String?
    /// New words are there to read.
    var grew: PassthroughSubject<Void, Never>
}

extension ChatModel {
    func liveWords(of message: UUID) -> LiveWords? {
        guard let id = answeringID else { return nil }
        return LiveWords(read: { [weak self] in
            self?.conversations.first { $0.id == id }?.messages.last { $0.id == message }?.text
        }, grew: wordsGrew)
    }
}
