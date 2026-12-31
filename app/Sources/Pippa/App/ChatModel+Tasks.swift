import Foundation
import PippaCore

extension ChatModel {
    /// A finished task as a conversation: what was asked and what came of it, going on in the run's own Pi session, which
    /// still knows how it got there (`TaskEngine.conversation`).
    func open(_ task: PippaTask, _ run: TaskRun) {
        let id = TaskEngine.conversation(run.id)
        if !conversations.contains(where: { $0.id == id }) {
            let online: String? = if case .online(let destination, _, _) = task.ai { destination.label } else { nil }
            var answer = ChatMessage(role: .assistant, text: run.result ?? "", destination: online)
            answer.readOthers = true
            // The run may have read chats, and those never go to an online AI.
            if online == nil, InferenceSettings.load(from: PiSession.settingsDirectory).whatsAppFolder != nil { answer.provenance = SharingSource.allCases + [.chats] }
            answer.run = RunSummary(run: run.id)
            conversations.insert(Conversation(id: id, title: task.title, updated: Date(),
                                              messages: [ChatMessage(role: .user, text: task.goal, destination: online), answer]), at: 0)
            save(id)
            Task {
                guard let summary = await PippaMCPService.runSummary(run.id) else { return }
                update(answer.id, in: id) { $0.run = summary }
                save(id)
            }
        }
        ProactivityCoordinator.shared.dismissDesk()
        select(id)
    }
}
