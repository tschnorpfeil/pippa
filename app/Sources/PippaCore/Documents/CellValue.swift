import Foundation

/// What a table cell means in a spreadsheet. A value is a number or a date only when its spelling allows one reading;
/// everything else stays the text as written. Text is never a formula.
public enum CellValue: Equatable, Sendable {
    public enum Style: Equatable, Sendable {
        case plain(decimals: Int, grouped: Bool)
        case percent(decimals: Int)
        case currency(String, decimals: Int, grouped: Bool)
        /// "12 kg": the words around the number, which every cell of its column carries (`ColumnReader`).
        case measure(before: String, after: String, decimals: Int, grouped: Bool)
    }
    case text(String)
    case number(Decimal, Style)
    /// Days since 1899-12-30, Excel's zero.
    case date(Int)

    public var isNumber: Bool { if case .number = self { true } else { false } }

    private static let currencies = ["€": "€", "EUR": "€", "$": "$", "USD": "$", "£": "£", "GBP": "£", "CHF": "CHF"]

    /// The region's own decimal mark, where a column does not say which it uses.
    public static var regionUsesDecimalComma: Bool { Locale.current.decimalSeparator == "," }

    /// One cell on its own (`column` with just this one).
    public static func parse(_ raw: String, decimalComma: Bool = regionUsesDecimalComma) -> CellValue {
        column([raw], decimalComma: decimalComma)[0]
    }

    /// A column's cells, read with one convention. Only cells that are a number as a whole (sign, currency or percent)
    /// say which: the one, German or English, that explains every one of them; with neither, the column stays text.
    /// Where both would do, "$" or "£" before a number means English, otherwise `decimalComma` decides: what the text around
    /// it says (`NumberConvention`), or the region. `nil`: nobody knows, and the column stays text.
    /// When in doubt a cell stays text: a wrong number is worse than a text cell.
    public static func column(_ raws: [String], decimalComma region: Bool? = regionUsesDecimalComma) -> [CellValue] {
        var result = raws.map { CellValue.text($0) }
        var numbers: [(index: Int, cell: Written, german: Reading?, english: Reading?)] = []
        for (index, raw) in raws.enumerated() {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let day = isoDay(text) ?? germanDay(text) { result[index] = .date(day); continue }
            guard let cell = written(text) else { continue }
            let german = read(cell, comma: true), english = read(cell, comma: false)
            if german != nil || english != nil { numbers.append((index, cell, german, english)) }
        }
        func explains(_ readings: [Reading?]) -> Bool {
            let found = readings.compactMap { $0 }
            // Three digits and two behind the same mark are not one decimal format ("0,125" groups nothing).
            return found.count == readings.count
                && !(found.contains { $0.fraction.count == 3 && $0.whole != "0" } && found.contains { (1...2).contains($0.fraction.count) })
        }
        let german = explains(numbers.map(\.german)), english = explains(numbers.map(\.english))
        let comma: Bool
        switch (german, english) {
        case (false, false): return result
        case (true, false): comma = true
        case (false, true): comma = false
        case (true, true):
            if numbers.contains(where: { ["$", "£"].contains($0.cell.leadingCurrency) }) { comma = false }
            else if let region { comma = region }
            else if numbers.allSatisfy({ $0.german == $0.english }) { comma = false }
            else { return result }
        }
        // A mark only one convention explains: the column itself says how it writes.
        let shown = numbers.contains { ($0.german == nil) != ($0.english == nil) && ($0.german ?? $0.english)!.fraction.count < 4 }
        for number in numbers {
            guard let reading = comma ? number.german : number.english else { continue }
            // "1.0856" where the comma is the decimal mark may be a section or a version.
            if reading.fraction.count >= 4, reading.whole != "0", comma != region, !shown { continue }
            if let value = value(number.cell, reading) { result[number.index] = value }
        }
        return result
    }

    /// What a cell says about how its text writes numbers, where it reads only one way. `isForeign`: dollars and pounds are
    /// written the English way in any text and say nothing about the rest of it.
    static func convention(of raw: String) -> (comma: Bool, isAmount: Bool, isForeign: Bool)? {
        guard let cell = written(raw.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        let german = read(cell, comma: true), english = read(cell, comma: false)
        guard (german == nil) != (english == nil), (german ?? english)!.fraction.count < 4 else { return nil }
        return (german != nil, cell.currency != nil || cell.percent, ["$", "£"].contains(cell.leadingCurrency))
    }

    /// A cell that is shaped like a number, before any convention reads its marks.
    private struct Written {
        var body: String
        var negative = false, percent = false
        var currency: String?
        var leadingCurrency: String?
        /// "+49…" is a phone number; "+5 €" and "+2,5" are amounts.
        var plus = false
    }

    private struct Reading: Equatable {
        var whole: String, fraction: String
        var grouped: Bool
    }

    private static func written(_ text: String) -> Written? {
        var body = text.replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: "\u{202F}", with: " ")
        body = body.replacingOccurrences(of: "\u{2212}", with: "-")
        var cell = Written(body: "")
        var bracketed = false
        if body.hasPrefix("("), body.hasSuffix(")") { bracketed = true; body = String(body.dropFirst().dropLast()) }
        func sign() {
            body = body.trimmingCharacters(in: .whitespaces)
            if body.hasPrefix("-") { cell.negative = true; body = String(body.dropFirst()) }
            else if body.hasPrefix("+") { cell.plus = true; body = String(body.dropFirst()) }
            body = body.trimmingCharacters(in: .whitespaces)
        }
        sign()
        if body.hasSuffix("%") { cell.percent = true; body = String(body.dropLast()) }
        else {
            for (mark, symbol) in currencies.sorted(by: { $0.key.count > $1.key.count }) {
                if body.hasPrefix(mark) { cell.currency = symbol; cell.leadingCurrency = symbol; body = String(body.dropFirst(mark.count)); break }
                if body.hasSuffix(mark) { cell.currency = symbol; body = String(body.dropLast(mark.count)); break }
            }
        }
        if !cell.negative, !cell.plus { sign() }
        body = body.trimmingCharacters(in: .whitespaces)
        if body.hasSuffix("-"), !cell.negative { cell.negative = true; body = String(body.dropLast()).trimmingCharacters(in: .whitespaces) }
        if bracketed {
            // Accounting writes a negative amount so; a bare "(3)" is a footnote.
            guard !cell.negative, !cell.plus, cell.currency != nil || body.contains(",") || body.contains(".") else { return nil }
            cell.negative = true
        }
        guard body.first?.isNumber == true, body.last?.isNumber == true,
              body.allSatisfy({ $0.isASCII && $0.isNumber || ".,' ".contains($0) }) else { return nil }
        if cell.plus, cell.currency == nil, !cell.percent, !body.contains(","), !body.contains(".") { return nil }
        // "12.2026" is a month and a year, not an amount.
        if cell.currency == nil, !cell.percent,
           body.range(of: #"^(0?[1-9]|1[0-2])[.,](19|20)[0-9][0-9]$"#, options: .regularExpression) != nil { return nil }
        cell.body = body
        return cell
    }

    /// The digits under one convention: German groups with "." and has a decimal comma, English the other way round;
    /// spaces and apostrophes group under both. `nil`: it does not explain this cell, or the cell is no amount.
    private static func read(_ cell: Written, comma: Bool) -> Reading? {
        let decimal: Character = comma ? "," : ".", group: Character = comma ? "." : ","
        let parts = cell.body.split(separator: decimal, omittingEmptySubsequences: false).map(String.init)
        guard parts.count <= 2 else { return nil }
        let fraction = parts.count == 2 ? parts[1] : ""
        guard fraction.allSatisfy(\.isNumber), parts.count == 1 || !fraction.isEmpty else { return nil }
        let marks = parts[0].filter { !$0.isNumber }
        let groups = parts[0].split(omittingEmptySubsequences: false) { !$0.isNumber }.map(String.init)
        if !marks.isEmpty {
            // One kind of mark, groups of three after the first, which does not start with a zero.
            guard Set(marks).count == 1, marks.first == group || marks.first == " " || marks.first == "'",
                  (1...3).contains(groups[0].count), !groups[0].hasPrefix("0"),
                  groups.dropFirst().allSatisfy({ $0.count == 3 }) else { return nil }
        }
        let whole = groups.joined()
        // Leading zeros (postcodes, account parts) and long digit runs (IBAN, order numbers) are names, not amounts.
        if whole.isEmpty || (whole.count > 1 && whole.hasPrefix("0")) || whole.count + fraction.count > 15 { return nil }
        // Spaces group digits in tax, phone and account numbers as much as in amounts: only a unit or decimals say
        // which. The same for more groups than any everyday amount has.
        if !marks.isEmpty, cell.currency == nil, !cell.percent, fraction.isEmpty,
           marks.first == " " || marks.first == "'" || whole.count > 9 { return nil }
        return Reading(whole: whole, fraction: fraction, grouped: !marks.isEmpty)
    }

    private static func value(_ cell: Written, _ reading: Reading) -> CellValue? {
        let joined = reading.whole + (reading.fraction.isEmpty ? "" : "." + reading.fraction)
        guard var value = Decimal(string: joined, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        if cell.negative { value = -value }
        let decimals = reading.fraction.count
        if cell.percent { return .number(value / 100, .percent(decimals: decimals)) }
        if let currency = cell.currency { return .number(value, .currency(currency, decimals: decimals, grouped: reading.grouped)) }
        return .number(value, .plain(decimals: decimals, grouped: reading.grouped))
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
