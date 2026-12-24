import PippaCore
import SwiftUI

/// The ⌘K panel over the window: a field, the list, and what the keys do.
struct PaletteView: View {
    @ObservedObject var model: PaletteModel
    @FocusState private var focused: Bool

    private var nothing: Bool { model.nothingFound }
    private var chosen: PickRow? { model.sections.rows.first { $0.id == model.chosen } }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .top) {
                // A click beside the panel closes it.
                Color.black.opacity(0.12).contentShape(Rectangle()).ignoresSafeArea()
                    .onTapGesture { model.close() }
                    .accessibilityHidden(true)
                panel
                    .frame(width: min(620, geometry.size.width - 2 * Layout.gutter))
                    .frame(maxHeight: min(480, geometry.size.height - 2 * Space.x4), alignment: .top)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, max(Space.x4, geometry.size.height * 0.12))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .onAppear { focused = true }
    }

    private var panel: some View {
        VStack(spacing: 0) {
            HStack(spacing: Space.ml) {
                Image(systemName: "magnifyingglass").font(Typo.body).foregroundStyle(Theme.ink3).accessibilityHidden(true)
                TextField(T("Conversations, actions, files, settings…", table: "Composer"), text: $model.query)
                    .textFieldStyle(.plain).font(.system(size: 16)).foregroundStyle(Theme.ink)
                    .focused($focused)
                    .pickKeys(step: model.step, run: { model.submit(other: $0); return true }, close: { model.close() })
            }
            .padding(.horizontal, Space.xl).frame(height: 52)
            Rectangle().fill(Theme.hairline).frame(height: 1)
            if nothing { empty } else {
                PickList(sections: model.sections, chosen: model.chosen, choose: { model.chosen = $0 }, run: { model.run($0) })
            }
            Rectangle().fill(Theme.hairline).frame(height: 1)
            hints
        }
        .raised(Radius.panel, lifted: true)
        .shadow(color: .black.opacity(0.18), radius: 32, y: 12)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(T("Go to Anything", table: "Composer"))
        .accessibilityAddTraits(.isModal)
    }

    private var empty: some View {
        VStack(spacing: Space.l) {
            Text(T("Nothing here matches “%@”.", table: "Composer", Mention.line(model.answered)))
                .font(Typo.callout).foregroundStyle(Theme.ink2).lineLimit(2).multilineTextAlignment(.center)
            ActionPill(title: T("Ask Pippa", table: "App"), primary: true) { model.ask() }
        }
        .padding(.horizontal, Space.x3).padding(.vertical, Space.x4)
        .frame(maxWidth: .infinity)
    }

    private var hints: some View {
        HStack(spacing: Space.xl) {
            hint("↑↓", T("Choose", table: "Composer"))
            hint("↩", nothing ? T("Ask Pippa", table: "App") : T("Open", table: "App"))
            if let other = chosen?.other, !nothing { hint("⌘↩", other.title) }
            Spacer(minLength: 0)
            hint("esc", T("Close", table: "App"))
        }
        .padding(.horizontal, Space.xl).frame(height: 32)
        .accessibilityHidden(true)
    }

    private func hint(_ keys: String, _ title: String) -> some View {
        HStack(spacing: Space.xs) {
            Text(verbatim: keys).font(Typo.caption.weight(.semibold)).foregroundStyle(Theme.ink2)
            Text(title).font(Typo.caption).foregroundStyle(Theme.ink3)
        }
        .lineLimit(1).fixedSize()
    }
}

extension View {
    /// Arrows, Return, ⌘Return and Escape for a field with a list under it. While an input method composes a letter,
    /// the keys are its own. `run`: `false` leaves Return to the field.
    func pickKeys(active: Bool = true, step: @escaping (Int) -> Void, run: @escaping (_ other: Bool) -> Bool, close: @escaping () -> Void) -> some View {
        onKeyPress(phases: [.down, .repeat]) { press in
            guard active, NSTextView.typing?.hasMarkedText() != true else { return .ignored }
            switch press.key {
            case .upArrow where press.modifiers.isDisjoint(with: [.command, .option, .shift]): step(-1)
            case .downArrow where press.modifiers.isDisjoint(with: [.command, .option, .shift]): step(1)
            case .return where press.modifiers.isDisjoint(with: [.option, .shift]): return run(press.modifiers.contains(.command)) ? .handled : .ignored
            case .escape: close()
            default: return .ignored
            }
            return .handled
        }
    }
}

extension NSTextView {
    /// The text the person types in now.
    static var typing: NSTextView? { (NSApp.keyWindow ?? NSApp.windows.first(where: \.isKeyWindow))?.firstResponder as? NSTextView }
}

/// ⌘K lies over the window: what is under it has no shortcuts, or ⌘Return would send a half-written question.
private struct UnderPaletteKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    var underPalette: Bool {
        get { self[UnderPaletteKey.self] }
        set { self[UnderPaletteKey.self] = newValue }
    }
}
