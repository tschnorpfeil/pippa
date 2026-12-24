import AppKit
import PippaCore
import SwiftUI

/// A place in a conversation: where the searched words are.
struct PassageTarget: Equatable {
    var conversation: String
    var message: UUID
    /// Where in the message, 0 to 1.
    var position: Double
    let id = UUID()
}

/// What a question rests on beside the words: quotes, things picked with @, a skill, and the saved facts.
extension ChatModel {
    /// "Ask about this": the passage goes along with the next question as a chip, and the question field takes the keyboard.
    func quote(_ text: String) {
        var passage = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !passage.isEmpty else { return }
        if passage.count > QuestionContext.maxQuote { passage = String(passage.prefix(QuestionContext.maxQuote)) + "…" }
        if !along.quotes.contains(passage) { withAnimation(Theme.arrive) { along.quotes.append(passage) } }
        composerFocus += 1
    }

    func pick(_ mention: Mention) {
        guard !along.mentions.contains(where: { $0.id == mention.id }) else { return }
        withAnimation(Theme.arrive) { along.mentions.append(mention) }
    }

    func attach(_ files: [URL]) {
        let new = files.filter { !attachments.contains($0) }
        if !new.isEmpty { attachments += new }
    }

    /// Opens a conversation at the message a search found, or at its end.
    func open(_ id: String, at message: Int?, words: String) {
        guard let conversation = conversations.first(where: { $0.id == id }) else { return }
        ProactivityCoordinator.shared.dismissDesk()
        select(id)
        guard let message, conversation.messages.indices.contains(message) else { passage = nil; return }
        let found = conversation.messages[message]
        passage = PassageTarget(conversation: id, message: found.id, position: SearchPassage.find(words, in: found.text)?.position ?? 0)
    }

    /// The Pi session the next question goes to (`ChatMessage.session`); `nil`: not known, or a new one each time.
    var nextSession: String? {
        let settings = SettingsModel.shared
        guard settings.inferenceSettings.usesOnlineAI else { return PiSession.macSession }
        return PiSession.typedScope(settings.inferenceSettings, settings.activeDestination)
    }

    // MARK: Saved facts

    static var memoryFile: URL { PiConversationDefault.memoryFile(support: Pippa.supportDirectory) }

    /// Leaves one saved fact out of this conversation, or takes it along again. It stays saved.
    func leaveOut(_ fact: String, _ out: Bool, in id: String) {
        guard let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        let digest = PersonalMemoryStore.digest(fact)
        var without = Set(conversations[index].withoutFacts ?? [])
        if out { without.insert(digest) } else { without.remove(digest) }
        conversations[index].withoutFacts = without.isEmpty ? nil : without.sorted()
        save(id)
    }
}
