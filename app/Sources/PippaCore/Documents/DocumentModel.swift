import Foundation

/// A table to export: `header` may be empty (rows only).
public struct DocumentTable: Equatable, Sendable {
    /// Becomes the sheet's name in XLSX.
    public var title: String?
    public var header: [String]
    public var rows: [[String]]
    public init(title: String? = nil, header: [String], rows: [[String]]) {
        self.title = title; self.header = header; self.rows = rows
    }

    public var columnCount: Int { max(header.count, rows.map(\.count).max() ?? 0) }
    /// Without the empty lines of a CSV text.
    var rowCount: Int { rows.filter { !$0.isEmpty }.count }

    /// The Markdown tables of `markdown`, each titled by the heading above it.
    public static func tables(in markdown: String) -> [DocumentTable] {
        var heading: String?
        var found: [DocumentTable] = []
        for block in MarkdownBlock.parse(markdown) {
            switch block {
            case .heading(_, let text): heading = InlineText.plain(text)
            case .table(let header, let rows):
                found.append(DocumentTable(title: heading, header: header.map(InlineText.plain), rows: rows.map { $0.map(InlineText.plain) }))
                heading = nil
            default: break
            }
        }
        return found
    }
}

public enum DocumentFormat: String, CaseIterable, Sendable {
    case pdf, docx, rtf, csv, xlsx
    /// Saved as written (`isText`). A list of what is allowed, by one rule: a text a person opens to read, see or import.
    /// Never one macOS runs or follows on a double click (.command, .sh, .py, .app, .terminal, .workflow, .webloc, .mobileconfig).
    case html, htm, md, markdown, txt, ics, vcf, svg, json, xml, css, js, tsv, yaml, yml

    public var isText: Bool { ![.pdf, .docx, .rtf, .csv, .xlsx].contains(self) }
    public init?(fileName: String) { self.init(rawValue: (fileName as NSString).pathExtension.lowercased()) }
    public var isTable: Bool { self == .csv || self == .xlsx }
}

/// Inline Markdown (bold, italics, code, links) as runs, for every writer.
public enum InlineText {
    public struct Run: Equatable, Sendable {
        public var text: String
        public var bold = false, italic = false, code = false
        public var link: URL?
    }

    public static func runs(_ markdown: String) -> [Run] {
        // A hard break the person or model wrote stays; `<br>` is how tables carry one.
        let text = markdown.replacingOccurrences(of: "<br>", with: "\n").replacingOccurrences(of: "<br/>", with: "\n")
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard let parsed = try? AttributedString(markdown: text, options: options) else { return [Run(text: text)] }
        return parsed.runs.map { run in
            var piece = Run(text: String(parsed[run.range].characters))
            let intent = run.inlinePresentationIntent ?? []
            piece.bold = intent.contains(.stronglyEmphasized)
            piece.italic = intent.contains(.emphasized)
            piece.code = intent.contains(.code)
            // Only web and mail addresses become links in a document: never a file or script address.
            if let link = run.link, ["http", "https", "mailto"].contains(link.scheme?.lowercased() ?? "") { piece.link = link }
            return piece
        }
    }

    public static func plain(_ markdown: String) -> String {
        let text = markdown.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: [.regularExpression, .caseInsensitive])
        return (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))).map(plain) ?? text
    }

    /// Without its marks, except where they say what a number means: "~~199~~ 149 €", and "12[1]" with a link to a note.
    public static func plain(_ text: AttributedString) -> String {
        text.runs.reduce(into: "") { plain, run in
            let piece = String(text[run.range].characters), isStruck = run.inlinePresentationIntent?.contains(.strikethrough) == true
            plain += isStruck ? "~~\(piece)~~" : run.link != nil && !plain.isEmpty && piece.first?.isNumber == true ? "[\(piece)]" : piece
        }
    }
}
