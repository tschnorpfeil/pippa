import Foundation

/// A table from an answer that a person works with: sorted by a column, summed, copied. Its cells are read by
/// `ColumnReader`, a whole column at a time, so the table and the Excel file made from it always agree.
public struct LiveTable: Equatable, Sendable {
    public let table: DocumentTable
    /// Per column: a number in every filled cell. They stand flush right.
    public var isNumeric: [Bool] { columns.map(\.isNumeric) }
    /// How many rows at the end add up those above: they stay there however the table is sorted.
    public let totals: Int
    private let columns: [ColumnReader]
    /// Per column, the rows that add up others.
    private let sums: [Set<Int>]

    public struct Sort: Equatable, Sendable {
        public var column: Int, ascending: Bool
        public init(column: Int, ascending: Bool) { self.column = column; self.ascending = ascending }

        /// What a click on a heading does: first up, then down, then back to the order of the answer.
        public static func next(_ sort: Sort?, click column: Int) -> Sort? {
            guard let sort, sort.column == column else { return Sort(column: column, ascending: true) }
            return sort.ascending ? Sort(column: column, ascending: false) : nil
        }
    }

    /// Under the column a person chose. What a sum of it means is theirs to say; `count` says how many rows are in it.
    public struct Summary: Equatable, Sendable {
        public var count: Int
        public var sum: String?
        public var average: String?
        public var note: Note?
    }

    public enum Note: Equatable, Sendable {
        /// So many rows are the sum of others and not in it.
        case withoutTotals(Int)
        /// No sum: one row equals its neighbours and may be their total.
        case maybeTotal
        /// No sum: this cell is no number, or not in the unit of the others.
        case unclear(String)
    }

    public init(_ table: DocumentTable, decimalComma: Bool? = nil) {
        self.table = table
        columns = (0..<table.columnCount).map { column in ColumnReader(table.rows.map { column < $0.count ? $0[column] : "" }, decimalComma: decimalComma) }
        sums = columns.map { Self.sums(in: $0.amounts) }
        // One, two, three: with two rows above it the last one may just as well be the next.
        let ends = zip(columns, sums).filter { $0.amounts.count - $1.count > 2 }.reduce(into: Set<Int>()) { $0.formUnion($1.1) }
        totals = table.rows.indices.reversed().prefix { ends.contains($0) }.count
    }

    /// The rows that add up others, by arithmetic alone: the last one all rows, or each one its group, the rows since the
    /// one before it, or all rows so far. Only where the last row is one too: before other rows it may be a coincidence.
    private static func sums(in amounts: [(row: Int, value: Decimal)]) -> Set<Int> {
        let amounts = amounts.filter { $0.value != 0 }
        guard amounts.count > 2, let last = amounts.last else { return [] }
        if amounts.dropLast().reduce(0, { $0 + $1.value }) == last.value { return [last.row] }
        for least in [2, 1] {
            var found: Set<Int> = [], all = Decimal(0), group = Decimal(0), rows = 0, inGroup = 0
            for (row, value) in amounts {
                if (inGroup >= least && value == group) || (rows > 1 && value == all) { found.insert(row); (group, inGroup) = (0, 0) }
                else { all += value; group += value; rows += 1; inGroup += 1 }
            }
            // One row and the same amount once more: a group only where the last row adds up everything.
            if inGroup == 0, rows > 1, least > 1 || last.value == all { return found }
        }
        return []
    }

    // MARK: Sorting

    /// The rows in this order, as indices into `table.rows`. Equal cells keep the order of the answer both ways; empty
    /// cells stay at the end, the totals where they are.
    public func order(_ sort: Sort?) -> [Int] {
        let all = Array(table.rows.indices)
        guard let sort, (0..<table.columnCount).contains(sort.column) else { return all }
        let keys = keys(sort.column)
        let body = all.dropLast(totals).sorted { a, b in
            if let up = Self.precedes(keys[a], keys[b], ascending: sort.ascending) { return up }
            return a < b
        }
        return body + all.suffix(totals)
    }

    public func sorted(_ sort: Sort?) -> DocumentTable {
        DocumentTable(title: table.title, header: table.header, rows: order(sort).map { table.rows[$0] })
    }

    private enum Key { case number(unit: String, Decimal), date(Int), text(String), empty }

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

    private func keys(_ column: Int) -> [Key] {
        let column = columns[column], dates = column.isNumeric ? [] : TableDates.read(column.raws)
        return column.raws.indices.map { index in
            if ColumnReader.isBlank(column.raws[index]) { return .empty }
            if !dates.isEmpty, let date = dates[index] { return .date(date) }
            switch column.cells[index] {
            case .number(let value, let style): return .number(unit: style.unit, value)
            case .date(let day): return .date(day * 1440)
            case .text(let text): return .text(text)
            }
        }
    }

    // MARK: Sum, average, count

    public func summary(of index: Int) -> Summary {
        guard columns.indices.contains(index) else { return Summary(count: 0) }
        let column = columns[index], sums = sums[index], amounts = column.amounts.filter { !sums.contains($0.row) }.map(\.value)
        var summary = Summary(count: column.raws.dropLast(column.isNumeric ? 0 : totals).count { !ColumnReader.isBlank($0) })
        guard summary.count > 1 else { return summary }
        guard column.isNumeric else { summary.note = column.odd.map(Note.unclear); return summary }
        let styles = column.cells.compactMap { if case .number(_, let style) = $0 { style } else { nil } }, digits = styles.map(\.decimals).max() ?? 0
        // 1, 2, 3 are more likely three amounts than two and their total.
        let isChance = !sums.isEmpty && amounts.count == 2 && digits == 0 && amounts.allSatisfy { abs($0) < 100 }
        if isChance { summary.note = .maybeTotal; return summary }
        if !sums.isEmpty { (summary.note, summary.count) = (.withoutTotals(sums.count), amounts.count) }
        else if Self.holdsTotal(amounts, digits: digits) { summary.note = .maybeTotal; return summary }
        let sum = amounts.reduce(0, +)
        func text(_ value: Decimal, digits: Int) -> String { Self.write(value, like: styles, digits: digits, comma: column.comma ?? CSVWriter.usesDecimalComma()) }
        // Per cents of different things do not add up.
        if styles[0].unit != "%" { summary.sum = text(sum, digits: digits) }
        summary.average = text(sum / Decimal(amounts.count), digits: max(digits, 2))
        return summary
    }

    /// Whether one number is the sum of two or more right above or right below it. Parts that were rounded may miss it by
    /// their last digits. Of numbers with one or two digits some always add up by chance: there only the sum of all counts.
    public static func holdsTotal(_ all: [Decimal], digits: Int) -> Bool {
        let step = pow(Decimal(10), -digits)
        func follows(_ numbers: [Decimal]) -> Bool {
            // Sums from the first number on: two of them differ by the numbers between them.
            var first: [Decimal: Int] = [:], sum = Decimal(0)
            for (place, number) in numbers.enumerated() {
                let isSmall = abs(number) < 100 * step
                for miss in 0...(digits == 0 ? 0 : min(5, place / 2)) {
                    let off = step * Decimal(miss)
                    if [sum - number - off, sum - number + off].contains(where: { first[$0].map { $0 <= place - 2 && miss <= (place - $0) / 2 && (!isSmall || $0 == 0) } ?? false }) { return true }
                }
                // Of equal sums the first is the longest run.
                if first[sum] == nil { first[sum] = place }
                sum += number
            }
            return false
        }
        let numbers = all.filter { $0 != 0 }
        return follows(numbers) || follows(numbers.reversed())
    }

    /// A number the way its column writes them: the same unit in the same place, the same marks.
    private static func write(_ value: Decimal, like styles: [CellValue.Style], digits: Int, comma: Bool) -> String {
        var value = value, rounded = Decimal()
        NSDecimalRound(&rounded, &value, digits, .plain)
        // Digit by digit: a formatter reads long numbers as binary ones and loses their end.
        let parts = "\(abs(rounded))".split(separator: ".").map(String.init)
        var whole = parts[0], fraction = parts.count > 1 ? parts[1] : ""
        if styles.contains(where: { $0.grouped || $0.isMoney }) || abs(rounded) >= 10_000 {
            whole = String(whole.reversed().enumerated().flatMap { $0.offset > 0 && $0.offset % 3 == 0 ? [comma ? "." : ",", $0.element] : [$0.element] }.reversed())
        }
        // Money keeps its two digits; another average shows only the digits it has.
        while fraction.count < styles.map(\.decimals).max() ?? 0 { fraction += "0" }
        return (rounded < 0 ? "−" : "") + styles[0].before + whole + (fraction.isEmpty ? "" : (comma ? "," : ".") + fraction) + styles[0].after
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
        if let months = monthsOnly(cells) { return months }
        let short = cells.map(withoutYear)
        if short.contains(where: { $0 != nil }) { return short }
        // Only times: "9:30", "14 Uhr", "2 pm".
        let times = cells.map { cell -> Int? in
            guard ColumnReader.isBlank(cell) || (isPlain(cell) && cell.range(of: #"\d:\d{2}|\d\s*(Uhr|am|pm)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
                                              && (clock(cell)?[0] ?? 25) < 25) else { return nil }
            return time(cell)
        }
        return times.contains { $0 == nil } ? cells.map { _ in nil } : times
    }

    static var regionWritesMonthFirst: Bool {
        let format = DateFormatter.dateFormat(fromTemplate: "yMd", options: 0, locale: .current) ?? ""
        return (format.firstIndex(of: "M") ?? format.endIndex) < (format.firstIndex(of: "d") ?? format.endIndex) && !format.hasPrefix("y")
    }

    /// "3. Oktober 2026", also with its weekday, as a day of a spreadsheet. With anything else beside it the cell is text.
    static func day(_ cell: String) -> Int? {
        guard cell.contains(where: \.isLetter), cell.contains(where: \.isNumber) else { return nil }
        let dates = DateEvidence.dates(in: cell)
        guard dates.count == 1, let match = dates.first else { return nil }
        let rest = cell.replacingCharacters(in: match.range, with: " ")
        guard isPlain(rest), !rest.contains(where: \.isNumber) else { return nil }
        return CellValue.day(match.value.year, match.value.month, match.value.day)
    }

    /// "März", "Mrz. 2026", "03/2026": a column of months, all with their year or all without.
    private static func monthsOnly(_ cells: [String]) -> [Int?]? {
        var withYear: Set<Bool> = []
        let found = cells.map { cell -> Int? in
            guard !ColumnReader.isBlank(cell) else { return nil }
            var month: Int?, year: Int?
            if let parts = numbers(monthYear, in: cell) { (month, year) = (parts[0], parts[1]) }
            else if let parts = numbers(yearMonth, in: cell) { (year, month) = (parts[0], parts[1]) }
            else {
                let words = cell.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
                guard (1...2).contains(words.count), let named = months[words[0]] else { return nil }
                if words.count == 2 { guard words[1].count == 4, let number = Int(words[1]) else { return nil }; year = number }
                month = named
            }
            guard let month, (1...12).contains(month) else { return nil }
            withYear.insert(year != nil)
            return ((year ?? 0) * 12 + month) * 31 * 1440
        }
        return withYear.count == 1 && zip(cells, found).allSatisfy { ColumnReader.isBlank($0) || $1 != nil } ? found : nil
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

    static let months = GermanText.months.merging(DateEvidence.englishMonths) { first, _ in first }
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
    private static let monthYear = pattern(#"^\s*(\d{1,2})[./](\d{4})\s*$"#)
    private static let yearMonth = pattern(#"^\s*(\d{4})-(\d{2})\s*$"#)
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
