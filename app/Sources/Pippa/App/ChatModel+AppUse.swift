import Foundation
import PippaCore

/// Pippa's own limit for steps in other apps (`APP_CALLS` in runtime/pippa-tools/pippa-assist.ts), as the chat shows it:
/// why she stopped, and Continue. The same box and button as after an online AI's limit (`resume`).
extension ChatModel {
    /// Stands for the conversation's own Pi session with the AI on this Mac in `resumeScope`.
    static let localScope = "on-this-mac"

    /// What Pi receives with Continue: the session still holds everything the stopped answer did.
    /// `apps`: the switch is still on; without it Pi has no tool for other apps.
    static func stepResumePrompt(apps: Bool) -> String {
        "[Your last answer stopped at the limit for steps in other apps, and the person pressed Continue. "
            + (apps ? "Look at the app again with see, then go on where you stopped. Do not repeat steps that are already done.]"
                : "Since then they turned off using other apps, so you cannot go on there. Say what is still open, and that they can turn it on again in Pippa's settings under Permissions.]")
    }

    /// `text`: Pi's `pippa-loop-stop` entry. Only one with a step limit ends in Continue; the other brakes speak through the answer.
    func stoppedAtStepLimit(_ text: String, in id: String) {
        guard !stopRequested, let entry = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any], let limit = entry["steps"] as? Int, limit > 0,
              let messages = conversations.first(where: { $0.id == id })?.messages, messages.count >= 2, let last = messages.last, last.role == .assistant,
              messages[messages.count - 2].shared == nil else { return }
        let scope = last.destination == nil ? Self.localScope : PiSession.shared.answerScope
        update(last.id, in: id) { message in
            message.error = T("Pippa stopped after %lld steps in other apps, so that nothing runs on by itself.", table: "Computer", limit)
            guard let scope else { return }
            message.stepLimit = limit
            message.resumeAfter = Date()
            message.resumeScope = scope
        }
    }
}
