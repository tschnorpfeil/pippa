import Foundation

/// What a table cell means in a spreadsheet. A value is a number or a date only when its spelling allows one reading;
/// everything else stays the text as written. Text is never a formula.
public enum CellValue: Equatable, Sendable {
    public enum Style: Equatable, Sendable {
        case plain(decimals: Int, grouped: Bool)
        case percent(decimals: Int)
        case currency(String, decimals: Int, grouped: Bool)
    }
    case text(String)
    case number(Decimal, Style)
    /// Days since 1899-12-30, Excel's zero.
    case date(Int)

    public var isNumber: Bool { if case .number = self { true } else { false } }

    private static let currencies = ["€": "€", "EUR": "€", "$": "$", "USD": "$", "£": "£", "GBP": "£", "CHF": "CHF"]

    /// `decimalComma`: how the column's numbers of the same unit are written (`decimalComma(of:)`), to read "1.234" or
    /// "1,234". When in doubt the cell stays text: a wrong number is worse than a text cell.
    public static func parse(_ raw: String, decimalComma: Bool? = nil) -> CellValue {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .text(raw) }
        if let day = isoDay(text) ?? germanDay(text) { return .date(day) }
        var body = text.replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: "\u{202F}", with: " ")
        body = body.replacingOccurrences(of: "\u{2212}", with: "-")
        var currency: String?, percent = false
        if body.hasSuffix("%") { percent = true; body = String(body.dropLast()).trimmingCharacters(in: .whitespaces) }
        else {
            for (mark, symbol) in currencies.sorted(by: { $0.key.count > $1.key.count }) {
                if body.hasSuffix(mark) { currency = symbol; body = String(body.dropLast(mark.count)); break }
                if body.hasPrefix(mark) { currency = symbol; body = String(body.dropFirst(mark.count)); break }
                if body.hasPrefix("-" + mark) { currency = symbol; body = "-" + body.dropFirst(mark.count + 1); break }
            }
            body = body.trimmingCharacters(in: .whitespaces)
        }
        var negative = false
        if body.hasPrefix("-") { negative = true; body = String(body.dropFirst()) }
        else if body.hasSuffix("-"), body.count > 1 { negative = true; body = String(body.dropLast()) }
        else if body.hasPrefix("+") {
            // "+49 170 …" is a phone number, "+5" a change: only the latter has no spaces and a unit or decimals.
            guard percent || currency != nil else { return .text(raw) }
            body = String(body.dropFirst())
        }
        body = body.trimmingCharacters(in: .whitespaces)
        guard body.first?.isNumber == true, body.last?.isNumber == true,
              body.allSatisfy({ $0.isASCII && $0.isNumber || ".,' ".contains($0) }) else { return .text(raw) }
        guard let reading = digits(body, decimalComma: decimalComma) else { return .text(raw) }
        // Leading zeros (postcodes, account parts) and long digit runs (IBAN, order numbers) are names, not amounts.
        if reading.whole.count > 1, reading.whole.hasPrefix("0") { return .text(raw) }
        if reading.whole.count + reading.fraction.count > 15 { return .text(raw) }
        // "12.2026" is a month and a year, not an amount.
        if reading.fraction.count >= 4, reading.whole != "0" { return .text(raw) }
        // Spaces group digits in tax, phone and account numbers as much as in amounts: only a unit or decimals say
        // which. The same for more groups than any everyday amount has.
        if reading.grouped, currency == nil, !percent, reading.fraction.isEmpty,
           body.contains(" ") || body.contains("'") || reading.whole.count > 9 { return .text(raw) }
        let joined = reading.whole + (reading.fraction.isEmpty ? "" : "." + reading.fraction)
        guard var value = Decimal(string: joined, locale: Locale(identifier: "en_US_POSIX")) else { return .text(raw) }
        if negative { value = -value }
        let decimals = reading.fraction.count
        if percent { return .number(value / 100, .percent(decimals: decimals)) }
        if let currency { return .number(value, .currency(currency, decimals: decimals, grouped: reading.grouped)) }
        return .number(value, .plain(decimals: decimals, grouped: reading.grouped))
    }

    /// Whether these cells are written with a decimal comma (true) or point (false), judged only by cells that are a
    /// number as a whole and read one way on their own; `nil` when none says, or they disagree.
    public static func decimalComma(of values: [String]) -> Bool? {
        var comma = false, point = false
        for value in values {
            guard case .number(_, let style) = parse(value) else { continue }
            let decimals: Int = switch style {
            case .plain(let d, _), .percent(let d), .currency(_, let d, _): d
            }
            let marks = value.filter { $0 == "." || $0 == "," }
            guard let last = marks.last else { continue }
            // With decimals the last mark is the decimal one; without, the marks group thousands.
            if (last == ",") == (decimals > 0) { comma = true } else { point = true }
        }
        return comma == point ? nil : comma
    }

    /// "%", a currency sign or "": how one column's cells are written only speaks for cells of the same unit.
    static func unit(_ raw: String) -> String {
        if raw.contains("%") { return "%" }
        return currencies.first { raw.contains($0.key) }?.value ?? ""
    }

    private static func digits(_ body: String, decimalComma: Bool?) -> (whole: String, fraction: String, grouped: Bool)? {
        let separators = body.filter { !$0.isNumber }
        if separators.isEmpty { return (body, "", false) }
        var decimal: Character?
        if let last = separators.last, last == "," || last == "." {
            let tail = body[body.index(after: body.lastIndex(of: last)!)...]
            if separators.filter({ $0 == last }).count == 1 {
                let others = separators.dropLast()
                if !others.isEmpty || tail.count != 3 { decimal = last }
                else if body.hasPrefix("0") { decimal = last }
                else if let decimalComma {
                    if (last == ",") == decimalComma { decimal = last }
                } else { return nil }   // "1.234": thousand or one and a bit?
            }
        }
        let parts = decimal.map { body.split(separator: $0, omittingEmptySubsequences: false).map(String.init) } ?? [body]
        guard parts.count <= 2 else { return nil }
        let whole = parts[0]
        let groups = whole.split(whereSeparator: { !$0.isNumber }).map(String.init)
        let marks = Set(whole.filter { !$0.isNumber })
        if !marks.isEmpty {
            // Thousands: one kind of mark, groups of three after the first.
            guard marks.count == 1, groups.first.map({ (1...3).contains($0.count) }) == true,
                  groups.dropFirst().allSatisfy({ $0.count == 3 }), whole.filter({ !$0.isNumber }).count == groups.count - 1 else { return nil }
        }
        return (groups.joined(), parts.count == 2 ? parts[1] : "", !marks.isEmpty)
    }

    private static func isoDay(_ text: String) -> Int? {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]) else { return nil }
        return day(y, m, d)
    }

    /// "03.04.2026" is day.month.year wherever dots separate; two-digit years and slashes stay text.
    private static func germanDay(_ text: String) -> Int? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, (1...2).contains(parts[0].count), (1...2).contains(parts[1].count), parts[2].count == 4,
              let d = Int(parts[0]), let m = Int(parts[1]), let y = Int(parts[2]) else { return nil }
        return day(y, m, d)
    }

    private static func day(_ year: Int, _ month: Int, _ day: Int) -> Int? {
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
