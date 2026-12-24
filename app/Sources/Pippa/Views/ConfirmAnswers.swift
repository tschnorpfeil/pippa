import PiRPC
import SwiftUI

extension Confirmations {
    /// The third option of a `confirm`: a yes that lasts for the answer ("Allow clicks on this site for this answer").
    static func standingLabel(_ request: PiUIRequest) -> String? {
        request.method == "confirm" && request.options.count == 3 ? request.options[2] : nil
    }

    /// The card advises the no (`prefill` names it), such as for a file that can start something: then no is the main button.
    static func advisesNo(_ request: PiUIRequest) -> Bool {
        request.method == "confirm" && request.prefill != nil && request.prefill == request.options.first
    }
}

/// No and yes, and the longer yes when the card offers one. Only a click says yes; Escape says no.
struct ConfirmAnswers: View {
    var request: PiUIRequest
    var escape: KeyboardShortcut?
    var answer: (PiUIResponse) -> Void

    var body: some View {
        // A card may name its buttons in plain words (no, yes): "Don’t Send", "Send".
        let labels = Confirmations.confirmLabels(request), advisesNo = Confirmations.advisesNo(request)
        let short = HStack(spacing: Space.m) {
            ActionPill(title: labels.no, primary: advisesNo, shortcut: escape) { answer(.confirmed(false)) }
            ActionPill(title: labels.yes, primary: !advisesNo) { answer(.confirmed(true)) }
        }
        if let standing = Confirmations.standingLabel(request) {
            let long = ActionPill(title: standing) { answer(.value(standing)) }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.m) { long; Spacer(minLength: Space.m); short }
                VStack(alignment: .trailing, spacing: Space.m) { short; long }.frame(maxWidth: .infinity, alignment: .trailing)
            }
        } else {
            HStack(spacing: Space.m) { Spacer(minLength: 0); short }
        }
    }
}
