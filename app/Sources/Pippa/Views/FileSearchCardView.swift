import AppKit
import PippaCore
import QuickLook
import SwiftUI

/// The files a search found. Space shows the selected one in Quick Look, the arrow keys move, rows drag out.
struct FileSearchCardView: View {
    var card: FileSearchCard
    @Environment(\.fileCardChat) private var chat
    private let selectedState = State(initialValue: 0)
    private let allState = State(initialValue: false)
    private let previewState = State<URL?>(initialValue: nil)
    @FocusState private var focused: Bool

    /// The ones the answer names, else the first few.
    private static let shortList = 4

    private var shown: [FileSearchCard.Item] {
        allState.wrappedValue ? card.items : Array(card.items.prefix(card.named > 0 ? card.named : Self.shortList))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CardHeader(symbol: "magnifyingglass",
                       title: card.total == 1 ? T("1 file found", table: "Files") : T("%lld files found", table: "Files", card.total), detail: nil)
            ForEach(Array(shown.enumerated()), id: \.element.path) { index, item in
                row(item, index: index)
            }
            footer
        }
        .resultCard()
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        // The card's own focus ring: the system's would not follow its corners.
        .overlay {
            if focused {
                RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Theme.accent, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        .onKeyPress(.upArrow) { move(-1) }
        .onKeyPress(.downArrow) { move(1) }
        .onKeyPress(.space) { preview(selectedState.wrappedValue); return .handled }
        .onKeyPress(.return) { open(selectedState.wrappedValue); return .handled }
        .quickLookPreview(previewState.projectedValue, in: shown.map(\.url))
        .onChange(of: previewState.wrappedValue) { _, url in
            if let url, let index = shown.firstIndex(where: { $0.url == url }) { selectedState.wrappedValue = index }
        }
        .accessibilityElement(children: .contain)
    }

    private func row(_ item: FileSearchCard.Item, index: Int) -> some View {
        let selected = index == selectedState.wrappedValue
        return VStack(alignment: .leading, spacing: Space.s) {
            HStack(alignment: .top, spacing: Space.ml) {
                Button { select(index); preview(index) } label: {
                    NativeFileThumbnail(url: item.url, size: CGSize(width: 34, height: 42))
                }
                .buttonStyle(.plain).help(T("Quick Look", table: "Files"))
                .accessibilityLabel(T("Quick Look: %@", table: "Files", item.url.lastPathComponent))
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(verbatim: item.url.lastPathComponent)
                        .font(Typo.callout.weight(.medium)).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.middle)
                    Text(verbatim: place(item)).font(Typo.footnote).foregroundStyle(Theme.ink2).lineLimit(1).truncationMode(.middle)
                    if let passage = item.passage {
                        Text(marked(passage)).font(Typo.footnote).foregroundStyle(Theme.ink2).lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            if selected {
                HStack(spacing: Space.m) {
                    ActionPill(title: T("Quick Look", table: "Files")) { preview(index) }
                    ActionPill(title: T("Open", table: "Files")) { open(index) }
                    ActionPill(title: T("Show in Finder", table: "Files")) { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                    ActionPill(title: T("Ask about this", table: "Files")) { (chat ?? .shared).askAbout(item.url) }
                }
                .padding(.leading, 34 + Space.ml)
            }
        }
        .padding(.horizontal, Space.ml).padding(.vertical, Space.m)
        .background(selected ? Theme.fill : .clear, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { open(index) }
        .onTapGesture { select(index) }
        .draggable(item.url)
        .contextMenu {
            Button(T("Quick Look", table: "Files")) { preview(index) }
            Button(T("Open", table: "Files")) { open(index) }
            Button(T("Show in Finder", table: "Files")) { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
            Button(T("Ask about this", table: "Files")) { (chat ?? .shared).askAbout(item.url) }
        }
        .padding(.horizontal, Space.xs)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        // What a click and a double click do, and the buttons a selection brings.
        .accessibilityAction { select(index) }
        .accessibilityAction(named: Text(T("Open", table: "Files"))) { open(index) }
        .accessibilityAction(named: Text(T("Show in Finder", table: "Files"))) { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
        .accessibilityAction(named: Text(T("Quick Look", table: "Files"))) { preview(index) }
        .accessibilityAction(named: Text(T("Ask about this", table: "Files"))) { (chat ?? .shared).askAbout(item.url) }
    }

    @ViewBuilder private var footer: some View {
        HStack {
            Text(card.unlisted == 0 ? T("Found on this Mac", table: "Files")
                 : card.unlisted == 1 ? T("Found on this Mac · 1 more not listed", table: "Files")
                 : T("Found on this Mac · %lld more not listed", table: "Files", card.unlisted))
                .font(Typo.caption).foregroundStyle(Theme.ink3)
            Spacer(minLength: Space.m)
            if card.items.count > shown.count {
                ActionPill(title: T("Show %lld more", table: "Files", card.items.count - shown.count)) {
                    withAnimation(Theme.arrive) { allState.wrappedValue = true }
                }
            }
        }
        .padding(.horizontal, Space.card).padding(.top, Space.m).padding(.bottom, Space.l)
    }

    private func place(_ item: FileSearchCard.Item) -> String {
        guard let date = item.modified else { return item.folder }
        return item.folder + " · " + date.formatted(date: .abbreviated, time: .omitted)
    }

    private func marked(_ passage: String) -> AttributedString {
        var text = AttributedString(passage)
        for word in card.words {
            var from = text.startIndex
            while from < text.endIndex, let range = text[from...].range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) {
                text[range].inlinePresentationIntent = .stronglyEmphasized
                text[range].foregroundColor = Theme.ink
                text[range].backgroundColor = Theme.needTint
                from = range.upperBound
            }
        }
        return text
    }

    private func select(_ index: Int) { selectedState.wrappedValue = index; focused = true }
    private func move(_ step: Int) -> KeyPress.Result {
        let next = selectedState.wrappedValue + step
        guard shown.indices.contains(next) else { return .ignored }
        selectedState.wrappedValue = next
        return .handled
    }
    private func preview(_ index: Int) { if shown.indices.contains(index) { previewState.wrappedValue = shown[index].url } }
    private func open(_ index: Int) { if shown.indices.contains(index) { NSWorkspace.shared.open(shown[index].url) } }
}
