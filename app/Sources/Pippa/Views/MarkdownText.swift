import AppKit
import PippaCore
import SwiftUI

/// An answer's Markdown. In the chat its words are one selectable text per run of paragraphs (`AnswerTextView`), with
/// tables, code and pictures between them, and it can come in live (`AnswerFlow`). Pippa Island shows finished answers
/// only, block by block in her own type.
struct MarkdownText: View {
    var text: String
    /// Marked in the text: dates the model worked out itself (`DateEvidence`).
    var highlights: [String] = []
    /// Sizes and spacing: the chat's reading text, or the smaller rounded text of Pippa Island.
    var style: MarkdownStyle = .chat
    /// More of the answer is still coming: a picture without its end is announced, not shown as code.
    var live = false
    /// Where the words of a `live` answer come from.
    var words: LiveWords?
    /// The answer this is, for what a selected passage can become.
    var message: UUID?
    private let renderState = State(initialValue: MarkdownRender())

    var body: some View {
        if style.island {
            VStack(alignment: .leading, spacing: style.blockSpacing) {
                ForEach(renderState.wrappedValue.blocks(for: text, style: style)) { block in
                    MarkdownBlockView(block: block, style: style).equatable()
                }
            }
            .font(style.body)
            .foregroundStyle(Theme.ink)
            .textSelection(.enabled)
        } else {
            AnswerBody(text: text, highlights: highlights, style: style, live: live, words: words, message: message)
        }
    }

    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

/// The type of an answer. A constant per surface, so blocks never compare it.
struct MarkdownStyle {
    var body: Font
    var heading: (Int) -> Font
    var code: Font
    var cell: Font
    /// Extra space between the lines of a paragraph.
    var lineSpacing: CGFloat
    /// Between paragraphs, lists, tables and code.
    var blockSpacing: CGFloat
    /// Added above a heading on top of `blockSpacing`, so a heading sits closer to the text it starts.
    var headingSpace: CGFloat = Space.xs
    var island = false

    @MainActor static let chat = MarkdownStyle(body: Typo.body, heading: Typo.heading, code: Typo.code, cell: Typo.callout,
                                               lineSpacing: Typo.reading, blockSpacing: Space.l, headingSpace: Space.m)
    /// Pippa Island: one size, SF Pro Rounded; headings differ by weight only, the panel is 380 pt wide.
    @MainActor static let island = MarkdownStyle(body: .system(size: 13, design: .rounded),
                                                 heading: { _ in .system(size: 13, weight: .semibold, design: .rounded) },
                                                 code: .system(size: 12, design: .monospaced),
                                                 cell: .system(size: 12, design: .rounded),
                                                 lineSpacing: 3, blockSpacing: Space.ml, island: true)
}

/// One block with its inline Markdown already styled. `stamp` changes whenever its content does, so comparing two is
/// cheap: a finished block keeps its stamp for good.
struct RenderedBlock: Identifiable, Equatable {
    enum Content {
        case paragraph(AttributedString)
        case heading(Int, AttributedString)
        case list([(text: AttributedString, indent: Int)], ordered: Bool)
        case quote(AttributedString)
        case code(String)
        case artifact(Artifact, ChartSpec?)
        case drawing(Artifact.Kind)
        case draft(DraftText)
        case table([AttributedString], [[AttributedString]], numeric: [Bool])
        case rule
    }

    let id: Int
    let stamp: Int
    let content: Content

    static func == (a: RenderedBlock, b: RenderedBlock) -> Bool { a.id == b.id && a.stamp == b.stamp }
}

/// Keeps one message's styled blocks between redraws.
@MainActor
final class MarkdownRender {
    private var stream = MarkdownStream()
    private var restarts = 0
    private var rendered: [Int: (source: MarkdownBlock, live: Bool, block: RenderedBlock)] = [:]
    private var nextStamp = 0
    var style: MarkdownStyle?

    init(style: MarkdownStyle? = nil) { self.style = style }

    func blocks(for text: String, style: MarkdownStyle) -> [RenderedBlock] {
        self.style = style
        stream.update(text)
        if stream.restarts != restarts { restarts = stream.restarts; rendered = [:] }
        return stream.blocks.enumerated().map { block($1, id: $0, live: false) }
    }

    /// Styled again only when the block has changed.
    func block(_ block: MarkdownBlock, id: Int, live: Bool) -> RenderedBlock {
        if let known = rendered[id], known.live == live, known.source == block { return known.block }
        let new = render(block, id: id, live: live)
        rendered[id] = (block, live, new)
        return new
    }

    private func render(_ block: MarkdownBlock, id: Int, live: Bool) -> RenderedBlock {
        nextStamp += 1
        let content: RenderedBlock.Content
        let body = style?.body.weight(.medium), cell = style?.cell.weight(.medium)
        func styled(_ text: String, code: Font?) -> AttributedString { Self.plainCode(MarkdownText.inline(text), font: code) }
        switch block {
        case .paragraph(let text): content = .paragraph(styled(text, code: body))
        case .heading(let level, let text): content = .heading(level, styled(text, code: nil))
        case .list(let items, let ordered): content = .list(items.map { (styled($0.text, code: body), $0.indent) }, ordered: ordered)
        case .quote(let text): content = .quote(styled(text, code: body))
        case .code(let text): content = .code(text)
        // A draft is text: it is read while it is written.
        case .artifact(let artifact) where artifact.kind == .draft: content = .draft(DraftText(artifact.source))
        case .artifact(let artifact) where !artifact.complete: content = live ? .drawing(artifact.kind) : .code(artifact.source)
        case .artifact(let artifact) where artifact.kind == .chart:
            // Numbers that do not add up are shown as they came.
            content = ChartSpec(json: artifact.source).map { .artifact(artifact, $0) } ?? .code(artifact.source)
        case .artifact(let artifact): content = .artifact(artifact, nil)
        case .table(let header, let rows):
            content = .table(header.map { styled($0, code: cell) }, rows.map { $0.map { styled($0, code: cell) } },
                             numeric: header.indices.map { MarkdownTable.isNumeric(column: $0, in: rows) })
        case .rule: content = .rule
        }
        return RenderedBlock(id: id, stamp: nextStamp, content: content)
    }

    /// Inline code reads as part of the sentence: the surrounding font at medium weight, never monospaced or boxed.
    /// `font` `nil` keeps the font around it (a heading, already semibold).
    static func plainCode(_ text: AttributedString, font: Font?) -> AttributedString {
        var result = text
        let ranges = result.runs.filter { $0.inlinePresentationIntent?.contains(.code) == true }.map(\.range)
        for range in ranges {
            result[range].inlinePresentationIntent?.remove(.code)
            if let font { result[range].font = font }
        }
        return result
    }
}

struct MarkdownBlockView: View, Equatable {
    var block: RenderedBlock
    var style: MarkdownStyle

    nonisolated static func == (a: MarkdownBlockView, b: MarkdownBlockView) -> Bool { a.block == b.block }

    var body: some View {
        switch block.content {
        case .paragraph(let text):
            Text(text).lineSpacing(style.lineSpacing).fixedSize(horizontal: false, vertical: true)
        case .heading(let level, let text):
            Text(text).font(style.heading(level)).padding(.top, style.headingSpace)
        case .list(let items, let ordered):
            VStack(alignment: .leading, spacing: Space.s) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                        Text(verbatim: ordered ? "\(index + 1)." : "•").foregroundStyle(Theme.ink3).monospacedDigit()
                            .frame(minWidth: ordered ? 18 : 10, alignment: .trailing)
                        Text(item.text).lineSpacing(style.lineSpacing).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, CGFloat(item.indent) * 18)
                }
            }
        case .quote(let text):
            HStack(spacing: Space.ml) {
                RoundedRectangle(cornerRadius: 1.5).fill(Theme.fill3).frame(width: 3)
                Text(text).foregroundStyle(Theme.ink2).lineSpacing(style.lineSpacing).fixedSize(horizontal: false, vertical: true)
            }
        case .code(let text):
            CodeBlock(model: CodeBlock.model(text), font: style.island ? style.code : nil).id(text)
        case .artifact(let artifact, let chart):
            // Another picture is another view: the web view loads its page once.
            ArtifactView(artifact: artifact, chart: chart, style: style).id(artifact.source)
        case .draft(let draft):
            MailDraftCardView(text: draft, island: style.island)
        case .drawing(let kind):
            ArtifactPlaceholder(kind: kind, style: style)
        case .table(let header, let rows, let numeric):
            MarkdownTable(header: header, rows: rows, numeric: numeric, font: style.cell)
        case .rule:
            Divider()
        }
    }
}

/// Code in a neutral inset with a hairline; Copy floats over its corner on hover.
struct CodeBlock: View {
    var model: AnswerTextModel
    /// Pippa Island's own type.
    var font: Font?
    private let hoverState = State(initialValue: false)
    private let copiedState = State(initialValue: false)

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
        let copied = copiedState.wrappedValue
        ScrollView(.horizontal, showsIndicators: false) {
            Group {
                if let font { Text(model.storage.string).font(font).foregroundStyle(Theme.ink).lineSpacing(3) } else { AnswerText(model: model) }
            }
            .padding(.horizontal, Space.l).padding(.vertical, Space.ml)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.chatInset, in: shape)
        .overlay { shape.strokeBorder(Theme.hairline, lineWidth: 1) }
        .overlay(alignment: .topTrailing) {
            Button { CopyButton.copy(model.storage.string, flag: copiedState) } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(Typo.caption.weight(.medium)).foregroundStyle(Theme.ink2)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 26, height: 26)
                    .glass(Radius.row, interactive: true)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(Space.s)
            .opacity(hoverState.wrappedValue || copied ? 1 : 0)
            .allowsHitTesting(hoverState.wrappedValue)
            .help(copied ? T("Copied", table: "App") : T("Copy", table: "App"))
            .accessibilityLabel(T("Copy", table: "App"))
        }
        .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering } }
    }

    /// Code in its own right: an artifact that could not be drawn shows its source.
    static func model(_ text: String) -> AnswerTextModel {
        let model = AnswerTextModel(id: 0, wraps: false)
        model.set(closed: AnswerTextStyle.code(text), open: NSAttributedString(), born: nil)
        return model
    }
}

/// A table in a hairline frame: a quiet tinted head, every other row softly filled so long rows stay easy to follow,
/// and columns of amounts or percentages set flush right with digits of equal width, so they line up.
struct MarkdownTable: View {
    var header: [AttributedString]
    var rows: [[AttributedString]]
    var numeric: [Bool]
    var font: Font = Typo.callout

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(Array(header.enumerated()), id: \.offset) { column, text in
                        cell(text, head: true, trailing: numeric[column])
                    }
                }
                .background(Theme.chatInset)
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    Rectangle().fill(Theme.hairline).frame(height: 1).gridCellUnsizedAxes(.horizontal)
                    GridRow {
                        ForEach(0..<header.count, id: \.self) { column in
                            cell(column < row.count ? row[column] : AttributedString(), head: false, trailing: numeric[column])
                        }
                    }
                    .background(index % 2 == 1 ? Theme.chatInset.opacity(0.5) : .clear)
                }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(Theme.hairline, lineWidth: 1))
        }
    }

    /// The head is quieter than the cells: medium weight in the secondary ink.
    private func cell(_ text: AttributedString, head: Bool, trailing: Bool) -> some View {
        Text(text).font(head ? font.weight(.medium) : font)
            .foregroundStyle(head ? Theme.ink2 : Theme.ink)
            .monospacedDigit()
            .multilineTextAlignment(trailing ? .trailing : .leading)
            .padding(.horizontal, Space.l).padding(.vertical, 7)
            .frame(maxWidth: 280, alignment: trailing ? .trailing : .leading)
            .gridColumnAlignment(trailing ? .trailing : .leading)
    }

    /// Every filled cell of the column is a number: "184,37 €", "62 %", "−3", "1.200". Dates stay left (they read as text).
    static func isNumeric(column: Int, in rows: [[String]]) -> Bool {
        let cells = rows.compactMap { column < $0.count ? $0[column] : nil }
            .map { $0.replacingOccurrences(of: "*", with: "").trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != "–" && $0 != "-" }
        guard !cells.isEmpty else { return false }
        let allowed = CharacterSet(charactersIn: "0123456789.,+-−%€$£¥ \u{00A0}\u{202F}")
        return cells.allSatisfy { cell in
            cell.rangeOfCharacter(from: .decimalDigits) != nil && cell.unicodeScalars.allSatisfy { allowed.contains($0) }
        }
    }
}
