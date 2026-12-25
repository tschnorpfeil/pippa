import AppKit
import PDFKit

/// Pippa's finished documents: Markdown to PDF, Word or RTF, tables to CSV or Excel, plain text as it is, and saving them as new files.
/// Used by the `save_document` tool and for exporting tables and answers.
public enum DocumentExport {
    public enum Failure: Error, Equatable {
        /// A table format was asked for and the content is neither a Markdown table nor CSV text. `uneven`: nearly.
        case noTable(uneven: CSVReader.Uneven? = nil)
        case empty
        case notWritten
        /// What was read back is not what was written.
        case notVerified
    }

    /// The file's bytes. Table formats take the Markdown's tables or CSV text. CSV text keeps its cells and the mark
    /// between them; like every table it is written so that Excel reads umlauts and runs no cell (`CSVWriter`).
    public static func data(markdown: String, format: DocumentFormat, title: String? = nil, paper: PaperSize = .of()) throws -> Data {
        guard !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.empty }
        switch format {
        case .pdf: return try PDFWriter.data(markdown: markdown, paper: paper, title: title)
        case .docx: return DOCXWriter.data(markdown: markdown, paper: paper)
        case .rtf: return try rtf(text(MarkdownBlock.parse(markdown)), paper: paper)
        case .csv, .xlsx:
            let found = try tables(in: markdown)
            if format == .csv, let separator = found.separator { return CSVWriter.data(found.tables, separator: separator) }
            // Where a comma parts the cells, a point is the decimal sign, in whatever language the words are.
            return try data(tables: found.tables, format: format, decimalComma: found.separator == "," ? false : NumberConvention.decimalComma(in: markdown))
        default: return text(markdown, format: format)
        }
    }

    /// The Markdown tables of `content`, or CSV text as one table with its `separator`.
    static func tables(in content: String) throws -> (tables: [DocumentTable], separator: String?) {
        let tables = DocumentTable.tables(in: content)
        if !tables.isEmpty { return (tables, nil) }
        let read: CSVReader.Read?
        do { read = try CSVReader.read(content) } catch { throw Failure.noTable(uneven: error) }
        guard let read else { throw Failure.noTable() }
        return ([read.table], read.separator)
    }

    /// The text as it is. Calendar and contact files end their lines with CRLF (RFC 5545, RFC 6350).
    static func text(_ content: String, format: DocumentFormat) -> Data {
        guard format == .ics || format == .vcf else { return Data(content.utf8) }
        let text = content.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = format == .ics ? completeCalendar(text) : text
        return Data((lines.hasSuffix("\n") ? lines : lines + "\n").replacingOccurrences(of: "\n", with: "\r\n").utf8)
    }

    /// What every calendar file must say and an AI forgets now and then: VERSION and PRODID, and for each event and task UID
    /// and DTSTAMP (RFC 5545, 3.6). Some calendars refuse the file without them. What is there stays as it is.
    public static func completeCalendar(_ text: String, now: Date = Date()) -> String {
        var lines = text.components(separatedBy: "\n")
        func isLine(_ line: String, _ words: String) -> Bool { line.trimmingCharacters(in: .whitespaces).uppercased() == words }
        /// Adds what is missing between `start` and `end`, not counting the parts inside, such as an alarm.
        func complete(_ start: Int, _ end: Int, _ needed: [(name: String, line: String)]) {
            var there: Set<String> = [], depth = 0
            for line in lines[(start + 1)..<end] {
                let upper = line.uppercased()
                if upper.hasPrefix("BEGIN:") { depth += 1 } else if upper.hasPrefix("END:") { depth -= 1 }
                else if depth == 0, let name = upper.split(whereSeparator: { ":;".contains($0) }).first { there.insert(String(name)) }
            }
            lines.insert(contentsOf: needed.filter { !there.contains($0.name) }.map(\.line), at: start + 1)
        }
        let stamp = now.formatted(.verbatim("\(year: .extended(minimumLength: 4))\(month: .twoDigits)\(day: .twoDigits)T\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)Z",
                                            locale: Locale(identifier: "en_US_POSIX"), timeZone: .gmt, calendar: Calendar(identifier: .gregorian)))
        for part in ["VEVENT", "VTODO"] {
            // From the end, so that a line put in moves none that is still to be looked at.
            for start in lines.indices.reversed() where isLine(lines[start], "BEGIN:\(part)") {
                guard let end = lines[start...].firstIndex(where: { isLine($0, "END:\(part)") }) else { continue }
                complete(start, end, [("UID", "UID:\(UUID().uuidString)"), ("DTSTAMP", "DTSTAMP:\(stamp)")])
            }
        }
        if let start = lines.firstIndex(where: { isLine($0, "BEGIN:VCALENDAR") }), let end = lines.lastIndex(where: { isLine($0, "END:VCALENDAR") }), end > start {
            complete(start, end, [("VERSION", "VERSION:2.0"), ("PRODID", "PRODID:-//Pippa//Pippa//EN")])
        }
        return lines.joined(separator: "\n")
    }

    /// `decimalComma`: what the text around the tables says (`NumberConvention`).
    public static func data(tables: [DocumentTable], format: DocumentFormat, decimalComma: Bool? = nil) throws -> Data {
        guard tables.contains(where: { $0.columnCount > 0 }) else { throw Failure.empty }
        switch format {
        case .csv: return CSVWriter.data(tables)
        case .xlsx: return XLSXWriter.data(tables, decimalComma: decimalComma)
        default:
            let markdown = tables.map { table in
                func line(_ cells: [String]) -> String { "| " + cells.map { $0.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: "<br>") }.joined(separator: " | ") + " |" }
                let head = table.header.isEmpty ? Array(repeating: "", count: table.columnCount) : table.header
                return (table.title.map { "## \($0)\n\n" } ?? "") + ([line(head), line(Array(repeating: "---", count: head.count))] + table.rows.map(line)).joined(separator: "\n")
            }.joined(separator: "\n\n")
            return try data(markdown: markdown, format: format)
        }
    }

    static func text(_ blocks: [MarkdownBlock]) -> NSAttributedString {
        let out = NSMutableAttributedString()
        func add(_ text: NSAttributedString, _ style: NSMutableParagraphStyle) {
            let part = NSMutableAttributedString(attributedString: text)
            part.append(NSAttributedString(string: "\n", attributes: text.length > 0 ? text.attributes(at: text.length - 1, effectiveRange: nil) : [:]))
            part.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: part.length))
            out.append(part)
        }
        func style(before: Double = 0, after: Double = 8, indent: Double = 0) -> NSMutableParagraphStyle {
            let style = NSMutableParagraphStyle()
            style.paragraphSpacingBefore = before; style.paragraphSpacing = after
            style.headIndent = indent; style.firstLineHeadIndent = indent; style.lineHeightMultiple = 1.1
            return style
        }
        // A paragraph's own line breaks stay inside it.
        func soft(_ text: NSAttributedString) -> NSAttributedString {
            let copy = NSMutableAttributedString(attributedString: text)
            copy.mutableString.replaceOccurrences(of: "\n", with: "\u{2028}", options: [], range: NSRange(location: 0, length: copy.length))
            return copy
        }
        var numbers = ListNumbers()
        for block in blocks {
            if case .list = block {} else { numbers.reset() }
            switch block {
            case .paragraph(let value): add(soft(PDFWriter.attributed(value, size: 11)), style())
            case .heading(let level, let value):
                let heading = style(before: 10, after: 6); heading.headerLevel = level
                add(PDFWriter.attributed(value, size: level <= 1 ? 17 : level == 2 ? 13 : 11.5, bold: true), heading)
            case .list(let items, let ordered):
                let marker = NSTextList(markerFormat: ordered ? .decimal : .disc, options: 0)
                for item in items {
                    let number = ordered ? numbers.next(item) : 0
                    if ordered, item == items.first { marker.startingItemNumber = number }
                    let indent = 24.0 * Double(min(item.indent, 3) + 1)
                    let paragraph = style(after: 3, indent: indent)
                    paragraph.firstLineHeadIndent = 0
                    paragraph.textLists = [marker]
                    paragraph.tabStops = [NSTextTab(textAlignment: .left, location: indent - 14), NSTextTab(textAlignment: .left, location: indent)]
                    let text = NSMutableAttributedString(string: "\t" + (ordered ? "\(number)." : item.check.map { $0.done ? "☑" : "☐" } ?? "•") + "\t",
                                                         attributes: [.font: PDFWriter.font(11)])
                    text.append(PDFWriter.attributed(item.text, size: 11))
                    add(text, paragraph)
                }
            case .quote(let value): add(soft(PDFWriter.attributed(value, size: 11, color: .darkGray)), style(indent: 18))
            case .code(let value): add(soft(NSAttributedString(string: value, attributes: [.font: PDFWriter.font(11, mono: true)])), style())
            case .artifact(let artifact): add(soft(NSAttributedString(string: artifact.source, attributes: [.font: PDFWriter.font(11, mono: true)])), style())
            case .rule: add(NSAttributedString(string: "———", attributes: [.font: PDFWriter.font(11)]), style())
            case .table(let header, let rows):
                let columns = max(header.count, rows.map(\.count).max() ?? 0)
                let table = NSTextTable()
                table.numberOfColumns = columns
                table.collapsesBorders = true
                // Once per column: asking again for every cell reads the whole table each time.
                let numeric = (0..<columns).map { ColumnWidths.isNumberColumn(rows, $0) }
                for (r, row) in ((header.isEmpty ? [] : [header]) + rows).enumerated() {
                    let head = r == 0 && !header.isEmpty
                    for c in 0..<columns {
                        let cell = NSTextTableBlock(table: table, startingRow: r, rowSpan: 1, startingColumn: c, columnSpan: 1)
                        cell.setWidth(0.5, type: .absoluteValueType, for: .border)
                        cell.setBorderColor(.lightGray)
                        cell.setWidth(4, type: .absoluteValueType, for: .padding)
                        let paragraph = style(after: 0)
                        paragraph.textBlocks = [cell]
                        paragraph.alignment = numeric[c] ? .right : .left
                        add(soft(PDFWriter.attributed(c < row.count ? row[c] : "", size: 10, bold: head)), paragraph)
                    }
                }
            }
        }
        // The PDF's own key for links means nothing to RTF.
        out.enumerateAttribute(PDFWriter.linkKey, in: NSRange(location: 0, length: out.length)) { link, range, _ in
            if let link { out.addAttribute(.link, value: link, range: range) }
        }
        return out
    }

    static func rtf(_ out: NSAttributedString, paper: PaperSize) throws -> Data {
        let m = paper.margins
        return try out.data(from: NSRange(location: 0, length: out.length), documentAttributes: [
            .documentType: NSAttributedString.DocumentType.rtf, .paperSize: NSSize(width: paper.width, height: paper.height),
            .leftMargin: m.left, .rightMargin: m.right, .topMargin: m.top, .bottomMargin: m.bottom])
    }

    /// Writes `data` as a new file in `folder`: a number is added to the name until it is free. Never overwrites.
    public static func save(_ data: Data, name: String, in folder: URL) throws -> URL {
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        for n in 1...500 {
            let candidate = folder.appendingPathComponent(n == 1 ? name : "\(base) \(n)" + (ext.isEmpty ? "" : ".\(ext)"))
            do {
                try data.write(to: candidate, options: .withoutOverwriting)
                return candidate
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            }
        }
        throw Failure.notWritten
    }

    /// A file name from what was asked: one component, no hidden or control characters, at most 120 characters.
    public static func fileName(_ raw: String) -> String? {
        let ext = (raw as NSString).pathExtension.lowercased()
        var base = (raw as NSString).deletingPathExtension
        base = String(base.map { "/:\\".contains($0) || $0.isNewline ? "-" : $0 }.filter { $0.unicodeScalars.allSatisfy { $0.value >= 32 } })
        base = base.trimmingCharacters(in: CharacterSet(charactersIn: " .-"))
        while base.utf8.count > 200 || base.count > 120 { base.removeLast() }
        return base.isEmpty || DocumentFormat(rawValue: ext) == nil ? nil : base + "." + ext
    }

    /// Reads the saved file back and checks that it holds what was asked for. Returns a short fact: pages or rows.
    public static func verify(_ url: URL, data: Data, format: DocumentFormat, markdown: String) throws -> (pages: Int?, rows: Int?) {
        guard (try? Data(contentsOf: url)) == data else { throw Failure.notVerified }
        func letters(_ text: String) -> String { String(text.precomposedStringWithCompatibilityMapping.lowercased().filter { $0.isLetter || $0.isNumber }) }
        // Words to look for: the first plain words of the content.
        let expected: [String] = MarkdownBlock.parse(markdown).flatMap { block -> [String] in
            switch block {
            case .paragraph(let t), .heading(_, let t), .quote(let t): [t]
            case .list(let items, _): items.map(\.text)
            case .table(let header, let rows): header + (rows.first ?? [])
            default: []
            }
        }.flatMap { InlineText.plain($0).split(whereSeparator: \.isWhitespace).map { letters(String($0)) } }.filter { $0.count >= 3 }.prefix(20).map { $0 }
        func holds(_ text: String) -> Bool {
            let found = letters(text)
            return expected.filter { found.contains($0) }.count * 10 >= expected.count * 8
        }
        switch format {
        case .pdf:
            guard let document = PDFDocument(url: url), document.pageCount > 0, holds(document.string ?? "") else { throw Failure.notVerified }
            return (document.pageCount, nil)
        case .docx, .rtf:
            let type: NSAttributedString.DocumentType = format == .docx ? .officeOpenXML : .rtf
            guard let read = try? NSAttributedString(data: data, options: [.documentType: type], documentAttributes: nil), holds(read.string) else { throw Failure.notVerified }
            return (nil, nil)
        case .csv:
            return (nil, try tables(in: markdown).tables.reduce(0) { $0 + $1.rowCount })
        case .xlsx:
            let tables = try tables(in: markdown).tables
            guard let book = XLSXReader.workbook(data), book.truncated || book.sheets.count <= tables.count, !book.text.isEmpty else { throw Failure.notVerified }
            return (nil, tables.reduce(0) { $0 + $1.rowCount })
        default: return (nil, nil)
        }
    }
}
