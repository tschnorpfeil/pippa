import PippaCore
import SwiftUI

/// Up to three steps under the latest answer, on one line; in a narrow window the line moves sideways. Its room is there from the start, so nothing moves when
/// they come; they leave when the person writes.
struct NextStepChips: View {
    static let height: CGFloat = 30

    var steps: [NextStep]
    var take: (NextStep) -> Void
    private let hiddenState = State(initialValue: Hidden())

    /// What lies past an edge.
    private struct Hidden: Equatable { var before = false, after = false }

    var body: some View {
        ZStack(alignment: .leading) {
            if !steps.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: Space.s) { ForEach(steps) { step in NextStepChip(step: step) { take(step) }.fixedSize() } }
                }
                .scrollIndicators(.never)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .onScrollGeometryChange(for: Hidden.self) {
                    Hidden(before: $0.visibleRect.minX > 1, after: $0.contentSize.width - $0.visibleRect.maxX > 1)
                } action: { _, hidden in hiddenState.wrappedValue = hidden }
                // A chip that fades out at the edge says that there are more.
                .mask {
                    HStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: hiddenState.wrappedValue.before ? 32 : 0)
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: hiddenState.wrappedValue.after ? 32 : 0)
                    }
                }
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, minHeight: Self.height, maxHeight: Self.height, alignment: .leading)
        .animation(steps.isEmpty ? Theme.leave : Theme.arrive, value: steps)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(steps.isEmpty ? "" : T("What you could do next", table: "Answers"))
    }

}

private struct NextStepChip: View {
    var step: NextStep
    var action: () -> Void
    private let hoverState = State(initialValue: false)

    private var hint: String {
        switch step.action {
        case .send: T("Asks Pippa this right away", table: "Answers")
        case .fill: T("Puts this into the message field; you send it", table: "Answers")
        case .attach: T("Adds the file to your next question", table: "Answers")
        }
    }

    var body: some View {
        let shape = Capsule(style: .circular)
        Button(action: action) {
            HStack(spacing: Space.s) {
                Image(systemName: step.symbol).font(Typo.caption.weight(.medium)).foregroundStyle(Theme.ink3)
                Text(step.title).lineLimit(1).truncationMode(.middle)
            }
            .font(Typo.footnote).foregroundStyle(hoverState.wrappedValue ? Theme.ink : Theme.ink2)
            .padding(.horizontal, Space.ml).frame(height: 28)
            .background(hoverState.wrappedValue ? Theme.fill2 : Theme.fill, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering } }
        .help(hint)
        .accessibilityHint(hint)
    }
}
