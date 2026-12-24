import Foundation
import NaturalLanguage

/// The one reader for a table's column, for the table on screen and for the Excel file made from it. The numbers are
/// `CellValue.column`'s; around them it reads a unit that every cell carries ("12 kg") and dates with a written month.
public enum ColumnReader {
    /// `decimalComma`: what the column leaves open (`NumberConvention`); `nil` where nobody can say.
    public static func read(_ cells: [String], decimalComma: Bool?) -> [CellValue] {
        var values = CellValue.column(cells, decimalComma: decimalComma)
        let open = cells.indices.filter { if case .text = values[$0] { !isBlank(cells[$0]) } else { false } }
        guard !open.isEmpty else { return values }
        for index in open { if let day = TableDates.day(cells[index]) { values[index] = .date(day) } }
        return measures(cells, decimalComma: decimalComma) ?? values
    }

    /// A number on its own, whatever stands around it and whichever way it is written.
    public static func isNumber(_ cell: String) -> Bool { [true, false].contains { read([cell], decimalComma: $0)[0].isNumber } }

    /// Amounts that all stand with the same words around them.
    private static func measures(_ cells: [String], decimalComma: Bool?) -> [CellValue]? {
        let filled = cells.indices.filter { !isBlank(cells[$0]) }, all = filled.compactMap { parts(cells[$0]) }
        guard let first = all.first, all.count == filled.count, all.allSatisfy({ $0.before == first.before && trimmed($0.after) == trimmed(first.after) }) else { return nil }
        // "1.30 h" in a German answer is a time on the clock.
        let isTime = ["h", "std", "std.", "stunde", "stunden", "hr", "hrs", "hour", "hours"].contains(trimmed(first.after).lowercased())
        if isTime, all.contains(where: { $0.number.suffix(3).first.map { ".,".contains($0) && ($0 == ",") != decimalComma } == true }) { return nil }
        var values = cells.map { CellValue.text($0) }
        for (index, value) in zip(filled, CellValue.column(all.map(\.number), decimalComma: decimalComma, hasUnit: true)) {
            if case .number(let amount, .plain(let decimals, let grouped)) = value { values[index] = .number(amount, .measure(before: first.before, after: first.after, decimals: decimals, grouped: grouped)) }
        }
        return values
    }

    /// Whether a cell that reads only one way has a decimal comma.
    static func decimalComma(of cell: String) -> Bool? { CellValue.decimalComma(of: cell) ?? parts(cell).flatMap { CellValue.decimalComma(of: $0.number, hasUnit: true) } }

    /// "ca." and the like change what a number means; a currency before it does not.
    private static let before: Set<String> = ["", "€", "$", "£", "CHF", "EUR", "USD", "GBP"]

    /// "−1.250,5 kg" as its number and what stands around it. `nil`: no words behind it that could be a unit.
    static func parts(_ cell: String) -> (before: String, number: String, after: String)? {
        let cell = trimmed(cell.replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: "\u{202F}", with: " "))
        func isDigit(_ character: Character) -> Bool { ("0"..."9").contains(character) }
        guard let first = cell.firstIndex(where: isDigit) else { return nil }
        let head = cell[..<first], sign = head.contains { "-−".contains($0) } ? "-" : "", before = trimmed(head.filter { !"-−+".contains($0) })
        var end = cell[first...].firstIndex { !isDigit($0) && !".,' ".contains($0) } ?? cell.endIndex
        while end > first, !isDigit(cell[cell.index(before: end)]) { end = cell.index(before: end) }
        let after = String(cell[end...]), unit = trimmed(after)
        guard Self.before.contains(before), let letter = unit.first, letter.isLetter || "°€$£".contains(letter), unit.count <= 40,
              // "3 von 5" and "2 pm" are no amounts of anything; "CO2" and "m2" are units.
              !zip(" " + unit, unit).contains(where: { isDigit($1) && !$0.isLetter && !isDigit($0) }),
              let word = unit.lowercased().split(whereSeparator: { !$0.isLetter }).first.map(String.init) ?? "" as String?,
              !["uhr", "am", "pm", "von", "of", "bis", "to", "oder", "or"].contains(word), TableDates.months[word] == nil else { return nil }
        return (before, sign + cell[first..<end], after)
    }

    private static func trimmed(_ text: some StringProtocol) -> String { text.trimmingCharacters(in: .whitespaces) }

    /// The cell says that there is nothing.
    public static func isBlank(_ cell: String) -> Bool {
        let text = cell.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return text.isEmpty || ["-", "–", "—", "−", "n/a", "n. a.", "n.a.", "k. a.", "k.a.", "?", "…"].contains(text)
    }
}

/// How an answer writes its numbers. "1,200 kg" alone does not say whether that is a thousand or little more than one.
public enum NumberConvention {
    /// Whether the comma is the decimal mark: the way of the answer's language, unless one of its numbers is plainly written
    /// the other way. `nil`: nobody can say.
    public static func decimalComma(in blocks: [MarkdownBlock]) -> Bool? {
        guard let language = languageUsesComma(blocks) else { return nil }
        let says = blocks.contains { block in
            switch block {
            case .table(_, let rows): rows.joined().contains { $0.contains(where: \.isNumber) && ColumnReader.decimalComma(of: InlineText.plain($0)) == !language }
            case .paragraph(let text), .heading(_, let text), .quote(let text): amounts(text).contains(!language)
            case .list(let items, _): items.contains { amounts($0.text).contains(!language) }
            case .code, .artifact, .rule: false
            }
        }
        return says ? nil : language
    }

    public static func decimalComma(in markdown: String) -> Bool? { decimalComma(in: MarkdownBlock.parse(markdown)) }

    /// The amounts in a sentence: numbers with a currency or a per cent sign beside them.
    private static let amount = try! NSRegularExpression(pattern: #"(?:€|\$|£|EUR|USD|GBP|CHF) ?\d[\d.,']*\d|(?<![\d.,])\d[\d.,']*\d ?(?:€|\$|£|EUR|USD|GBP|CHF|%)"#)
    private static func amounts(_ text: String) -> [Bool] {
        guard text.contains(where: \.isNumber) else { return [] }
        let plain = InlineText.plain(text).replacingOccurrences(of: "\u{00A0}", with: " ")
        return amount.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)).compactMap { Range($0.range, in: plain).flatMap { CellValue.decimalComma(of: String(plain[$0])) } }
    }

    private static func languageUsesComma(_ blocks: [MarkdownBlock]) -> Bool? {
        var words = ""
        for block in blocks where words.count < 3_000 {
            switch block {
            case .paragraph(let text), .heading(_, let text), .quote(let text): words += text + "\n"
            case .list(let items, _): words += items.map(\.text).joined(separator: "\n") + "\n"
            case .table(let header, let rows): words += (header + rows.prefix(30).joined()).joined(separator: " ") + "\n"
            case .artifact(let artifact) where artifact.kind == .draft: words += artifact.source + "\n"
            case .code, .artifact, .rule: break
            }
        }
        words = String(words.prefix(3_000).filter { $0.isLetter || $0.isWhitespace })
        guard words.filter(\.isLetter).count >= 12 else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(words)
        guard let (language, certainty) = recognizer.languageHypotheses(withMaximum: 1).first, certainty >= 0.6 else { return nil }
        return Locale(identifier: language.rawValue).decimalSeparator == ","
    }
}
