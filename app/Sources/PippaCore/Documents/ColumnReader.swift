import Foundation
import NaturalLanguage

/// A table's column, read once for the screen and for the Excel file made from it.
public struct ColumnReader: Equatable, Sendable {
    public let raws: [String]
    /// Each cell for itself: enough to sort by.
    public let cells: [CellValue]
    /// The column's one way to write numbers. `nil`: they read the same in both, or nobody can say.
    public let comma: Bool?
    /// Every filled cell is a number in the same currency or unit. Only then they add up, and are numbers in Excel.
    public let isNumeric: Bool

    /// `language`: whether the answer around the table writes a decimal comma (`NumberConvention`). The other way counts only
    /// where a cell is impossible in this one and every cell is possible in the other.
    public init(_ raws: [String], decimalComma language: Bool?) {
        var cells = raws.map { raw in (CellValue.day(raw) ?? TableDates.day(raw)).map(CellValue.date) ?? .text(raw) }
        let filled = raws.indices.filter { !Self.isBlank(raws[$0]) }, open = filled.filter { if case .text = cells[$0] { true } else { false } }
        let german = open.map { CellValue.number(raws[$0], comma: true) }
        // "8.30" is a time wherever numbers have a comma.
        let english = open.map { index in CellValue.number(raws[index], comma: false).flatMap { language != false && Self.isClock($0) ? nil : $0 } }
        /// "1.000" beside "99.90" is a thousand, however the other language would read it.
        func explains(_ numbers: [CellValue?], isOwn: Bool) -> Bool {
            let digits = Set(numbers.map { if case .number(_, let style)? = $0 { style.decimals } else { 0 } })
            return !numbers.contains(nil) && (isOwn || !digits.contains(3) || digits.isDisjoint(with: [1, 2]))
        }
        let isGerman = explains(german, isOwn: language == true), isEnglish = explains(english, isOwn: language == false)
        comma = switch language {
        case true?: isGerman || !isEnglish
        case false?: isGerman && !isEnglish
        case nil: isGerman == isEnglish ? nil : isGerman
        }
        var numbers = switch comma { case true?: german; case false?: english; case nil: zip(german, english).map { $0 == $1 ? $0 : nil } }
        // "1.200 €" quoted in an English answer is hardly a little more than one euro. Three digits are decimals only where
        // another cell of the column shows that this mark is the decimal one.
        let styles = numbers.compactMap { if case .number(let value, let style)? = $0 { (value: value, style: style) } else { nil } }
        if !styles.contains(where: { $0.style.grouped || [1, 2].contains($0.style.decimals) || $0.style.decimals > 3 || ($0.style.decimals == 3 && !Self.couldBeThousands($0.value)) }) {
            numbers = numbers.map { if case .number(let value, let style)? = $0, style.decimals == 3, Self.couldBeThousands(value) { nil } else { $0 } }
        }
        if !Self.couldBeDates(open.map { raws[$0].trimmingCharacters(in: .whitespaces) }) { for (index, number) in zip(open, numbers) { if let number { cells[index] = number } } }
        let units = Set(filled.map { if case .number(_, let style) = cells[$0] { style.unit } else { nil as String? } })
        isNumeric = units.count == 1 && units.first != .some(nil)
        (self.raws, self.cells) = (raws, cells)
    }

    /// The numbers with their rows, where they add up.
    var amounts: [(row: Int, value: Decimal)] {
        isNumeric ? cells.enumerated().compactMap { if case .number(let value, _) = $1 { ($0, value) } else { nil } } : []
    }

    /// The first cell that keeps a column of amounts from being added up.
    var odd: String? {
        let filled = raws.indices.filter { !Self.isBlank(raws[$0]) }
        let amounts = filled.filter { index in CellValue.isNumber(raws[index]) || (raws[index].contains { "€$£".contains($0) } && raws[index].contains(where: \.isNumber)) }
        guard !isNumeric, amounts.count * 2 >= filled.count else { return nil }
        var unit: String?
        return filled.first { index in
            guard case .number(_, let style) = cells[index] else { return true }
            defer { unit = unit ?? style.unit }
            return unit != nil && unit != style.unit
        }.map { raws[$0].split(whereSeparator: \.isNewline).joined(separator: " ") }
    }

    private static func couldBeThousands(_ value: Decimal) -> Bool { (1..<1000).contains(abs(value)) }

    private static func isClock(_ value: CellValue) -> Bool {
        if case .number(let number, let style) = value { style.decimals == 2 && abs(number) < 100 && !style.isMoney && style.unit != "%" } else { false }
    }

    /// Days ("24.12"), months ("3.2026") and chapters ("1.9" beside "1.10") are written like numbers.
    private static func couldBeDates(_ raws: [String]) -> Bool {
        func all(_ pattern: String) -> Bool { raws.allSatisfy { $0.range(of: "^(\(pattern))$", options: .regularExpression) != nil } }
        guard !raws.isEmpty, all(#"\d{1,2}[.,]\d{1,4}"#) else { return false }
        return all(#"(0?[1-9]|[12]\d|3[01])\.(0[1-9]|1[0-2])"#) || all(#"(0?[1-9]|1[0-2])[.,](19|20)\d\d"#)
            || (all(#"\d{1,2}\.\d{1,2}"#) && Set(raws.map { $0.split(separator: ".").last?.count }).count > 1)
    }

    /// The cell says that there is nothing.
    public static func isBlank(_ cell: String) -> Bool {
        let text = cell.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return text.isEmpty || ["-", "–", "—", "−", "n/a", "n. a.", "n.a.", "k. a.", "k.a.", "?", "…"].contains(text)
    }
}

/// How an answer writes its numbers. "1,200 kg" alone does not say whether that is a thousand or little more than one.
public enum NumberConvention {
    /// Whether the answer's language writes a decimal comma. `nil`: too little text to tell its language.
    public static func decimalComma(in blocks: [MarkdownBlock]) -> Bool? {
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

    public static func decimalComma(in markdown: String) -> Bool? { decimalComma(in: MarkdownBlock.parse(markdown)) }

    /// The same for a column of CSV text, where the mark between the cells speaks as well: commas go with a decimal point,
    /// semicolons are there because the comma is taken. Without a comma in the column, the cells between commas have a
    /// decimal point whatever the `words` say. With one, mark and words may disagree; then nobody can say, unless a cell of
    /// the column is a number in one of the two ways only.
    static func decimalComma(of cells: [String], separator: String?, words: Bool?) -> Bool? {
        guard separator == "," || separator == ";" else { return words }
        guard cells.contains(where: { $0.contains(",") }) else { return separator == "," ? false : words }
        let decides = cells.contains { (CellValue.number($0, comma: true) == nil) != (CellValue.number($0, comma: false) == nil) }
        return words == (separator == ",") && !decides ? nil : words
    }
}
