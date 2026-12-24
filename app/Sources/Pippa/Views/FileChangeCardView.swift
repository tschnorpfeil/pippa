import AppKit
import PippaCore
import SwiftUI

/// What Pippa changed in a text file: what is new and what is gone. The whole comparison, with line numbers and unchanged
/// stretches folded, is one click away.
struct FileChangeCardView: View {
    var card: FileChangeCard
    private let comparesState = State(initialValue: false)
    /// So many lines of each kind stand in the short list.
    private static let few = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CardHeader(symbol: "pencil.line", title: card.url.lastPathComponent, detail: card.folder)
            if card.undo != "removed" {
                let words = card.diff.words
                VStack(alignment: .leading, spacing: Space.s) {
                    list(T("New:", table: "Files"), words.new, of: card.diff.added, Theme.ok)
                    list(T("Gone:", table: "Files"), words.gone, of: card.diff.removed, Theme.bad)
                    Button(comparesState.wrappedValue ? T("Hide all changes", table: "Files") : T("Show all changes", table: "Files")) {
                        withAnimation(Theme.move) { comparesState.wrappedValue.toggle() }
                    }
                    .pippa(.quiet).font(Typo.footnote.weight(.medium))
                }
                .padding(.horizontal, Space.card).padding(.bottom, Space.m)
                if comparesState.wrappedValue { counts; diff }
            }
            FileCardActions(path: card.path, run: card.run, undo: card.undo, preview: false)
        }
        .resultCard()
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func list(_ title: String, _ lines: [String], of all: Int, _ ink: Color) -> some View {
        // A long comparison is cut: then the lines it leaves out count too.
        let more = (card.diff.cut > 0 ? all : lines.count) - Self.few
        if !lines.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                Text(title).font(Typo.callout.weight(.semibold)).foregroundStyle(ink)
                VStack(alignment: .leading, spacing: Space.xxs) {
                    ForEach(Array(lines.prefix(Self.few).enumerated()), id: \.offset) { Text($1).lineLimit(3) }
                    if more > 0 { Text(T("and %lld more", table: "Files", more)).foregroundStyle(Theme.ink3) }
                }
                .font(Typo.callout).foregroundStyle(Theme.ink)
                .textSelection(.enabled)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var counts: some View {
        HStack(spacing: Space.m) {
            Text(card.diff.added == 1 ? T("1 line added", table: "Files") : T("%lld lines added", table: "Files", card.diff.added))
                .foregroundStyle(Theme.ok)
            Text(card.diff.removed == 1 ? T("1 line removed", table: "Files") : T("%lld lines removed", table: "Files", card.diff.removed))
                .foregroundStyle(Theme.bad)
        }
        .font(Typo.footnote.monospacedDigit())
        .padding(.horizontal, Space.card).padding(.bottom, Space.s)
    }

    private var diff: some View {
        let digits = String(card.diff.rows.map { max($0.before ?? 0, $0.after ?? 0) }.max() ?? 0).count
        let gutter = CGFloat(digits) * 7.5 + 4
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(card.diff.rows.enumerated()), id: \.offset) { _, row in
                DiffLine(row: row, gutter: gutter)
            }
            if card.diff.cut > 0 {
                Text(card.diff.cut == 1 ? T("1 more changed line", table: "Files") : T("%lld more changed lines", table: "Files", card.diff.cut))
                    .font(Typo.footnote).foregroundStyle(Theme.ink3)
                    .padding(.horizontal, Space.card).padding(.vertical, Space.xs)
            }
        }
        .padding(.vertical, Space.xs)
        .background { Rectangle().fill(Theme.chatInset) }
        .textSelection(.enabled)
    }
}

private struct DiffLine: View {
    var row: LineDiff.Row
    var gutter: CGFloat

    var body: some View {
        if row.kind == .folded {
            Text(T("⋯ %lld unchanged lines", table: "Files", row.count ?? 0))
                .font(Typo.caption).foregroundStyle(Theme.ink3)
                .padding(.horizontal, Space.card).padding(.vertical, Space.xxs)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                Text(verbatim: String((row.kind == .removed ? row.before : row.after) ?? 0))
                    .foregroundStyle(Theme.ink3).frame(width: gutter, alignment: .trailing)
                // The sign carries the meaning, not only the colour.
                Text(verbatim: row.kind == .added ? "+" : row.kind == .removed ? "−" : " ")
                    .foregroundStyle(row.kind == .added ? Theme.ok : Theme.bad).frame(width: 9)
                Text(verbatim: row.text.isEmpty ? " " : row.text)
                    .foregroundStyle(row.kind == .same ? Theme.ink2 : Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .font(.system(size: 12, design: .monospaced))
            .padding(.horizontal, Space.card).padding(.vertical, 1.5)
            .background { Rectangle().fill(row.kind == .added ? Theme.okTint : row.kind == .removed ? Theme.badTint : .clear) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
        }
    }

    private var label: String {
        switch row.kind {
        case .added: T("Added line %lld: %@", table: "Files", row.after ?? 0, row.text)
        case .removed: T("Removed line %lld: %@", table: "Files", row.before ?? 0, row.text)
        default: T("Line %lld: %@", table: "Files", row.after ?? 0, row.text)
        }
    }
}
