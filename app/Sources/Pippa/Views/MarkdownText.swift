import AppKit
import PippaCore
import SwiftUI

/// The answer's Markdown as blocks (`MarkdownBlock`). While the answer streams in, only the block still being written
/// is parsed and styled again; finished blocks keep their styled text and SwiftUI skips them.
struct MarkdownText: View {
    var text: String
    /// Marked in the text: dates the model worked out itself (`DateEvidence`).
    var highlights: [String] = []
    /// Sizes and spacing: the chat's reading text, or the smaller rounded text of Pippa Island.
    var style: MarkdownStyle = .chat
    /// More of the answer is still coming: a picture without its end is announced, not shown as code.
    var live = false
    private let renderState = State(initialValue: MarkdownRender())

    var body: some View {
        VStack(alignment: .leading, spacing: style.blockSpacing) {
            ForEach(renderState.wrappedValue.blocks(for: text, highlights: highlights, style: style, live: live)) { block in
                MarkdownBlockView(block: block, style: style).equatable()
            }
        }
        .font(style.body)
        .foregroundStyle(Theme.ink)
        .textSelection(.enabled)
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

/// Keeps one message's parser and its styled blocks between redraws.
@MainActor
final class MarkdownRender {
    private var stream = MarkdownStream()
    private var restarts = 0
    private var highlights: [String] = []
    private var live = false
    private var closed: [RenderedBlock] = []
    private var closedSource: [MarkdownBlock] = []
    private var decimalComma: Bool?
    private var openSource: [MarkdownBlock] = []
    private var open: [RenderedBlock] = []
    private var nextStamp = 0

    private var style: MarkdownStyle?
    /// What came out for this text the last time: a window is drawn far more often than its answers change.
    private var last: (text: String, live: Bool, blocks: [RenderedBlock])?

    func blocks(for text: String, highlights: [String], style: MarkdownStyle, live: Bool) -> [RenderedBlock] {
        if let last, last.live == live, highlights == self.highlights, last.text == text { return last.blocks }
        self.style = style
        stream.update(text)
        // A tick or a corrected draft changes one block of a finished answer: the others keep what they have.
        var before: [(source: MarkdownBlock, block: RenderedBlock)] = []
        if highlights != self.highlights || stream.restarts != restarts {
            if highlights == self.highlights { before = Array(zip(closedSource + openSource, closed + open)) }
            self.highlights = highlights
            restarts = stream.restarts
            closed = []; closedSource = []
            openSource = []
            open = []
        }
        func make(_ block: MarkdownBlock, id: Int, growing: Bool = false) -> RenderedBlock {
            before.indices.contains(id) && before[id].source == block ? before[id].block : render(block, id: id, growing: growing)
        }
        for index in closed.count..<stream.closed.count {
            closed.append(make(stream.closed[index], id: index))
            closedSource.append(stream.closed[index])
        }
        if stream.open != openSource || live != self.live || open.first.map({ $0.id != closed.count }) == true {
            if live != self.live { before = [] }
            openSource = stream.open
            self.live = live
            open = stream.open.enumerated().map { make($1, id: closed.count + $0, growing: live) }
        }
        if !live { readNumbers() }
        last = (text, live, closed + open)
        return closed + open
    }

    /// The finished answer says how it writes its numbers: every table in it is read that way.
    private func readNumbers() {
        let tables = (closed + open).compactMap { block -> RenderedTable? in if case .table(let table) = block.content { table } else { nil } }
        guard !tables.isEmpty else { return }
        RenderedTable.readForCheck?()
        let comma = NumberConvention.decimalComma(in: stream.blocks)
        guard comma != decimalComma || tables.contains(where: { $0.decimalComma != comma }) else { return }
        decimalComma = comma
        for table in tables { table.decimalComma = comma }
        func again(_ blocks: [RenderedBlock]) -> [RenderedBlock] {
            blocks.map { block in
                guard case .table = block.content else { return block }
                nextStamp += 1
                return RenderedBlock(id: block.id, stamp: nextStamp, content: block.content)
            }
        }
        closed = again(closed); open = again(open)
    }

    private func render(_ block: MarkdownBlock, id: Int, growing: Bool) -> RenderedBlock {
        nextStamp += 1
        let content: RenderedBlock.Content
        let body = style?.body.weight(.medium)
        switch block {
        case .paragraph(let text): content = .paragraph(marked(text, code: body))
        case .heading(let level, let text): content = .heading(level, marked(text, code: nil))
        case .list(let items, let ordered): content = .list(items.map { .init(text: marked($0.text, code: body), source: $0.text, indent: $0.indent, check: $0.check) }, ordered: ordered)
        case .quote(let text): content = .quote(marked(text, code: body))
        case .code(let text): content = .code(text)
        // A draft is text: it is read while it is written.
        case .artifact(let artifact) where artifact.kind == .draft: content = .draft(artifact)
        case .artifact(let artifact) where !artifact.complete: content = live ? .drawing(artifact.kind) : .code(artifact.source)
        case .artifact(let artifact) where artifact.kind == .chart:
            // Numbers that do not add up are shown as they came.
            content = ChartSpec(json: artifact.source).map { .artifact(artifact, $0) } ?? .code(artifact.source)
        case .artifact(let artifact): content = .artifact(artifact, nil)
        case .table(let header, let rows):
            // A growing table keeps the rows it has.
            var before: RenderedTable?
            if case .table(let table) = open.first(where: { $0.id == id })?.content { before = table }
            content = .table(RenderedTable(header: header, rows: rows, island: style?.island == true, reusing: before, isGrowing: growing))
        case .rule: content = .rule
        }
        return RenderedBlock(id: id, stamp: nextStamp, content: content)
    }

    private func marked(_ text: String, code: Font?) -> AttributedString {
        var result = Self.plainCode(MarkdownText.inline(text), font: code)
        for mark in highlights where !mark.isEmpty {
            var start = result.startIndex
            while let range = result[start...].range(of: mark) {
                result[range].backgroundColor = Theme.needTint
                result[range].foregroundColor = Theme.need
                start = range.upperBound
            }
        }
        return result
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

private struct MarkdownBlockView: View, Equatable {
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
            CodeBlock(text: text, font: style.code)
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
private struct CodeBlock: View {
    var text: String
    var font: Font = Typo.code
    private let hoverState = State(initialValue: false)
    private let copiedState = State(initialValue: false)

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
        let copied = copiedState.wrappedValue
        ScrollView(.horizontal, showsIndicators: false) {
            Text(text).font(font).foregroundStyle(Theme.ink).lineSpacing(3)
                .padding(.horizontal, Space.l).padding(.vertical, Space.ml)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.chatInset, in: shape)
        .overlay { shape.strokeBorder(Theme.hairline, lineWidth: 1) }
        .overlay(alignment: .topTrailing) {
            Button { CopyButton.copy(text, flag: copiedState) } label: {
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
}
