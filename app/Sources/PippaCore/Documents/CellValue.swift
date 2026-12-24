import Foundation

/// What a table cell means in a spreadsheet. It is a number or a date only when the whole cell is one; everything else
/// stays the text as written: a wrong number is worse than a text cell. Text is never a formula.
public enum CellValue: Equatable, Sendable {
    /// How a number is written. `before`, `after`: its currency, unit or per cent sign, with the space between.
    public struct Style: Equatable, Sendable {
        public var before = "", after = "", decimals = 0, grouped = false
        public init(before: String = "", after: String = "", decimals: Int = 0, grouped: Bool = false) {
            (self.before, self.after, self.decimals, self.grouped) = (before, after, decimals, grouped)
        }
        public var unit: String { (before + after).trimmingCharacters(in: .whitespaces) }
        var isMoney: Bool { CellValue.currencies.contains(unit) }
    }
    case text(String)
    case number(Decimal, Style)
    /// Days since 1899-12-30, Excel's zero.
    case date(Int)

    public var isNumber: Bool { if case .number = self { true } else { false } }

    fileprivate static let currencies = ["€", "$", "£", "EUR", "USD", "GBP", "CHF"]

    /// Sign, currency, number, currency or unit, and nothing else; or a price like "25,– €". A unit is one word.
    private static func grammar(decimal: String, group: String) -> NSRegularExpression {
        let currency = currencies.map(NSRegularExpression.escapedPattern).joined(separator: "|")
        return try! NSRegularExpression(pattern: "^([-+−–]?) ?((?:(?:\(currency)) ?)?)([1-9]\\d{0,2}([\(group) '])\\d{3}(?:\\4\\d{3})*|0|[1-9]\\d*)"
            + "(?:\(decimal)(\\d+|[-–]))?((?: ?(?:\(currency)|%|°|°?\\p{L}+[²³]?\\.?))?)$")
    }
    private static let german = grammar(decimal: ",", group: "."), english = grammar(decimal: "\\.", group: ",")

    /// The cell as a number with a decimal comma (German) or a decimal point (English). `nil`: it is none in that way of writing.
    static func number(_ raw: String, comma: Bool) -> CellValue? {
        guard raw.utf8.contains(where: { (48...57).contains($0) }) else { return nil }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "[\u{00A0}\u{2009}\u{202F}]", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "’", with: "'")
        guard let match = (comma ? german : english).firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        func part(_ group: Int) -> String { Range(match.range(at: group), in: text).map { String(text[$0]) } ?? "" }
        let sign = part(1), whole = part(3).filter(\.isNumber), mark = part(4), isRound = ["-", "–"].contains(part(5)), fraction = isRound ? "" : part(5)
        let style = Style(before: part(2), after: part(6), decimals: fraction.count, grouped: !mark.isEmpty), unit = style.unit.lowercased()
        guard style.before.isEmpty || style.after.isEmpty, !isRound || style.isMoney, whole.count + fraction.count <= 15,
              // A time, a month, or a place in an order.
              !["uhr", "am", "pm", "st", "nd", "rd", "th"].contains(unit), TableDates.months[unit] == nil else { return nil }
        // Phone, tax and account numbers are written with a plus and in groups too.
        if unit.isEmpty, fraction.isEmpty, sign == "+" || mark == " " || mark == "'" || (!mark.isEmpty && whole.count > 9) { return nil }
        guard let value = Decimal(string: whole + "." + (fraction.isEmpty ? "0" : fraction), locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        return .number(["", "+"].contains(sign) ? value : -value, style)
    }

    /// A number in one of the two ways to write it, whatever stands around the cell.
    public static func isNumber(_ raw: String) -> Bool { number(raw, comma: true) != nil || number(raw, comma: false) != nil }

    /// The same without a unit in words: a spreadsheet reads it as an amount and not as a formula.
    static func isAmount(_ raw: String) -> Bool {
        [true, false].contains { if case .number(_, let style)? = number(raw, comma: $0) { ["", "%"].contains(style.unit) || style.isMoney } else { false } }
    }

    /// "2026-04-03", and "03.04.2026", which is day.month.year wherever dots separate; two-digit years and slashes stay text.
    static func day(_ raw: String) -> Int? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines), isISO = text.contains("-")
        let parts = text.split(separator: isISO ? "-" : ".", omittingEmptySubsequences: false), numbers = parts.compactMap { Int($0) }
        guard parts.count == 3, numbers.count == 3 else { return nil }
        if isISO { return parts.map(\.count) == [4, 2, 2] ? day(numbers[0], numbers[1], numbers[2]) : nil }
        return parts[0].count <= 2 && parts[1].count <= 2 && parts[2].count == 4 ? day(numbers[2], numbers[1], numbers[0]) : nil
    }

    static func day(_ year: Int, _ month: Int, _ day: Int) -> Int? {
        guard (1900...9999).contains(year), (1...12).contains(month), (1...31).contains(day) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
              calendar.dateComponents([.day], from: date).day == day,
              let zero = calendar.date(from: DateComponents(year: 1899, month: 12, day: 30)) else { return nil }
        let serial = calendar.dateComponents([.day], from: zero, to: date).day ?? 0
        return serial >= 61 ? serial : nil
    }
}
