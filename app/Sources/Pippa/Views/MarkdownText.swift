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
    /// A `live` answer keeps room for the words to come. Not while a question stands right below it.
    var reserves = true
    /// Where the words of a `live` answer come from.
    var words: LiveWords?
    /// The answer this is, for what a selected passage can become.
    var message: UUID?
    private let renderState = State(initialValue: MarkdownRender())

    var body: some View {
        if style.island {
            VStack(alignment: .leading, spacing: style.blockSpacing) {
                ForEach(renderState.wrappedValue.blocks(for: text, style: style, live: live)) { block in
                    MarkdownBlockView(block: block, style: style).equatable()
                }
            }
            .font(style.body)
            .foregroundStyle(Theme.ink)
            .textSelection(.enabled)
        } else {
            AnswerBody(text: text, highlights: highlights, style: style, live: live, reserves: reserves, words: words, message: message)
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
        case list([ListItem], ordered: Bool)
        case quote(AttributedString)
        case code(String)
        case artifact(Artifact, ChartSpec?)
        case drawing(Artifact.Kind)
        case draft(Artifact)
        case table(RenderedTable)
        case rule
    }

    struct ListItem {
        var text: AttributedString
        /// As written, for what leaves the list (Reminders).
        var source: String
        var indent: Int
        var check: MarkdownBlock.Check?
    }

    let id: Int
    let stamp: Int
    let content: Content

    static func == (a: RenderedBlock, b: RenderedBlock) -> Bool { a.id == b.id && a.stamp == b.stamp }
}

/// Keeps one message's styled blocks between redraws. A block is styled again only when it has changed: a tick or a
/// corrected draft leaves the others alone, and a table that grows keeps the rows it has.
@MainActor
final class MarkdownRender {
    private var stream = MarkdownStream()
    private var rendered: [Int: (source: MarkdownBlock, live: Bool, block: RenderedBlock)] = [:]
    /// What came out for this text the last time: a window is drawn far more often than its answers change.
    private var last: (text: String, live: Bool, blocks: [RenderedBlock])?
    private var decimalComma: Bool?
    private var nextStamp = 0
    var style: MarkdownStyle?

    /// `live`: more of the text is coming.
    func blocks(for text: String, style: MarkdownStyle, live: Bool = false) -> [RenderedBlock] {
        if let last, last.live == live, last.text == text { return last.blocks }
        self.style = style
        stream.update(text)
        let closed = stream.closed.count, all = stream.blocks
        if !live { readNumbers(in: all) }
        let blocks = all.enumerated().map { block($1, id: $0, live: live && $0 >= closed) }
        last = (text, live, blocks)
        return blocks
    }

    /// `live`: the block is still being written.
    func block(_ block: MarkdownBlock, id: Int, live: Bool) -> RenderedBlock {
        if let known = rendered[id], known.live == live, known.source == block { return known.block }
        let new = render(block, id: id, live: live)
        rendered[id] = (block, live, new)
        return new
    }

    /// The finished answer says how it writes its numbers: every table in it is read that way.
    func readNumbers(in blocks: [MarkdownBlock]) {
        guard blocks.contains(where: { if case .table = $0 { true } else { false } }) else { return }
        RenderedTable.readForCheck?()
        let comma = NumberConvention.decimalComma(in: blocks)
        guard comma != decimalComma else { return }
        decimalComma = comma
        for (id, known) in rendered {
            guard case .table(let table) = known.block.content else { continue }
            nextStamp += 1
            table.decimalComma = comma
            rendered[id]?.block = RenderedBlock(id: id, stamp: nextStamp, content: known.block.content)
        }
    }

    private func render(_ block: MarkdownBlock, id: Int, live: Bool) -> RenderedBlock {
        nextStamp += 1
        let content: RenderedBlock.Content
        let body = style?.body.weight(.medium)
        func styled(_ text: String, code: Font?) -> AttributedString { Self.plainCode(MarkdownText.inline(text), font: code) }
        switch block {
        case .paragraph(let text): content = .paragraph(styled(text, code: body))
        case .heading(let level, let text): content = .heading(level, styled(text, code: nil))
        case .list(let items, let ordered): content = .list(items.map { .init(text: styled($0.text, code: body), source: $0.text, indent: $0.indent, check: $0.check) }, ordered: ordered)
        case .quote(let text): content = .quote(styled(text, code: body))
        case .code(let text): content = .code(text)
        // A draft is text: it is read while it is written.
        case .artifact(let artifact) where artifact.kind == .draft: content = .draft(artifact)
        case .artifact(let artifact) where !artifact.complete: content = live ? .drawing(artifact.kind) : .code(artifact.source)
        case .artifact(let artifact) where artifact.kind == .chart:
            // Numbers that do not add up are shown as they came.
            content = ChartSpec(json: artifact.source).map { .artifact(artifact, $0) } ?? .code(artifact.source)
        case .artifact(let artifact): content = .artifact(artifact, nil)
        case .table(let header, let rows):
            var before: RenderedTable?
            if case .table(let table) = rendered[id]?.block.content { before = table }
            let table = RenderedTable(header: header, rows: rows, island: style?.island == true, reusing: before, isGrowing: live)
            table.decimalComma = decimalComma
            content = .table(table)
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
            MarkdownList(items: items, ordered: ordered, style: style)
        case .quote(let text):
            HStack(spacing: Space.ml) {
                RoundedRectangle(cornerRadius: 1.5).fill(Theme.fill3).frame(width: 3)
                Text(text).foregroundStyle(Theme.ink2).lineSpacing(style.lineSpacing).fixedSize(horizontal: false, vertical: true)
            }
        case .code(let text):
            CodeBlock(model: CodeBlock.model(text), font: style.island ? style.code : nil).id(text)
        case .artifact(let artifact, let chart):
            // Another picture is another view: the web view loads its page once.
            ArtifactView(artifact: artifact, chart: chart, style: style, block: block.id).id(artifact.source)
        case .draft(let artifact):
            DraftCardView(artifact: artifact, block: block.id, island: style.island)
        case .drawing(let kind):
            ArtifactPlaceholder(kind: kind, style: style)
        case .table(let table):
            AnswerTable(table: table, block: block.id, island: style.island)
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
