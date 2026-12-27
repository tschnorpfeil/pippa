import AppKit
import PippaCore

/// What is offered under the latest answer (`AnswerNextSteps`). Kept in memory only.
struct OfferedSteps: Equatable {
    var conversation: String
    var message: UUID
    var steps: [NextStep]
}

/// The next steps of the chat, for the window and Pippa Island.
extension ChatModel {
    /// An answer older than this offers nothing when its conversation is opened again: its mails may be answered.
    private static let freshFor: TimeInterval = 24 * 3600
    /// Shorter answers ("Done.", "Lisbon.") leave nothing to ask about.
    private static let worthAsking = 160

    /// The steps to show under `message`: under the latest answer only, and not while the person writes or adds files.
    func nextSteps(under message: UUID) -> [NextStep] {
        guard let offeredSteps, offeredSteps.message == message, offeredSteps.conversation == currentID, composer.isEmpty, editing == nil, review == nil, queuedHere == nil else { return [] }
        return offeredSteps.steps
    }

    /// Works out the steps for the latest answer of a conversation. `asks`: the answer has just ended, so the on-device
    /// model may add questions when it is there.
    func offerNextSteps(in id: String, asks: Bool = false, reflex: any LocalReflexModel = AppleFoundationReflex()) {
        // The person looks at another conversation: this one gets its steps when they come back.
        guard id == currentID else { return }
        nextStepsTask?.cancel()
        nextStepsTask = nil
        guard let conversation = conversations.first(where: { $0.id == id }), !(isAnswering && answeringID == id),
              let answer = conversation.messages.last, answer.role == .assistant, asks || conversation.updated > Date().addingTimeInterval(-Self.freshFor),
              let question = conversation.messages.last(where: { $0.role == .user })?.text else { return offeredSteps = nil }
        let next = NextAI(SettingsModel.shared.activeDestination), steps = Self.steps(in: conversation, for: next)
        let offered = OfferedSteps(conversation: id, message: answer.id, steps: steps)
        if offeredSteps != offered { offeredSteps = offered }
        let text = answer.result
        // She asked something back: that is the next step.
        guard asks, answer.isWhole, !next.isRestricted, next.mayHear(conversation), steps.count < AnswerNextSteps.most, text.count >= Self.worthAsking, !text.hasSuffix("?"),
              let language = TextLanguage.code(of: question + "\n" + text), reflex.availability(for: language).isAvailable else { return }
        let asked = conversation.messages.filter { $0.role == .user }.flatMap { [$0.text] + ($0.along?.quotes ?? []) }
        nextStepsTask = Task { [weak self] in
            guard let raw = await reflex.followUps(question: question, answer: text, language: language), !Task.isCancelled, let self,
                  self.offeredSteps?.message == answer.id else { return }
            let questions = FollowUpQuestions.steps(from: raw, question: question, answer: text, asked: asked, language: language)
            self.offeredSteps?.steps = Array((steps + questions).prefix(AnswerNextSteps.most))
        }
    }

    /// The AI that would answer now, for what may be offered to it.
    @MainActor
    private struct NextAI {
        /// Online and without access to this Mac.
        let isRestricted: Bool
        let isOnline: Bool
        let session: String?

        init(_ destination: ShareDestination?) {
            let settings = SettingsModel.shared.inferenceSettings
            isRestricted = settings.isRestrictedOnline(destination)
            isOnline = settings.usesOnlineAI
            session = settings.usesOnlineAI ? PiSession.typedScope(settings, destination) : PiSession.macSession
        }

        /// A step's words and quotes come from the answer: after one that may rest on WhatsApp there is none for an online AI.
        func mayHear(_ conversation: Conversation) -> Bool { !isOnline || conversation.messages.isEmpty || !conversation.restsOnChats(at: conversation.messages.count - 1) }

        /// "This table" means nothing to an AI that does not have the answer.
        func knows(_ answer: ChatMessage) -> Bool { !isRestricted || answer.session != nil && answer.session == session }
    }

    /// What follows from the facts of a conversation's latest answer.
    private static func steps(in conversation: Conversation, for next: NextAI) -> [NextStep] {
        guard next.mayHear(conversation), let answer = conversation.messages.last, let question = conversation.messages.last(where: { $0.role == .user })?.text else { return [] }
        return AnswerNextSteps.steps(for: .init(question: question, text: answer.result, cards: answer.cards, receipts: answer.receipts,
                                                earlierCards: conversation.messages.dropLast().flatMap(\.cards), earlierReceipts: conversation.messages.dropLast().flatMap(\.receipts) + (conversation.madeBefore ?? []),
                                                checkedDates: answer.checkedDates ?? [], isWhole: answer.isWhole,
                                                hasMacAccess: !next.isRestricted, isKnown: next.knows(answer)))
    }

    /// Judged at the click: another AI may have been chosen since a step was offered. One that is not for it goes.
    func stillOffers(_ step: NextStep) -> Bool {
        guard let offeredSteps, offeredSteps.steps.contains(step), offeredSteps.conversation == currentID,
              let conversation = current, let answer = conversation.messages.last, answer.id == offeredSteps.message else { return false }
        // As `submit` asks: who it goes to is looked up now.
        let next = NextAI(ShareDestination.active(SettingsModel.shared.inferenceSettings))
        if step.kind == .question ? !next.isRestricted && next.mayHear(conversation) : Self.steps(in: conversation, for: next).contains(step) { return true }
        self.offeredSteps?.steps.removeAll { $0 == step }
        return false
    }

    /// A click on a step. What reads goes out like a typed question, through the same checks; what changes something waits
    /// in the composer.
    func take(_ step: NextStep) {
        guard stillOffers(step) else { return }
        switch step.action {
        case .send(let text), .fill(let text):
            suggest(text)
            along = step.along
            if case .send = step.action { send() } else { focusComposerAtEnd() }
        case .attach(let path):
            askAbout(URL(fileURLWithPath: path))
        }
    }
}

private extension ChatMessage {
    /// Neither failed nor stopped.
    var isWhole: Bool { error == nil && stopped != true }
}
