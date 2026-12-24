import PippaCore
import SwiftUI

/// A list of an answer. "- [ ]" is a box to tick; the tick stays with the conversation. Below a checklist: how far it
/// is, and handing the open items to Reminders.
struct MarkdownList: View {
    var items: [RenderedBlock.ListItem]
    var ordered: Bool
    var style: MarkdownStyle
    @Environment(\.answer) private var answer

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                    if let check = item.check {
                        CheckBox(done: check.done, title: String(item.text.characters), tick: tick(check))
                    } else {
                        Text(verbatim: ordered ? "\(index + 1)." : "•").foregroundStyle(Theme.ink3).monospacedDigit()
                            .frame(minWidth: ordered ? 18 : 10, alignment: .trailing)
                    }
                    Text(item.text).lineSpacing(style.lineSpacing).fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(item.check?.done == true ? Theme.ink3 : Theme.ink)
                }
                .padding(.leading, CGFloat(item.indent) * 18)
            }
            if let answer, !answer.live, items.contains(where: { $0.check != nil }) { footer(answer) }
        }
    }

    private func tick(_ check: MarkdownBlock.Check) -> (() -> Void)? {
        guard let answer, !answer.live else { return nil }
        return { answer.chat.tick(check.index, done: !check.done, in: answer.message) }
    }

    @ViewBuilder private func footer(_ answer: AnswerContext) -> some View {
        let checks = items.filter { $0.check != nil }, open = checks.filter { $0.check?.done == false }.map(\.source)
        let remaining = Checklist.remaining(open, receipts: answer.receipts)
        HStack(spacing: Space.m) {
            Text(T("%lld of %lld done", table: "Artifacts", checks.count - open.count, checks.count))
                .font(Typo.footnote).foregroundStyle(Theme.ink3).monospacedDigit().contentTransition(.numericText())
            if answer.isAddingReminders {
                SpinRing(size: 11).padding(.horizontal, Space.s)
            } else if !remaining.isEmpty {
                GhostButton(title: T("Add to Reminders", table: "Artifacts"), symbol: "checklist") {
                    answer.chat.addReminders(open, from: answer.message)
                }
                .help(T("Adds the open items to Reminders", table: "Artifacts"))
            } else if !open.isEmpty {
                Label(T("In Reminders", table: "Artifacts"), systemImage: "checkmark").font(Typo.footnote).foregroundStyle(Theme.ink3)
            }
        }
        .frame(minHeight: 24)
        .animation(Theme.move, value: open.count)
    }
}

/// Without `tick` (the answer is still being written, or the island) it only shows.
private struct CheckBox: View {
    var done: Bool
    var title: String
    var tick: (() -> Void)?
    private let hoverState = State(initialValue: false)

    var body: some View {
        Button { tick?() } label: {
            Image(systemName: done ? "checkmark.square.fill" : "square")
                .font(.system(size: 15, weight: done ? .medium : .regular))
                .foregroundStyle(done ? Theme.accentFill : hoverState.wrappedValue ? Theme.accent : Theme.ink3)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(tick != nil)
        .onHover { hovering in withAnimation(Theme.press) { hoverState.wrappedValue = hovering && tick != nil } }
        .animation(Theme.press, value: done)
        .alignmentGuide(.firstTextBaseline) { $0[.firstTextBaseline] - 0.5 }
        .accessibilityLabel(title)
        .accessibilityValue(done ? T("Done", table: "Artifacts") : T("Open", table: "Artifacts"))
        .accessibilityAddTraits(.isToggle)
    }
}
