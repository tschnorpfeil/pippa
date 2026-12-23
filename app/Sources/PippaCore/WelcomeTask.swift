/// The suggestions under an empty conversation. A fixed list, so they are there at once and always in the same order;
/// the only thing that changes them is what the person can see too: the app they came from ("Looking at Mail") and
/// whether prepared items already wait. Nothing private is read to choose them.
public enum WelcomeTask: String, CaseIterable, Sendable {
    case openEmail, openPage, unansweredEmails, explainLetter, week, onePDF
    /// An online AI without Mac access: only what the person writes or checks before sharing.
    case politeReply, selectedEmail

    public static let limit = 4
    public static let limitWithPreparedItems = 2

    /// - Parameters:
    ///   - sharing: the sharing rules of an online AI without Mac access; nil when Pippa may read on this Mac.
    ///   - frontApp: the app shown as a chip in the question field.
    ///   - hasPreparedItems: "Ready for you" is on screen and comes first.
    public static func suggestions(sharing: SourceSharing?, frontApp: String?, hasPreparedItems: Bool) -> [WelcomeTask] {
        let tasks: [WelcomeTask]
        if let sharing {
            let letter = sharing.documents == .ask || sharing.photos == .ask
            tasks = [.politeReply] + (letter ? [.explainLetter] : []) + (sharing.mail == .ask ? [.selectedEmail] : []) + [.onePDF]
        } else {
            switch frontApp {
            // The open email takes the place of the question about all emails.
            case "Mail": tasks = [.openEmail, .explainLetter, .week, .onePDF]
            case "Safari": tasks = [.openPage, .unansweredEmails, .explainLetter, .week]
            default: tasks = [.unansweredEmails, .explainLetter, .week, .onePDF]
            }
        }
        return Array(tasks.prefix(hasPreparedItems ? limitWithPreparedItems : limit))
    }
}
