import AppKit
import PippaCore
import SwiftUI

/// "About this answer": what the latest answer read, did and checked, and how full the conversation is. Facts from
/// tool calls and Pi, never from the model's text. Which AI answered and where the data stays sits pinned at the bottom.
struct ContextPanel: View {
    @ObservedObject var chat: ChatModel
    @ObservedObject var setup: SetupModel

    private var answer: ChatMessage? { chat.current?.messages.last { $0.role == .assistant } }
    private var running: Bool { chat.isAnswering && chat.answeringID == chat.currentID }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xxl) {
                Text(T("About this answer", table: "App"))
                    .font(Typo.headline).foregroundStyle(Theme.ink)
                    .accessibilityAddTraits(.isHeader)
                if answer == nil {
                    intro
                } else {
                    facts
                }
            }
            .padding(.horizontal, Space.xl).padding(.top, 18).padding(.bottom, Space.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // The inspector already sits below the window's bar; without this the bar's height is left out a second time
        // and the panel starts ~50 pt lower than the conversation. Now its heading shares the row with the title.
        .ignoresSafeArea(.container, edges: .top)
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .background(Theme.sideTint)
    }

    /// No answer yet: what the panel will show, instead of empty sections.
    private var intro: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            Text(T("After each answer you see here what Pippa read, what she changed on your Mac and which dates she checked.", table: "App"))
                .font(Typo.footnote).foregroundStyle(Theme.ink2).lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: Space.s) {
                introRow("doc.text", T("Read", table: "App"))
                introRow("checklist", T("Changed", table: "App"))
                introRow("checkmark.circle", T("Dates checked", table: "App"))
            }
        }
    }

    private func introRow(_ symbol: String, _ title: String) -> some View {
        HStack(spacing: Space.m) {
            Image(systemName: symbol).font(Typo.caption).foregroundStyle(Theme.ink3).frame(width: 16)
            Text(title).font(Typo.footnote).foregroundStyle(Theme.ink3)
        }
    }

    @ViewBuilder private var facts: some View {
        let sources = answer?.sources ?? []
        let receipts = answer?.receipts ?? []
        if sources.isEmpty && receipts.isEmpty {
            HStack(alignment: .top, spacing: Space.m) {
                Image(systemName: running ? "ellipsis.circle" : "checkmark.circle")
                    .font(Typo.footnote)
                    .foregroundStyle(Theme.ink3)
                    .frame(width: 16)
                    .padding(.top, 1)
                    .accessibilityHidden(true)
                Text(running
                     ? T("Nothing read or changed yet.", table: "App")
                     : T("Answered directly — nothing was opened or changed on your Mac.", table: "App"))
                    .font(Typo.footnote)
                    .foregroundStyle(Theme.ink2)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            if !sources.isEmpty {
                section(T("Read", table: "App")) {
                    ForEach(sources, id: \.self) { source in
                        PanelRow(symbol: SourceChips.symbol(source.kind), title: source.name, detail: source.detail,
                                 action: source.location.isEmpty ? nil : { SourceChips.open(source) })
                        // A document too long to read at once: the answer rests on Pippa's notes, which open here.
                        if let notes = source.notes {
                            PanelRow(symbol: "note.text", title: T("Notes on %@", table: "App", source.name),
                                     detail: T("Long document, read in parts", table: "App"),
                                     action: { NSWorkspace.shared.open(URL(fileURLWithPath: notes)) })
                        }
                    }
                }
            }
            if !receipts.isEmpty {
                section(T("Changed", table: "App")) {
                    ForEach(Array(receipts.enumerated()), id: \.offset) { _, receipt in
                        PanelRow(symbol: ReceiptRow.symbol(receipt), title: ReceiptRow.title(receipt),
                                 detail: receipt.name.isEmpty ? nil : receipt.name,
                                 tint: receipt.outcome == "done" ? Theme.ok : Theme.need,
                                 action: ReceiptRow.openAction(receipt))
                    }
                }
            }
        }
        let checked = answer?.checkedDates ?? [], unsupported = answer?.unsupportedDates ?? []
        if !checked.isEmpty || !unsupported.isEmpty {
            section(T("Dates checked", table: "App")) {
                ForEach(checked, id: \.self) {
                    PanelRow(symbol: "checkmark.circle", title: $0, detail: T("In what I read", table: "App"), tint: Theme.ok)
                }
                ForEach(unsupported, id: \.self) {
                    PanelRow(symbol: "exclamationmark.triangle", title: $0, detail: T("Worked out, please check", table: "App"), tint: Theme.need)
                }
            }
        }
        if let usage = chat.current?.messages.last(where: { $0.context != nil })?.context, usage.fraction > 0.75 {
            longConversationCard
        }
    }

    private var longConversationCard: some View {
        VStack(alignment: .leading, spacing: Space.ml) {
            Text(T("This conversation is getting long. Starting a fresh one keeps Pippa fast.", table: "App"))
                .font(Typo.footnote)
                .foregroundStyle(Theme.ink2)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            ActionPill(title: T("New Conversation", table: "App")) {
                chat.newConversation()
            }
        }
        .padding(Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: 1)
        }
    }

    /// An answer keeps its recipient even when the next question will use a different AI.
    private var footer: some View {
        let online: Bool
        let label: String
        if let provider = answer?.destination {
            online = true
            label = T("AI for this answer · %@", table: "App", provider)
        } else if answer?.provenance != nil {
            online = false
            label = T("AI for this answer · On this Mac", table: "App")
        } else {
            // Older answers and PDF actions have no recorded AI recipient.
            online = setup.usesOnlineAI
            label = online ? T("Your next question goes to your selected online AI.", table: "App")
                           : T("Your next question uses the AI on this Mac.", table: "App")
        }
        return HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            Image(systemName: online ? "cloud" : "laptopcomputer").foregroundStyle(Theme.ink2)
            Text(label)
                .foregroundStyle(Theme.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(Typo.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Space.xl).padding(.vertical, Space.l)
        .background { Rectangle().fill(.bar).overlay(Theme.sideTint) }
        .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 1) }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text(title)
                .font(Typo.caption.weight(.semibold)).tracking(0.5).textCase(.uppercase)
                .foregroundStyle(Theme.ink3)
                .padding(.bottom, Space.xxs)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }
}

/// One fact in the panel; with an action it highlights on hover and shows where the click leads.
private struct PanelRow: View {
    var symbol: String
    var title: String
    var detail: String?
    var tint: Color = Theme.ink3
    var action: (() -> Void)?
    private let hoverState = State(initialValue: false)

    var body: some View {
        if let action {
            Button(action: action) { content }
                .buttonStyle(.plain)
                .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering } }
                .pointerStyle(.link)
                .help(T("Open", table: "App"))
        } else {
            content
        }
    }

    private var content: some View {
        HStack(alignment: .top, spacing: Space.m) {
            Image(systemName: symbol).font(Typo.footnote).foregroundStyle(tint).frame(width: 16).padding(.top, 1)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(Typo.footnote).foregroundStyle(Theme.ink).lineLimit(2).truncationMode(.middle)
                if let detail { Text(detail).font(Typo.caption).foregroundStyle(Theme.ink3).lineLimit(2) }
            }
            Spacer(minLength: 0)
            if action != nil {
                Image(systemName: "arrow.up.forward").font(Typo.caption.weight(.semibold)).imageScale(.small).foregroundStyle(Theme.ink3)
                    .padding(.top, 2)
                    .opacity(hoverState.wrappedValue ? 1 : 0)
            }
        }
        .padding(.horizontal, Space.s).padding(.vertical, 5)
        .background(hoverState.wrappedValue ? Theme.rowHover : .clear, in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
        .padding(.horizontal, -Space.s)
        .contentShape(Rectangle())
    }
}
