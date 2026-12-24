import AppKit
import Foundation

/// An answer outside the chat: on the pasteboard, or read aloud. Charts become their numbers and drafts their text,
/// because the chat's pictures and cards stay behind.
public enum AnswerExport {
    /// The answer as formatted text (RTF), with real tables and lists.
    public static func rtf(_ markdown: String) -> Data? {
        let blocks = blocks(markdown)
        guard !blocks.isEmpty else { return nil }
        // Without a colour of its own the text takes that of where it lands, dark windows included.
        let text = NSMutableAttributedString(attributedString: DocumentExport.text(blocks))
        text.removeAttribute(.foregroundColor, range: NSRange(location: 0, length: text.length))
        return try? DocumentExport.rtf(text, paper: .of())
    }

    /// The answer as plain words: no Markdown signs, one line per list item, tables with tabs between their columns.
    public static func plain(_ markdown: String) -> String {
        var numbers = ListNumbers()
        return blocks(markdown).compactMap { block -> String? in
            if case .list = block {} else { numbers.reset() }
            switch block {
            case .paragraph(let text), .heading(_, let text), .quote(let text): return InlineText.plain(text)
            case .code(let text): return text
            case .list(let items, let ordered):
                return items.map { item in
                    String(repeating: "  ", count: item.indent) + (ordered ? "\(numbers.next(item)). " : "• ") + InlineText.plain(item.text)
                }.joined(separator: "\n")
            case .table(let header, let rows):
                return ([header] + rows).map { $0.map { InlineText.plain($0).replacingOccurrences(of: "\n", with: " ") }.joined(separator: "\t") }.joined(separator: "\n")
            case .artifact, .rule: return nil
            }
        }.joined(separator: "\n\n")
    }

    /// Rows of a table that are read out; what is left is only counted.
    static let spokenRows = 12

    /// What is read aloud, in the order of the answer. Code and pictures are named, not read; `language` is the
    /// answer's, and in one Pippa does not speak they are passed over.
    public static func spoken(_ markdown: String, language: String?) -> [String] {
        let speaks = language == "de" || language == "en"
        func say(_ words: String) -> String? { speaks ? words : nil }
        var numbers = ListNumbers()
        return MarkdownBlock.parse(markdown).flatMap { block -> [String?] in
            if case .list = block {} else { numbers.reset() }
            switch block {
            case .paragraph(let text), .heading(_, let text), .quote(let text): return [words(text)]
            case .list(let items, let ordered): return items.map { (ordered ? "\(numbers.next($0)). " : "") + words($0.text) }
            case .code: return [say(L("A piece of code.", table: "Core", language: language))]
            case .table(let header, let rows):
                let lines = rows.prefix(spokenRows).map { row in
                    let cells = row.enumerated().map { column, cell in
                        let name = column < header.count ? words(header[column]) : ""
                        return column == 0 || name.isEmpty ? words(cell) : name + " " + words(cell)
                    }.filter { !$0.isEmpty }
                    return cells.count < 2 ? cells.joined() : cells[0] + ": " + cells.dropFirst().joined(separator: ", ") + "."
                }
                let more = rows.count - lines.count
                return lines + [more > 0 && speaks ? L("… and %lld more", table: "Core", language: language, more) : nil]
            case .artifact(let artifact):
                switch artifact.kind {
                case .chart: return [ChartSpec(json: artifact.source).map(\.title).flatMap { $0.isEmpty ? nil : $0 }, say(L("A chart.", table: "Core", language: language))]
                case .svg, .html: return [say(L("A picture.", table: "Core", language: language))]
                case .draft: return DraftText(artifact.source).body.components(separatedBy: "\n").map(words)
                }
            case .rule: return []
            }
        }.compactMap { $0 }.filter { $0.contains { $0.isLetter || $0.isNumber } }
    }

    /// Without addresses, which nobody wants spelled out, and without emoji, which a voice names one by one.
    private static func words(_ markdown: String) -> String {
        let plain = InlineText.plain(markdown)
            .replacingOccurrences(of: #"https?://(www\.)?([^\s/?#)]+)[^\s)]*"#, with: "$2", options: .regularExpression)
        return String(String.UnicodeScalarView(plain.unicodeScalars.filter { !$0.properties.isEmojiPresentation && $0.value != 0xFE0F && $0.value != 0x200D }))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The answer's blocks with charts as tables and drafts as text. Drawings have no words and are left out.
    static func blocks(_ markdown: String) -> [MarkdownBlock] {
        MarkdownBlock.parse(markdown).flatMap { block -> [MarkdownBlock] in
            guard case .artifact(let artifact) = block else { return [block] }
            switch artifact.kind {
            case .chart:
                guard let chart = ChartSpec(json: artifact.source) else { return [] }
                let unit = chart.unit.isEmpty ? "" : " " + chart.unit
                let number = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(chart.decimals))
                let rows = chart.labels.enumerated().map { index, label in
                    [label] + chart.series.map { $0.values[index].map { $0.formatted(number) + unit } ?? "" }
                }
                let table = MarkdownBlock.table([""] + chart.series.map(\.name), rows)
                return chart.title.isEmpty ? [table] : [.heading(3, chart.title), table]
            case .draft:
                let draft = DraftText(artifact.source)
                let to = [draft.recipient, draft.address].compactMap { $0 }
                let head = [to.first.map { to.count == 2 && to[0] != to[1] ? "\(to[0]) (\(to[1]))" : $0 }, draft.subject.isEmpty ? nil : draft.subject]
                return (head.compactMap { $0 } + draft.body.components(separatedBy: "\n\n")).filter { !$0.isEmpty }.map { .paragraph($0) }
            case .svg, .html: return []
            }
        }
    }
}
