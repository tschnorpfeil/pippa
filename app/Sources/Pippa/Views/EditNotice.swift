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
        return scope.keepsChanges ? what + " " + T("What Pippa changed on your Mac stays.", table: "Answers") : what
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

/// Over the conversation while an answer is read aloud: Stop stays in sight, wherever the reader scrolls.
struct ReadingPill: View {
    var stop: () -> Void
    private let hoverState = State(initialValue: false)

    init(stop: @escaping () -> Void) { self.stop = stop }

    var body: some View {
        Button(action: stop) {
            HStack(spacing: Space.s) {
                Image(systemName: "speaker.wave.2.fill").font(Typo.caption).foregroundStyle(Theme.ink2)
                Text(T("Reading aloud", table: "Answers")).foregroundStyle(Theme.ink2)
                Rectangle().fill(Theme.hairline).frame(width: 1, height: 14)
                Image(systemName: "stop.fill").font(Typo.caption.weight(.bold)).foregroundStyle(Theme.ink)
                Text(T("Stop", table: "App")).fontWeight(.medium).foregroundStyle(Theme.ink)
            }
            .font(Typo.footnote)
            .padding(.horizontal, Space.l).frame(height: 32)
            .glass(16, interactive: true, lifted: hoverState.wrappedValue)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering } }
        .help(T("Stop reading aloud", table: "Answers"))
        .accessibilityLabel(T("Stop reading aloud", table: "Answers"))
    }
}
