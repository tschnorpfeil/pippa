import AppKit
import PippaCore
import SwiftUI

/// A document Pippa saved: thumbnail, name, where it is, with Open, Show in Finder and Undo. It drags out as the file.
struct SavedDocumentCardView: View {
    var card: SavedDocumentCard

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Space.l) {
                NativeFilePreviewButton(url: card.url) {
                    NativeFileThumbnail(url: card.url, size: CGSize(width: 44, height: 56))
                        .overlay(RoundedRectangle(cornerRadius: Radius.row).strokeBorder(Theme.hairline, lineWidth: 1))
                }
                .disabled(card.undo == "removed")
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(verbatim: card.url.lastPathComponent)
                        .font(Typo.callout.weight(.semibold)).foregroundStyle(Theme.ink)
                        .lineLimit(2).truncationMode(.middle)
                        .strikethrough(card.undo == "removed", color: Theme.ink3)
                    Text(verbatim: detail).font(Typo.footnote).foregroundStyle(Theme.ink2).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Space.card).padding(.top, Space.l).padding(.bottom, Space.s)
            .contentShape(Rectangle())
            .draggable(card.url)
            FileCardActions(path: card.path, run: card.run, undo: card.undo, preview: true)
        }
        .resultCard()
        .accessibilityElement(children: .contain)
    }

    private var detail: String {
        var parts = [T("Saved in %@", table: "Files", card.folder)]
        if let pages = card.pages { parts.append(pages == 1 ? T("1 page", table: "Files") : T("%lld pages", table: "Files", pages)) }
        if let rows = card.rows { parts.append(rows == 1 ? T("1 row", table: "Files") : T("%lld rows", table: "Files", rows)) }
        parts.append(ByteCountFormatter.string(fromByteCount: card.bytes, countStyle: .file))
        return parts.joined(separator: " · ")
    }
}

/// The last line of a card about one file Pippa wrote.
struct FileCardActions: View {
    var path: String
    var run: UUID
    var undo: String?
    /// A finished document offers Open; a changed file is looked at in Finder.
    var preview: Bool
    @Environment(\.fileCardChat) private var chat
    private let workingState = State(initialValue: false)

    var body: some View {
        let url = URL(fileURLWithPath: path)
        HStack(spacing: Space.m) {
            if let note = Self.note(undo, isNew: preview) {
                Label(note, systemImage: undo == "removed" ? "arrow.uturn.backward" : "exclamationmark.triangle")
                    .font(Typo.footnote).foregroundStyle(undo == "removed" ? Theme.ink2 : Theme.need)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if undo == nil {
                if workingState.wrappedValue { ProgressView().controlSize(.small) }
                else {
                    ActionPill(title: T("Undo", table: "Files")) {
                        workingState.wrappedValue = true
                        (chat ?? .shared).undoFile(card: path, run: run)
                    }
                }
            }
            if undo != "removed" {
                if preview { ActionPill(title: T("Open", table: "Files")) { NSWorkspace.shared.open(url) } }
                ActionPill(title: T("Show in Finder", table: "Files")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        }
        .padding(.horizontal, Space.card).padding(.vertical, Space.ml)
        .onChange(of: undo) { workingState.wrappedValue = false }
    }

    /// How Undo ended, on the card and said aloud by VoiceOver. `isNew`: Pippa made the file, so it goes to the Trash.
    static func note(_ undo: String?, isNew: Bool) -> String? {
        switch undo {
        case "removed": isNew ? T("Moved to the Trash", table: "Files") : T("Change undone", table: "Files")
        case "changed": T("Not undone: it was changed since, so it stays.", table: "Files")
        case "partly": T("Last change undone. An earlier one stays, because you saved the file in between.", table: "Files")
        case "failed": T("Not undone: that didn’t work.", table: "Files")
        default: nil
        }
    }
}

private struct FileCardChatKey: EnvironmentKey { static var defaultValue: ChatModel? { nil } }

extension EnvironmentValues {
    /// The conversation a file card belongs to; `nil`: the app's own (`ChatModel.shared`).
    var fileCardChat: ChatModel? {
        get { self[FileCardChatKey.self] }
        set { self[FileCardChatKey.self] = newValue }
    }
}
