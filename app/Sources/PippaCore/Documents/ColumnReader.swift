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

    /// Amounts that all stand with the same words around them.
    private static func measures(_ cells: [String], decimalComma: Bool?) -> [CellValue]? {
        let filled = cells.indices.filter { !isBlank(cells[$0]) }
        var numbers: [String] = [], around: (before: String, after: String)?
        for index in filled {
            guard let parts = parts(cells[index]) else { return nil }
            if let around, around.before != parts.before || trimmed(around.after) != trimmed(parts.after) { return nil }
            around = around ?? (parts.before, parts.after)
            // The unit says that this is an amount, as a currency does: "1 200 kg" is one, a bare "1 200" may be a name.
            numbers.append(parts.number + " €")
        }
        guard let around else { return nil }
        var values = cells.map { CellValue.text($0) }
        for (index, value) in zip(filled, CellValue.column(numbers, decimalComma: decimalComma)) {
            guard case .number(let amount, .currency(_, let decimals, let grouped)) = value else { return nil }
            values[index] = .number(amount, .measure(before: around.before, after: around.after, decimals: decimals, grouped: grouped))
        }
        return values
    }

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

/// How an answer writes its numbers. "€1,200" alone does not say whether that is a thousand or little more than one.
public enum NumberConvention {
    /// Whether the comma is the decimal mark: first the answer's other numbers that read only one way, then the language it
    /// is written in, then the Mac's `region`. `nil`: its numbers contradict each other, or its ratings and the like its language,
    /// so what a column leaves open stays text.
    public static func decimalComma(in blocks: [MarkdownBlock], region: Bool = CellValue.regionUsesDecimalComma) -> Bool? {
        // An amount says how the answer writes amounts; "4.7" alone may be a rating, a version or a time.
        var amounts: Set<Bool> = [], others: Set<Bool> = []
        for block in blocks {
            switch block {
            case .table(_, let rows):
                for cell in rows.joined() where cell.contains(where: \.isNumber) {
                    let text = InlineText.plain(cell), unit = ColumnReader.parts(text)
                    guard let says = CellValue.convention(of: unit.map { $0.number + " €" } ?? text), !says.isForeign else { continue }
                    if says.isAmount { amounts.insert(says.comma) } else { others.insert(says.comma) }
                }
            case .paragraph(let text), .heading(_, let text), .quote(let text): amounts.formUnion(inProse(text))
            case .list(let items, _): for item in items { amounts.formUnion(inProse(item.text)) }
            case .code, .artifact, .rule: break
            }
        }
        let all = amounts.union(others)
        guard all.count < 2 else { return nil }
        if let says = amounts.first { return says }
        let language = languageUsesComma(blocks)
        guard let says = all.first else { return language ?? region }
        return language == nil || language == says ? says : nil
    }

    public static func decimalComma(in markdown: String, region: Bool = CellValue.regionUsesDecimalComma) -> Bool? {
        decimalComma(in: MarkdownBlock.parse(markdown), region: region)
    }

    /// "zusammen 14.180,50 €." has one amount: a number with its currency or per cent sign beside it.
    private static func inProse(_ text: String) -> [Bool] {
        guard text.contains(where: \.isNumber), text.contains(where: { "€$£%".contains($0) }) || text.contains("EUR") || text.contains("CHF") else { return [] }
        let marks = CharacterSet(charactersIn: ".,;:!?()[]*_„“”\"'")
        let words = InlineText.plain(text).split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: marks) }
        let signs: Set<String> = ["€", "EUR", "$", "USD", "£", "GBP", "CHF", "%"]
        return words.indices.compactMap { index in
            guard words[index].contains(where: \.isNumber) else { return nil }
            let after = index + 1 < words.count && signs.contains(words[index + 1]) ? " " + words[index + 1] : ""
            let before = after.isEmpty && index > 0 && signs.subtracting(["%"]).contains(words[index - 1]) ? words[index - 1] + " " : ""
            return CellValue.convention(of: before + words[index] + after).flatMap { $0.isAmount && !$0.isForeign ? $0.comma : nil }
        }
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
