import Foundation

/// CSV text as a table, or nothing: a text is only CSV when a comma, semicolon or tab gives every row the same number of
/// cells, two or more, over two rows or more. Prose stays prose, and a comma that splits an amount is told, not guessed.
/// So is an uneven table with semicolons or tabs: read with commas it would only cut its amounts in two.
public enum CSVReader {
    public struct Read: Equatable, Sendable {
        public var table: DocumentTable
        /// The mark between two cells, as in the text.
        public var separator: String
    }
    /// Counted from 1, as a person reads the lines: this row has other cells than the first.
    public struct Uneven: Error, Equatable, Sendable {
        public var row: Int
        public var cells: Int
        public var first: Int
    }

    /// `nil`: no CSV at all.
    public static func read(_ text: String) throws(Uneven) -> Read? {
        let text = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        // The mark the first row has most of; a semicolon or tab before a comma, which amounts have too.
        let counts = SheetFileCheck.separatorCounts(text.trimmingCharacters(in: .newlines))
        let marks = ([";", "\t", ","] as [Character]).filter { counts[$0] ?? 0 > 0 }.enumerated()
            .sorted { (-(counts[$0.element] ?? 0), $0.offset) < (-(counts[$1.element] ?? 0), $1.offset) }.map(\.element)
        var uneven: Uneven?
        for mark in marks {
            guard let rows = rows(text, separator: mark), let first = rows.first?.count, rows.filter({ !$0.isEmpty }).count >= 2 else { continue }
            if let other = rows.firstIndex(where: { !$0.isEmpty && $0.count != first }) {
                uneven = uneven ?? Uneven(row: other + 1, cells: rows[other].count, first: first)
                // In a heading alone it may be a part of the words.
                if mark != ",", rows.dropFirst().contains(where: { $0.count > 1 }) { break }
                continue
            }
            return Read(table: DocumentTable(header: rows[0], rows: Array(rows.dropFirst())), separator: String(mark))
        }
        if let uneven { throw uneven }
        return nil
    }

    /// The rows without empty lines at the start and end; one in between is an empty row. `nil`: a quote never closes.
    private static func rows(_ text: String, separator: Character) -> [[String]]? {
        var rows: [[String]] = [], row: [String] = [], field = "", quoted = false, closed = false
        func endRow() {
            rows.append(row.isEmpty && field.isEmpty && !closed ? [] : row + [field])
            row = []; field = ""; closed = false
        }
        for character in text {
            if quoted {
                if character == "\"" { quoted = false; closed = true } else { field.append(character) }
            } else if character == "\"", closed {
                // Two quotes inside a quoted cell are one.
                field.append("\""); quoted = true; closed = false
            } else if character == "\"", field.allSatisfy({ $0 == " " }) {
                // Spaces before the opening quote are no part of the cell: `Anna, "Berlin, Mitte"`.
                field = ""; quoted = true
            } else if character == separator {
                row.append(field); field = ""; closed = false
            } else if character.isNewline {
                endRow()
            } else { field.append(character) }
        }
        guard !quoted else { return nil }
        endRow()
        while rows.last?.isEmpty == true { rows.removeLast() }
        return Array(rows.drop { $0.isEmpty })
    }
}
