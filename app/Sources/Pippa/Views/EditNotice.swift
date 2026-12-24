import SwiftUI

/// Over the message field while a question is edited: what sending will replace, and the way out.
struct EditNotice: View {
    var scope: ChatModel.EditScope
    var cancel: () -> Void

    static func text(_ scope: ChatModel.EditScope) -> String {
        let what = switch scope.answers {
        case 0: T("Sending replaces this question.", table: "Answers")
        case 1: T("Sending replaces this question and its answer.", table: "Answers")
        default: T("Sending replaces this question and the %lld answers below it.", table: "Answers", scope.answers)
        }
        return [what, scope.keepsChanges ? T("What Pippa changed on your Mac stays.", table: "Answers") : nil, scope.keepsSteps ? AppUseWords.stays : nil]
            .compactMap { $0 }.joined(separator: " ")
    }

    var body: some View {
        HStack(spacing: Space.m) {
            Image(systemName: "pencil").font(Typo.caption.weight(.semibold)).foregroundStyle(Theme.need).accessibilityHidden(true)
            Text(Self.text(scope)).font(Typo.footnote).foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Space.s)
            ActionPill(title: T("Cancel", table: "App"), action: cancel)
        }
        .padding(.leading, Space.l).padding(.trailing, Space.s).padding(.vertical, Space.s)
        .glass(Radius.card)
        .frame(maxWidth: Layout.column)
        .padding(.horizontal, Layout.gutter).padding(.top, Space.s)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .onAppear { AccessibilityNotification.Announcement(Self.text(scope)).post() }
    }
}
