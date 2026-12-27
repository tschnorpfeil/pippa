import PippaCore
import SwiftUI

/// The AI that answers next, by name, in the question field. The one place in the window that says so, and where it is changed.
struct AIPickerButton: View {
    @ObservedObject var setup: SetupModel
    @ObservedObject var picker: AIPickerModel = .shared
    @ObservedObject private var settings = SettingsModel.shared
    @ObservedObject private var chat = ChatModel.shared
    private let hoverState = State(initialValue: false)

    var body: some View {
        let online = setup.usesOnlineAI, lit = hoverState.wrappedValue || picker.isOpen
        let name = online ? OnlineServiceNames.modelLabel(for: settings.inferenceSettings) : AIBadge.localName(setup)
        let place = AIBadge.label(setup), full = place == name ? name : place + " · " + name
        Button { picker.isOpen ? picker.close() : picker.open() } label: {
            HStack(spacing: Space.xs) {
                if case .preparing = setup.state, !online {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: AIBadge.symbol(setup)).font(Typo.caption.weight(.medium))
                }
                Text(name).font(Typo.caption.weight(.medium)).lineLimit(1).truncationMode(.tail)
                Image(systemName: "chevron.down").font(Typo.caption.weight(.semibold)).imageScale(.small).foregroundStyle(Theme.ink3)
            }
            .foregroundStyle(lit ? Theme.ink : Theme.ink2)
            .padding(.horizontal, Space.m).frame(height: 28)
            .background(lit ? Theme.rowHover : .clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(chat.isAnswering)
        .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering } }
        .help(chat.isAnswering ? T("You can change the AI when Pippa has finished answering.", table: "Composer") : full + " (⇧⌘M)")
        .accessibilityLabel(T("AI for your next question", table: "Composer"))
        .accessibilityValue(full)
        .popover(isPresented: Binding(get: { picker.isOpen }, set: { if !$0 { picker.close() } }), arrowEdge: .top) {
            AIPickerList(picker: picker)
        }
    }
}

/// The search, the list, and where the words go with the AI in use.
struct AIPickerList: View {
    @ObservedObject var picker: AIPickerModel
    @ObservedObject private var catalog: PiProviderSettingsModel
    @ObservedObject private var settings = SettingsModel.shared
    @ObservedObject private var chat = ChatModel.shared
    @FocusState private var focused: Bool

    init(picker: AIPickerModel) { self.picker = picker; catalog = picker.catalog }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Space.m) {
                Image(systemName: "magnifyingglass").font(Typo.callout).foregroundStyle(Theme.ink3).accessibilityHidden(true)
                TextField(T("Search AIs", table: "Composer"), text: $picker.query)
                    .textFieldStyle(.plain).font(Typo.callout).foregroundStyle(Theme.ink)
                    .focused($focused)
                    .pickKeys(step: picker.step, run: { _ in picker.run() }, close: { picker.close() })
                if catalog.loading { ProgressView().controlSize(.mini).accessibilityLabel(T("Loading online AIs…", table: "Settings")) }
            }
            .padding(.horizontal, Space.xl).frame(height: 40)
            line
            if picker.sections.isEmpty {
                Text(T("No AI matches “%@”.", table: "Composer", picker.query))
                    .font(Typo.footnote).foregroundStyle(Theme.ink2).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity).padding(Space.x3)
            } else {
                PickList(sections: picker.sections, chosen: picker.chosen, choose: { picker.chosen = $0 }, run: { picker.run($0) })
                    .frame(maxHeight: 400).fixedSize(horizontal: false, vertical: true)
            }
            line
            VStack(alignment: .leading, spacing: Space.xs) {
                if let problem = picker.problem ?? catalog.problem { Text(problem).foregroundStyle(Theme.need) }
                Text(AIBadge.dataFlow(settings))
                if chat.current?.messages.isEmpty == false { Text(T("Each AI knows only what you asked it in this conversation.", table: "Composer")) }
            }
            .font(Typo.caption).foregroundStyle(Theme.ink2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Space.xl).padding(.vertical, Space.l)
        }
        .frame(width: 340)
        .onAppear { focused = true }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(T("AI for your next question", table: "Composer"))
    }

    private var line: some View { Rectangle().fill(Theme.hairline).frame(height: 1) }
}
