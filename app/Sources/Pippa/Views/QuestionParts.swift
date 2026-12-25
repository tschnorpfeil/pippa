import SwiftUI

/// A question's text on its surface: as tall as it is up to `maxHeight`, then it scrolls, so the buttons stay in reach
/// and nothing is cut. Until the end is in view, a fade and an arrow lie over the last line: a mail or a list of
/// recipients never looks complete before it is, even where macOS hides the scroll bar.
struct ReadToEnd<Content: View>: View {
    var maxHeight: CGFloat
    var surface: Color
    var arrow: Color
    @ViewBuilder var content: Content
    /// No `@State`: no SwiftUI macros.
    private let continues = State(initialValue: false)

    init(maxHeight: CGFloat, surface: Color, arrow: Color, @ViewBuilder content: () -> Content) {
        self.maxHeight = maxHeight
        self.surface = surface
        self.arrow = arrow
        self.content = content()
    }

    var body: some View {
        ScrollView { content.frame(maxWidth: .infinity, alignment: .leading) }
            .scrollIndicators(.visible)
            .onScrollGeometryChange(for: Bool.self) { $0.contentSize.height - $0.visibleRect.maxY > 1 } action: { _, more in continues.wrappedValue = more }
            .frame(maxHeight: maxHeight)
            .fixedSize(horizontal: false, vertical: true)
            .overlay(alignment: .bottom) { if continues.wrappedValue { MoreBelow(surface: surface, arrow: arrow) } }
    }
}

/// "There is more below" over the bottom edge of a scrolling text; clicks and VoiceOver pass through.
struct MoreBelow: View {
    var surface: Color
    var arrow: Color

    var body: some View {
        ZStack(alignment: .bottom) {
            LinearGradient(colors: [surface.opacity(0), surface], startPoint: .top, endPoint: .bottom)
                .frame(height: 40)
            Image(systemName: "chevron.down")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(arrow)
                .frame(width: 22, height: 22)
                .background(Circle().fill(arrow.opacity(0.18)))
                .background(Circle().fill(surface))
        }
        .frame(maxWidth: .infinity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The shell command behind a question, closed until the person asks for it: the sentence above says what it does.
struct CommandFold: View {
    var command: String
    var ink: Color
    var quiet: Color
    private let openState: State<Bool>

    init(command: String, ink: Color, quiet: Color, isOpen: Bool = false) {
        self.command = command
        self.ink = ink
        self.quiet = quiet
        openState = State(initialValue: isOpen)
    }

    var body: some View {
        let isOpen = openState.wrappedValue
        VStack(alignment: .leading, spacing: Space.s) {
            Button { withAnimation(Theme.move) { openState.wrappedValue.toggle() } } label: {
                HStack(spacing: Space.xs) {
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold)).frame(width: 10)
                    Text(isOpen ? T("Hide the command", table: "Views") : T("Show the command", table: "Views"))
                }
                .font(Typo.footnote).foregroundStyle(quiet).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if isOpen {
                Text(command).font(.system(size: 11, design: .monospaced)).foregroundStyle(ink).lineSpacing(2)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
