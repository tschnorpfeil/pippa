import AppKit
import PippaCore
import SwiftUI

/// Native file preparation evidence, with a preview and explicit actions for the finished files.
struct PreparedFilesCardView: View {
    var card: PreparedFilesCard

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            CardHeader(symbol: "doc.richtext", title: T("Your PDF is ready", table: "App"),
                       detail: T("%lld pages · %@", table: "App", card.pageCount,
                                 ByteCountFormatter.string(fromByteCount: card.totalBytes, countStyle: .file)))
            ForEach(card.files, id: \.self) { file in
                PreparedFileRow(file: file)
            }
            if !card.note.isEmpty {
                Text(card.note).font(Typo.footnote).foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Space.card)
            }
            Spacer().frame(height: Space.xxs)
        }
        .resultCard()
        .accessibilityElement(children: .contain)
    }
}

private struct PreparedFileRow: View {
    var file: URL

    /// Thumbnail and name open the preview. The two actions sit beside them, or below in a narrow conversation.
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.l) {
                // Ideal: what the name needs at least before the actions may stay beside it.
                preview.frame(minWidth: 0, idealWidth: 220, maxWidth: .infinity, alignment: .leading)
                actions
            }
            VStack(alignment: .leading, spacing: Space.m) {
                preview
                HStack(spacing: Space.m) { actions }
            }
        }
        .padding(.horizontal, Space.card)
        .padding(.bottom, Space.s)
    }

    private var preview: some View {
        NativeFilePreviewButton(url: file) {
            HStack(spacing: Space.l) {
                NativeFileThumbnail(url: file, size: CGSize(width: 44, height: 56))
                    .clipShape(RoundedRectangle(cornerRadius: Radius.row))
                    .overlay(RoundedRectangle(cornerRadius: Radius.row).strokeBorder(Theme.hairline, lineWidth: 1))
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(verbatim: file.lastPathComponent)
                        .font(Typo.callout.weight(.medium)).foregroundStyle(Theme.ink)
                        .lineLimit(2).truncationMode(.middle)
                    Text(T("Preview", table: "App"))
                        .font(Typo.footnote).foregroundStyle(Theme.accent)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
    }

    @ViewBuilder private var actions: some View {
        ActionPill(title: T("Open", table: "App")) { NSWorkspace.shared.open(file) }
        ActionPill(title: T("Show in Finder", table: "App")) {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        }
    }
}
