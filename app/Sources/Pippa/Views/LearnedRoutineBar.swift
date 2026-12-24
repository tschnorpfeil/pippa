import PippaCore
import SwiftUI

/// "You keep asking this": one quiet line above the composer, once per question, with the usual time already filled in.
struct LearnedRoutineBar: View {
    @ObservedObject var chat: ChatModel
    @ObservedObject private var today = TodayModel.shared
    @Environment(\.openRoutineEditor) private var openRoutineEditor

    var body: some View {
        let offer = today.offer.flatMap { $0.conversation == chat.currentID && !chat.isAnswering ? $0 : nil }
        Group {
            if let offer { bar(offer).transition(.move(edge: .bottom).combined(with: .opacity)) }
        }
        .animation(Theme.arrive, value: offer)
    }

    private func bar(_ offer: TodayModel.RoutineOffer) -> some View {
        HStack(spacing: Space.m) {
            Image(systemName: "repeat")
                .font(Typo.caption.weight(.semibold)).foregroundStyle(Theme.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(T("You asked this on three days. Should Pippa bring the question back regularly? One click asks it.", table: "Today"))
                    .font(Typo.footnote).foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text(ProactiveTrigger.schedule(offer.schedule).humanSummary(language: RoutineUI.language))
                    .font(Typo.caption).foregroundStyle(Theme.ink2).monospacedDigit().lineLimit(1)
            }
            Spacer(minLength: Space.s)
            ActionPill(title: T("Make It a Routine…", table: "Today")) {
                openRoutineEditor(.learned(offer.question, offer.schedule))
                today.closeOffer()
            }
            ActionPill(title: T("No Thanks", table: "Today")) { withAnimation(Theme.leave) { today.closeOffer() } }
                .help(T("Pippa won’t offer this question again", table: "Today"))
        }
        .padding(.horizontal, Space.l).padding(.vertical, Space.m)
        .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1) }
        .padding(.bottom, Space.s)
        .accessibilityElement(children: .contain)
    }
}
