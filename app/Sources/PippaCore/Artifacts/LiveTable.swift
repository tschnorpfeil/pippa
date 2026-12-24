import Foundation

/// A table from an answer that a person works with: sorted by a column, summed, copied. Numbers are read by
/// `CellValue.column`, a whole column at a time, so the table and the Excel file made from it always agree.
public struct LiveTable: Equatable, Sendable {
    public let table: DocumentTable
    /// Per column: a number in every filled cell. They stand flush right.
    public let isNumeric: [Bool]
    /// The rows at the end that sum up the others ("Summe", "Total"): they stay at the end and count in no sum.
    public let totals: Int

    public struct Sort: Equatable, Sendable {
        public var column: Int, ascending: Bool
        public init(column: Int, ascending: Bool) { self.column = column; self.ascending = ascending }

        /// What a click on a heading does: first up, then down, then back to the order of the answer.
        public static func next(_ sort: Sort?, click column: Int) -> Sort? {
            guard let sort, sort.column == column else { return Sort(column: column, ascending: true) }
            return sort.ascending ? Sort(column: column, ascending: false) : nil
        }
    }

    /// Under a selected column. `sum` and `average` only where they mean something.
    public struct Summary: Equatable, Sendable {
        public var count: Int
        public var sum: String?
        public var average: String?
    }

    public init(_ table: DocumentTable) {
        self.table = table
        var totals = 0
        while totals < table.rows.count - 1, Self.isTotal(table.rows[table.rows.count - 1 - totals]) { totals += 1 }
        self.totals = totals
        isNumeric = (0..<table.columnCount).map { column in
            let cells = Self.cells(table, column), values = CellValue.column(Self.bare(cells))
            let filled = cells.indices.filter { !Self.isBlank(cells[$0]) }
            return !filled.isEmpty && filled.allSatisfy { values[$0].isNumber }
        }
    }

    // MARK: Sorting

    /// The rows in this order, as indices into `table.rows`. Equal cells keep the order of the answer both ways; empty
    /// cells and the totals stay at the end.
    public func order(_ sort: Sort?) -> [Int] {
        let all = Array(table.rows.indices)
        guard let sort, (0..<table.columnCount).contains(sort.column) else { return all }
        let keys = keys(Self.cells(table, sort.column), numeric: isNumeric[sort.column])
        let body = all.dropLast(totals).sorted { a, b in
            if let up = Self.precedes(keys[a], keys[b], ascending: sort.ascending) { return up }
            return a < b
        }
        return body + all.suffix(totals)
    }

    public func sorted(_ sort: Sort?) -> DocumentTable {
        DocumentTable(title: table.title, header: table.header, rows: order(sort).map { table.rows[$0] })
    }

    private enum Key { case number(unit: Int, Decimal), date(Int), text(String), empty }

    /// `nil`: equal. Numbers stand before dates, dates before text, whichever way the column runs.
    private static func precedes(_ a: Key, _ b: Key, ascending: Bool) -> Bool? {
        func rank(_ key: Key) -> Int { switch key { case .number: 0; case .date: 1; case .text: 2; case .empty: 3 } }
        if rank(a) != rank(b) { return rank(a) < rank(b) }
        switch (a, b) {
        case (.number(let u, let x), .number(let v, let y)):
            // Euros and dollars have no common order: each unit stands together.
            if u != v { return u < v }
            return x == y ? nil : (x < y) == ascending
        case (.date(let x), .date(let y)): return x == y ? nil : (x < y) == ascending
        case (.text(let x), .text(let y)):
            let order = x.localizedStandardCompare(y)
            return order == .orderedSame ? nil : (order == .orderedAscending) == ascending
        default: return nil
        }
    }

    private func keys(_ cells: [String], numeric: Bool) -> [Key] {
        let values = CellValue.column(Self.bare(cells))
        let dates = numeric ? cells.map { _ in nil } : TableDates.read(cells)
        var units: [String] = []
        return cells.indices.map { index in
            if Self.isBlank(cells[index]) { return .empty }
            if let date = dates[index] { return .date(date) }
            switch values[index] {
            case .number(let value, let style):
                let unit = Self.unit(style)
                if !units.contains(unit) { units.append(unit) }
                return .number(unit: units.firstIndex(of: unit)!, value)
            case .date(let day): return .date(day * 1440)
            case .text: return .text(cells[index])
            }
        }
    }

    // MARK: Sum, average, count

    public func summary(of column: Int, decimalComma region: Bool = CellValue.regionUsesDecimalComma) -> Summary {
        let all = Self.cells(table, column)
        let rows = all.indices.dropLast(totals).filter { !Self.isBlank(all[$0]) }
        var summary = Summary(count: rows.count)
        // A subtotal further up would count twice.
        guard rows.count > 1, isNumeric.indices.contains(column), isNumeric[column],
              !table.rows.dropLast(totals).contains(where: Self.isTotal) else { return summary }
        let bare = Self.bare(all), values = CellValue.column(bare, decimalComma: region)
        var amounts: [(value: Decimal, style: CellValue.Style)] = []
        for row in rows {
            guard case .number(let value, let style) = values[row] else { return summary }
            amounts.append((value, style))
        }
        guard Set(amounts.map { Self.unit($0.style) }).count == 1 else { return summary }
        let meaning = Self.meaning(header: column < table.header.count ? table.header[column] : "", amounts.map(\.value),
                                   plain: amounts.allSatisfy { if case .plain(0, false) = $0.style { true } else { false } })
        guard meaning != .name else { return summary }
        let sum = amounts.reduce(Decimal(0)) { $0 + $1.value }, average = sum / Decimal(amounts.count)
        let writer = NumberWriter(sample: all[rows[0]], styles: amounts.map(\.style), comma: Self.usesComma(rows.map { bare[$0] }) ?? region)
        // Shares of one whole add up; growth rates do not.
        let isShare = { if case .percent = amounts[0].style { true } else { false } }()
        let isWhole = sum >= Decimal(string: "0.985")! && sum <= Decimal(string: "1.015")!
        if meaning == .amount, !isShare || isWhole { summary.sum = writer.text(sum, extraDecimals: 0) }
        summary.average = writer.text(average, extraDecimals: 2)
        return summary
    }

    private enum Meaning { case amount, level, name }

    /// Years, ranks and customer numbers are names made of digits; temperatures and ratings have an average, no sum.
    private static func meaning(header: String, _ values: [Decimal], plain: Bool) -> Meaning {
        let words = header.lowercased().split { !$0.isLetter && $0 != "#" && $0 != "°" }.map(String.init)
        let names: Set<String> = ["#", "pos", "position", "platz", "rang", "rank", "jahr", "year", "plz", "postleitzahl", "zip", "postcode", "kw",
                                  "woche", "week", "monat", "month", "tag", "day", "seite", "page", "kapitel", "chapter", "schritt", "step",
                                  "telefon", "phone", "konto", "version", "uhrzeit"]
        let numbers: Set<String> = ["nr", "no", "id", "nummer", "number"]
        let levels: Set<String> = ["temperatur", "temperature", "temp", "°", "°c", "°f", "bewertung", "rating", "note", "grade", "score", "alter", "age"]
        if plain {
            if words.count == 1, names.contains(words[0]) { return .name }
            if let last = words.last, numbers.contains(last) || last.hasSuffix("nummer") || last.hasSuffix("nr") { return .name }
            if values.allSatisfy({ $0 >= 1900 && $0 <= 2100 }) { return .name }
            if values.count > 2, values.indices.allSatisfy({ values[$0] == Decimal($0 + 1) }) { return .name }
        }
        return words.contains(where: levels.contains) ? .level : .amount
    }

    // MARK: Reading cells

    /// The cell says that there is nothing: it is not counted and stands last.
    static func isBlank(_ cell: String) -> Bool {
        let text = cell.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return text.isEmpty || ["-", "–", "—", "−", "n/a", "n. a.", "n.a.", "k. a.", "k.a.", "?", "…"].contains(text)
    }

    private static let totalWords: Set<String> = ["summe", "summen", "gesamt", "gesamtsumme", "gesamtbetrag", "insgesamt", "total", "totals", "sum",
                                                  "zwischensumme", "subtotal", "durchschnitt", "mittelwert", "average", "mean", "ø"]

    /// "Summe", "Total 2025", "Gesamt (netto)": the first filled cell starts with one of these words.
    static func isTotal(_ row: [String]) -> Bool {
        guard let first = row.first(where: { !isBlank($0) }) else { return false }
        let word = first.lowercased().split { !$0.isLetter }.first.map(String.init)
            ?? first.trimmingCharacters(in: .whitespaces).lowercased()
        return totalWords.contains(word) || (word == "grand" && first.lowercased().hasPrefix("grand total"))
    }

    private static func cells(_ table: DocumentTable, _ column: Int) -> [String] {
        table.rows.map { column < $0.count ? $0[column].trimmingCharacters(in: .whitespacesAndNewlines) : "" }
    }

    /// Amounts that all carry the same word behind them ("12 kg", "3,5 kg") without it, so that they read as numbers.
    private static func bare(_ cells: [String]) -> [String] {
        let filled = cells.filter { !isBlank($0) }
        guard let unit = filled.first.map(suffix), let start = unit.first, start.isLetter || start == "°", !unit.lowercased().hasPrefix("uhr"),
              filled.allSatisfy({ suffix($0) == unit }) else { return cells }
        let bare = cells.map { isBlank($0) ? $0 : String($0.dropLast(unit.count)).trimmingCharacters(in: .whitespaces) }
        return zip(cells, CellValue.column(bare)).allSatisfy { isBlank($0) || $1.isNumber } ? bare : cells
    }

    private static func suffix(_ cell: String) -> String {
        guard let digit = cell.lastIndex(where: \.isNumber) else { return "" }
        return cell[cell.index(after: digit)...].trimmingCharacters(in: .whitespaces)
    }

    private static func unit(_ style: CellValue.Style) -> String {
        switch style { case .plain: ""; case .percent: "%"; case .currency(let symbol, _, _): symbol }
    }

    /// How these cells write their decimals, where one says so.
    private static func usesComma(_ cells: [String]) -> Bool? {
        // The reading under both conventions differs exactly where the column does not say it.
        let comma = CellValue.column(cells, decimalComma: true), point = CellValue.column(cells, decimalComma: false)
        guard comma == point else { return nil }
        for (cell, value) in zip(cells, comma) {
            guard case .number(_, let style) = value, let mark = cell.last(where: { ".,".contains($0) }) else { continue }
            let decimals = switch style { case .plain(let d, _), .percent(let d), .currency(_, let d, _): d }
            return (mark == ",") == (decimals > 0)
        }
        return nil
    }

    /// Writes a sum the way the column writes its numbers: the same unit in the same place, the same marks.
    private struct NumberWriter {
        var prefix: String, suffix: String
        var comma: Bool, grouped: Bool, percent: Bool
        var decimals: Int

        init(sample: String, styles: [CellValue.Style], comma: Bool) {
            let first = sample.firstIndex(where: \.isNumber) ?? sample.startIndex
            let last = sample.lastIndex(where: \.isNumber) ?? sample.startIndex
            prefix = sample[..<first].filter { !"+-−(".contains($0) }
            suffix = sample[sample.index(after: last)...].filter { !"-−)".contains($0) }
            self.comma = comma
            decimals = 0; grouped = false; percent = false
            var marked = false
            for style in styles {
                switch style {
                case .plain(let d, let g): decimals = max(decimals, d); marked = marked || g
                case .percent(let d): decimals = max(decimals, d); percent = true
                case .currency(_, let d, let g): decimals = max(decimals, d); marked = marked || g; grouped = true
                }
            }
            grouped = grouped || marked
        }

        /// `extraDecimals`: an average of whole numbers may need more digits than they have.
        func text(_ value: Decimal, extraDecimals: Int) -> String {
            var value = percent ? value * 100 : value, rounded = Decimal()
            let digits = extraDecimals > 0 ? max(decimals, extraDecimals) : decimals
            NSDecimalRound(&rounded, &value, digits, .plain)
            let formatter = NumberFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.numberStyle = .decimal
            formatter.usesGroupingSeparator = grouped || abs(rounded) >= 10_000
            formatter.groupingSize = 3
            formatter.groupingSeparator = comma ? "." : ","
            formatter.decimalSeparator = comma ? "," : "."
            // Money keeps its two digits; another average shows only the digits it has.
            formatter.minimumFractionDigits = decimals
            formatter.maximumFractionDigits = digits
            let sign = rounded < 0 ? "−" : ""
            return sign + prefix + (formatter.string(from: abs(rounded) as NSDecimalNumber) ?? "\(abs(rounded))") + suffix
        }
    }
}

/// Dates in a table's column, for sorting only: German, English and ISO forms, with or without weekday, year and time.
enum TableDates {
    /// Minutes that order the cells; `nil` where a cell is no date. A column whose days and months cannot be told apart
    /// ("03/04/2026") is read the way the region writes dates.
    static func read(_ cells: [String], monthFirst region: Bool = regionWritesMonthFirst) -> [Int?] {
        let slashed = cells.map { numbers(slashes, in: $0) }
        let dayFirst = slashed.contains { ($0?[0] ?? 0) > 12 }, monthFirst = slashed.contains { ($0?[1] ?? 0) > 12 }
        let found = zip(cells, slashed).map { cell, parts -> Int? in
            if let parts {
                guard !(dayFirst && monthFirst) else { return nil }
                let first = monthFirst || (!dayFirst && region)
                let year = parts[2] < 100 ? parts[2] + 2000 : parts[2]
                guard let day = DayDate(year: year, month: first ? parts[0] : parts[1], day: first ? parts[1] : parts[0]) else { return nil }
                return minutes(day) + time(cell)
            }
            // The one date of the cell, and nothing else of weight beside it.
            let dates = DateEvidence.dates(in: cell)
            guard dates.count == 1, let match = dates.first, isPlain(cell.replacingCharacters(in: match.range, with: " ")) else { return nil }
            return minutes(match.value) + time(String(cell[match.range.upperBound...]))
        }
        if found.contains(where: { $0 != nil }) { return found }
        let short = cells.map(withoutYear)
        if short.contains(where: { $0 != nil }) { return short }
        // Only times: "9:30", "14 Uhr", "2 pm".
        let times = cells.map { cell -> Int? in
            guard LiveTable.isBlank(cell) || (isPlain(cell) && cell.range(of: #"\d:\d{2}|\d\s*(Uhr|am|pm)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
                                              && (clock(cell)?[0] ?? 25) < 25) else { return nil }
            return time(cell)
        }
        return times.contains { $0 == nil } ? cells.map { _ in nil } : times
    }

    static var regionWritesMonthFirst: Bool {
        let format = DateFormatter.dateFormat(fromTemplate: "yMd", options: 0, locale: .current) ?? ""
        return (format.firstIndex(of: "M") ?? format.endIndex) < (format.firstIndex(of: "d") ?? format.endIndex) && !format.hasPrefix("y")
    }

    private static func minutes(_ day: DayDate) -> Int { ((day.year * 12 + day.month) * 31 + day.day) * 1440 }

    /// "15.11.", "Fr., 14. Nov.", "Nov 3": in one column of such dates the year is the same.
    private static func withoutYear(_ cell: String) -> Int? {
        var day: Int?, month: Int?, rest = cell
        if let parts = numbers(dotted, in: cell) {
            (day, month) = (parts[0], parts[1])
            rest = cell.replacingOccurrences(of: #"(?<!\d)\d{1,2}\.\s?\d{1,2}\.(?!\d)"#, with: " ", options: .regularExpression)
        } else {
            let words = cell.lowercased().split { !$0.isLetter }.map(String.init)
            guard let word = words.last(where: { months[$0] != nil }), let parts = numbers(oneDay, in: cell) else { return nil }
            (day, month) = (parts[0], months[word])
            rest = cell.replacingOccurrences(of: word, with: " ", options: .caseInsensitive)
                .replacingOccurrences(of: #"(?<!\d)\d{1,2}(st|nd|rd|th)?(?!\d|:)\.?"#, with: " ", options: .regularExpression)
        }
        // A leap year: the 29th of February is a day too.
        guard let day, let month, let date = DayDate(year: 2000, month: month, day: day), isPlain(rest) else { return nil }
        return minutes(date) + time(rest)
    }

    private static let months = GermanText.months.merging(DateEvidence.englishMonths) { first, _ in first }
    private static let small: Set<String> = [
        "mo", "di", "mi", "do", "fr", "sa", "so", "montag", "dienstag", "mittwoch", "donnerstag", "freitag", "samstag", "sonnabend", "sonntag",
        "mon", "tue", "tues", "wed", "thu", "thur", "thurs", "fri", "sat", "sun", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday",
        "sunday", "um", "at", "uhr", "am", "pm", "h", "den", "der", "of", "on"]

    /// Beside a date only a weekday and a time may stand: "until 3 May 2026 at the latest" is a sentence.
    private static func isPlain(_ rest: String) -> Bool {
        let without = rest.replacingOccurrences(of: #"\d{1,2}[:.]\d{2}(:\d{2})?|\d{1,2}(?=\s*(Uhr|am|pm|h)\b)"#, with: " ", options: [.regularExpression, .caseInsensitive])
        return !without.contains(where: \.isNumber) && without.lowercased().split { !$0.isLetter }.allSatisfy { small.contains(String($0)) }
            && !without.contains { "–—-/".contains($0) }
    }

    private static func clock(_ text: String) -> [Int]? {
        numbers(hoursMinutes, in: text) ?? numbers(hours, in: text)
    }

    private static func time(_ text: String) -> Int {
        guard let parts = clock(text), parts[0] < 25, parts[1] < 60 else { return 0 }
        let half = text.range(of: #"\d\s*(am|pm)\b"#, options: [.regularExpression, .caseInsensitive]).map { text[$0].lowercased() }
        var hour = parts[0]
        if let half, half.hasSuffix("pm"), hour < 12 { hour += 12 } else if let half, half.hasSuffix("am"), hour == 12 { hour = 0 }
        return hour * 60 + parts[1]
    }

    private static func pattern(_ text: String) -> NSRegularExpression { try! NSRegularExpression(pattern: text, options: .caseInsensitive) }
    private static let slashes = pattern(#"^\D{0,6}(\d{1,2})/(\d{1,2})/(\d{4}|\d{2})\b"#)
    private static let dotted = pattern(#"(?<!\d)(\d{1,2})\.\s?(\d{1,2})\.(?!\d)"#)
    private static let oneDay = pattern(#"(?<!\d)(\d{1,2})(?!\d|:)"#)
    private static let hoursMinutes = pattern(#"(?<!\d)(\d{1,2})[:.](\d{2})(?!\d)"#)
    private static let hours = pattern(#"(?<!\d)(\d{1,2})()\s*(?:Uhr|am|pm|h)\b"#)

    /// The groups of the first match, as numbers (an empty group is 0).
    private static func numbers(_ pattern: NSRegularExpression, in text: String) -> [Int]? {
        guard text.contains(where: \.isNumber), let match = pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).flatMap { Int(text[$0]) } ?? 0 }
    }
}

extension DocumentTable {
    /// The table as other apps take it from the pasteboard: tab-separated for a spreadsheet's cells (the same guard
    /// against formulas as a CSV file), and as an HTML table for everything that keeps formatting.
    public var tabSeparated: String {
        ((header.isEmpty ? [] : [header]) + rows).map { row in
            row.map { CSVWriter.field($0.split(whereSeparator: \.isNewline).joined(separator: " ").replacingOccurrences(of: "\t", with: " "), separator: "\t") }
                .joined(separator: "\t")
        }.joined(separator: "\n")
    }

    public var html: String {
        let live = LiveTable(self)
        func row(_ cells: [String], _ tag: String) -> String {
            "<tr>" + (0..<columnCount).map { column in
                let text = column < cells.count ? cells[column] : ""
                // What looks like a formula is text, also in Excel.
                let style = (live.isNumeric[column] ? "text-align:right;" : "") + (CSVWriter.isFormula(text) ? "mso-number-format:'\\@';" : "")
                return "<\(tag)\(style.isEmpty ? "" : " style=\"\(style)\"")>" + ZipWriter.escape(text).replacingOccurrences(of: "\n", with: "<br>") + "</\(tag)>"
            }.joined() + "</tr>"
        }
        return "<meta charset=\"utf-8\"><table>" + (header.isEmpty ? "" : "<thead>" + row(header, "th") + "</thead>")
            + "<tbody>" + rows.map { row($0, "td") }.joined() + "</tbody></table>"
    }
}
