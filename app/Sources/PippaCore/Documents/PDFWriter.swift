import AppKit
import CoreText
import Foundation

/// Markdown as a PDF laid out line by line with Core Text: real margins, headings that stay with what follows, lists with
/// hanging markers, and tables that break between rows and repeat their heading. The text stays selectable.
enum PDFWriter {
    /// One row of the page: what to draw at which offset, and how tall it is.
    private struct Piece {
        var height: Double
        var spaceBefore: Double = 0
        /// Draws with its top edge at `top` (page coordinates grow upwards).
        var draw: (CGContext, _ top: Double) -> Void
        /// Stays on the page of the piece after it (headings, and a table's heading row).
        var keepsWithNext = false
        /// Drawn again at the top of a page this piece moves to (a table's heading row).
        var repeated: [Piece]? = nil
    }

    private static let ink = NSColor(srgbRed: 0.07, green: 0.07, blue: 0.08, alpha: 1)
    private static let quiet = NSColor(srgbRed: 0.33, green: 0.34, blue: 0.36, alpha: 1)
    private static let rule = CGColor(srgbRed: 0.76, green: 0.77, blue: 0.79, alpha: 1)
    private static let shade = CGColor(srgbRed: 0.945, green: 0.948, blue: 0.955, alpha: 1)

    static func font(_ size: Double, bold: Bool = false, italic: Bool = false, mono: Bool = false) -> NSFont {
        if mono { return NSFont(name: bold ? "Menlo-Bold" : "Menlo-Regular", size: size - 1) ?? .monospacedSystemFont(ofSize: size - 1, weight: .regular) }
        let name = bold && italic ? "HelveticaNeue-BoldItalic" : bold ? "HelveticaNeue-Bold" : italic ? "HelveticaNeue-Italic" : "HelveticaNeue"
        return NSFont(name: name, size: size) ?? (bold ? .boldSystemFont(ofSize: size) : .systemFont(ofSize: size))
    }

    private static let linkKey = NSAttributedString.Key("PippaLink")

    /// `printed`: for the page, where a link whose words do not show its address gets it written behind them.
    static func attributed(_ markdown: String, size: Double, bold: Bool = false, color: NSColor? = nil, printed: Bool = false) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let runs = InlineText.runs(markdown)
        for (index, piece) in runs.enumerated() {
            // No ligatures: "ffi" is found and copied as three letters.
            var attributes: [NSAttributedString.Key: Any] = [
                .font: font(size, bold: bold || piece.bold, italic: piece.italic, mono: piece.code), .foregroundColor: color ?? ink, .ligature: 0]
            guard let link = piece.link else { out.append(NSAttributedString(string: piece.text, attributes: attributes)); continue }
            var plain = attributes
            attributes[.foregroundColor] = NSColor(srgbRed: 0.04, green: 0.34, blue: 0.82, alpha: 1)
            attributes[linkKey] = link
            out.append(NSAttributedString(string: piece.text, attributes: attributes))
            // Once per link, after its last piece.
            if printed, index + 1 == runs.count || runs[index + 1].link != link {
                let words = runs[...index].reversed().prefix { $0.link == link }.reversed().map(\.text).joined().lowercased()
                let address = link.scheme == "mailto" ? String(link.absoluteString.dropFirst(7)) : link.absoluteString
                let host = link.host?.lowercased().replacingOccurrences(of: "www.", with: "")
                let shown = words.contains(address.lowercased()) || (link.path.count <= 1 && host.map(words.contains) == true)
                if !shown {
                    plain[linkKey] = link
                    out.append(NSAttributedString(string: " (\(address))", attributes: plain))
                }
            }
        }
        return out
    }

    private struct Line { var line: CTLine; var height: Double; var baseline: Double; var width: Double }

    private static func lines(_ text: NSAttributedString, width: Double, spacing: Double = 1.28) -> [Line] {
        guard text.length > 0 else { return [] }
        let setter = CTTypesetterCreateWithAttributedString(text)
        let string = text.string as NSString
        var out: [Line] = [], start = 0
        while start < text.length {
            var count = max(1, CTTypesetterSuggestLineBreak(setter, start, Double(max(width, 12))))
            let newline = string.range(of: "\n", options: [], range: NSRange(location: start, length: count))
            if newline.location != NSNotFound { count = newline.location - start + 1 }
            let line = CTTypesetterCreateLine(setter, CFRange(location: start, length: count))
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            var typographic = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
            typographic -= CTLineGetTrailingWhitespaceWidth(line)
            if ascent + descent == 0 { let f = font(10.5); ascent = f.ascender; descent = -f.descender }
            let height = Double(ascent + descent + leading) * spacing
            out.append(Line(line: line, height: height, baseline: (height - Double(ascent + descent)) / 2 + Double(ascent), width: typographic))
            start += count
        }
        return out
    }

    private static func draw(_ line: Line, x: Double, top: Double, in context: CGContext) {
        context.textPosition = CGPoint(x: x, y: top - line.baseline)
        CTLineDraw(line.line, context)
        // What can be clicked in a PDF is an annotation over the words, not their colour.
        for run in CTLineGetGlyphRuns(line.line) as? [CTRun] ?? [] {
            guard let link = (CTRunGetAttributes(run) as NSDictionary)[linkKey.rawValue] as? URL else { continue }
            let width = CTRunGetTypographicBounds(run, CFRange(), nil, nil, nil)
            let offset = CTLineGetOffsetForStringIndex(line.line, CTRunGetStringRange(run).location, nil)
            context.setURL(link as CFURL, for: CGRect(x: x + Double(offset), y: top - line.height, width: width, height: line.height))
        }
    }

    static func data(markdown: String, paper: PaperSize, title: String?) throws -> Data {
        try data(blocks: MarkdownBlock.parse(markdown), pictures: [:], paper: paper, title: title)
    }

    /// `pictures`: what stands for an artifact, by the place of its block. `onePage`: a sheet as long as the text.
    static func data(blocks: [MarkdownBlock], pictures: [Int: [DocumentPicture]], paper: PaperSize, title: String?, onePage: Bool = false) throws -> Data {
        var paper = paper
        let left = paper.margins.left, width = paper.textWidth
        let body = 10.5
        var pieces: [Piece] = []
        func text(_ string: NSAttributedString, indent: Double = 0, before: Double = 0, keeps: Bool = false, spacing: Double = 1.28,
                  marker: NSAttributedString? = nil, markerIndent: Double = 0, bar: Bool = false) {
            for (index, line) in lines(string, width: width - indent, spacing: spacing).enumerated() {
                let mark = index == 0 ? marker.flatMap { lines($0, width: 60, spacing: spacing).first } : nil
                pieces.append(Piece(height: line.height, spaceBefore: index == 0 ? before : 0, draw: { context, top in
                    if bar { context.setFillColor(rule); context.fill(CGRect(x: left + indent - 10, y: top - line.height, width: 2, height: line.height)) }
                    if let mark { draw(mark, x: left + markerIndent, top: top - (line.baseline - mark.baseline), in: context) }
                    draw(line, x: left + indent, top: top, in: context)
                }, keepsWithNext: keeps))
            }
        }

        var numbers = ListNumbers()
        for (place, block) in blocks.enumerated() {
            if case .list = block {} else { numbers.reset() }
            switch block {
            case .paragraph(let value): text(attributed(value, size: body, printed: true), before: 8)
            case .heading(let level, let value):
                let size = level <= 1 ? 17.0 : level == 2 ? 13.0 : 11.0
                text(attributed(value, size: size, bold: true), before: level <= 1 ? 18 : 14, keeps: true, spacing: 1.18)
            case .list(let items, let ordered):
                for (index, item) in items.enumerated() {
                    let level = min(item.indent, 3)
                    let marker = ordered ? "\(numbers.next(item))." : item.check.map { $0.done ? "☑" : "☐" } ?? (level == 0 ? "•" : "–")
                    let step = 18.0
                    text(attributed(item.text, size: body, printed: true), indent: step * Double(level + 1), before: index == 0 ? 8 : 3,
                         marker: NSAttributedString(string: marker, attributes: [.font: font(body), .foregroundColor: ink]),
                         markerIndent: step * Double(level) + 4)
                }
            case .quote(let value): text(attributed(value, size: body, color: quiet, printed: true), indent: 14, before: 8, bar: true)
            case .code(let value):
                text(NSAttributedString(string: value, attributes: [.font: font(body, mono: true), .foregroundColor: ink]), indent: 8, before: 8, spacing: 1.2)
            case .artifact where pictures[place]?.isEmpty == false:
                for (index, picture) in pictures[place]!.enumerated() {
                    guard let image = picture.image else { continue }
                    let size = picture.size(textWidth: width, pageHeight: paper.height - paper.margins.top - paper.margins.bottom)
                    pieces.append(Piece(height: size.height, spaceBefore: index == 0 ? 10 : 0, draw: { context, top in
                        context.interpolationQuality = .high
                        context.draw(image, in: CGRect(x: left + (width - size.width) / 2, y: top - size.height, width: size.width, height: size.height))
                    }))
                }
            case .artifact(let artifact) where artifact.kind == .draft:
                text(NSAttributedString(string: artifact.source, attributes: [.font: font(body), .foregroundColor: ink, .ligature: 0]), indent: 14, before: 10, bar: true)
            case .artifact(let artifact):
                // A drawing has no picture here: its own text, so nothing is silently missing.
                text(NSAttributedString(string: artifact.source, attributes: [.font: font(body, mono: true), .foregroundColor: ink]), indent: 8, before: 8, spacing: 1.2)
            case .table(let header, let rows): pieces += table(header, rows, left: left, width: width)
            case .rule:
                pieces.append(Piece(height: 9, spaceBefore: 8, draw: { context, top in
                    context.setFillColor(rule); context.fill(CGRect(x: left, y: top - 5, width: width, height: 0.75))
                }))
            }
        }

        if onePage { paper.height = pieces.reduce(paper.margins.top + paper.margins.bottom + 1) { $0 + $1.spaceBefore + $1.height } }

        // Pagination.
        let top = paper.height - paper.margins.top, bottom = paper.margins.bottom
        var pages: [[(Piece, Double)]] = [[]]
        var y = top
        var index = 0
        // Pieces at the start of this page that only repeat a table's heading: a page holding nothing else takes the next
        // piece whatever its height, so a very tall row never makes empty pages for ever.
        var carried = 0
        while index < pieces.count {
            let piece = pieces[index]
            let space = pages[pages.count - 1].isEmpty ? 0 : piece.spaceBefore
            // What must fit together: the piece, and everything it is kept with.
            var needed = space + piece.height, next = index
            while pieces[next].keepsWithNext, next + 1 < pieces.count {
                next += 1
                needed += pieces[next].spaceBefore + pieces[next].height
            }
            if needed > top - bottom { needed = space + piece.height }
            if y - needed < bottom, pages[pages.count - 1].count > carried {
                pages.append([]); y = top
                for again in piece.repeated ?? [] {
                    pages[pages.count - 1].append((again, y)); y -= again.height
                }
                carried = pages[pages.count - 1].count
                continue
            }
            y -= space
            pages[pages.count - 1].append((piece, y))
            y -= piece.height
            index += 1
        }

        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: paper.width, height: paper.height)
        var info: [CFString: Any] = [kCGPDFContextCreator: "Pippa"]
        if let title { info[kCGPDFContextTitle] = title }
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &box, info as CFDictionary) else {
            throw DocumentExport.Failure.notWritten
        }
        for (number, page) in pages.enumerated() {
            context.beginPDFPage(nil)
            for (piece, position) in page { piece.draw(context, position) }
            if pages.count > 1, let label = lines(NSAttributedString(string: "\(number + 1) / \(pages.count)",
                    attributes: [.font: font(8.5), .foregroundColor: quiet]), width: width).first {
                draw(label, x: left + width - label.width, top: paper.margins.bottom - 14, in: context)
            }
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    private static func table(_ header: [String], _ rows: [[String]], left: Double, width: Double) -> [Piece] {
        let columns = max(header.count, rows.map(\.count).max() ?? 0)
        guard columns > 0 else { return [] }
        let size = 9.5, pad = 5.0
        let widths = ColumnWidths.fit(header: header, rows: rows, columns: columns, total: width) {
            Double(($0 as NSString).size(withAttributes: [.font: font(size)]).width) + 2 * pad + 2
        }
        let numeric = (0..<columns).map { ColumnWidths.isNumberColumn(rows, $0) }
        func row(_ cells: [String], head: Bool) -> [Piece] {
            let content = (0..<columns).map { c in
                lines(attributed(c < cells.count ? cells[c] : "", size: size, bold: head, printed: true), width: widths[c] - 2 * pad, spacing: 1.2)
            }
            // A row taller than a third of a page is cut into slices so it can cross pages; a normal row stays whole.
            let lineCount = max(1, content.map(\.count).max() ?? 1)
            let slice = lineCount > 18 ? 1 : lineCount
            return stride(from: 0, to: lineCount, by: slice).map { first in
                let parts = content.map { Array($0.dropFirst(first).prefix(slice)) }
                let last = first + slice >= lineCount
                let height = max(parts.map { $0.reduce(0) { $0 + $1.height } }.max() ?? 0, size * 1.4) + (first == 0 ? 3 : 0) + (last ? 3 : 0)
                return Piece(height: height, draw: { context, top in
                    if head { context.setFillColor(shade); context.fill(CGRect(x: left, y: top - height, width: width, height: height)) }
                    var x = left
                    for c in 0..<columns {
                        var y = top - (first == 0 ? 3 : 0)
                        for line in parts[c] {
                            draw(line, x: numeric[c] ? x + widths[c] - pad - line.width : x + pad, top: y, in: context)
                            y -= line.height
                        }
                        x += widths[c]
                    }
                    if last { context.setFillColor(rule); context.fill(CGRect(x: left, y: top - height, width: width, height: head ? 0.9 : 0.5)) }
                })
            }
        }
        var head = header.isEmpty ? [] : row(header, head: true)
        var body = rows.flatMap { row($0, head: false) }
        for index in head.indices { head[index].keepsWithNext = true }
        for index in body.indices { body[index].repeated = head }
        var all = head + body
        if !all.isEmpty { all[0].spaceBefore = 10 }
        return all
    }
}
