import Foundation

/// A table from an answer that a person works with: sorted by a column, summed, copied. Its cells are read by
/// `ColumnReader`, a whole column at a time, so the table and the Excel file made from it always agree.
public struct LiveTable: Equatable, Sendable {
    public let table: DocumentTable
    /// Per column: a number in every filled cell. They stand flush right.
    public let isNumeric: [Bool]
    /// The rows whose label says that they add up others ("Summe", "Total"): they count in no sum.
    private let totalRows: Set<Int>
    /// Those of them at the top and at the end: they stay there however the table is sorted.
    private let heads: Int
    public let totals: Int
    /// What a column of numbers leaves open, as the answer around the table says it (`NumberConvention`).
    public let decimalComma: Bool?
    /// Per column.
    private let values: [[CellValue]]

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
        /// What to know about them.
        public var notes: [Note] = []
    }

    public enum Note: Equatable, Sendable {
        /// Rows that say they are a total are not in it.
        case withoutTotals
        /// One row equals the rows beside it, and nothing says whether it is their total.
        case maybeTotal
        /// Why there is no sum: this number could be two different ones.
        case unclear(String)
    }

    public init(_ table: DocumentTable, decimalComma: Bool? = CellValue.regionUsesDecimalComma) {
        self.table = table
        self.decimalComma = decimalComma
        let named = table.rows.indices.filter { Self.isTotal(table.rows[$0]) }
        // Where every label says it ("Haus A gesamt", "Haus B gesamt"), it is what the rows are about.
        let totalRows = named.count < table.rows.count ? Set(named) : []
        self.totalRows = totalRows
        heads = table.rows.indices.prefix { totalRows.contains($0) }.count
        totals = table.rows.indices.reversed().prefix { totalRows.contains($0) }.count
        let cells = (0..<table.columnCount).map { Self.cells(table, $0) }, values = cells.map { ColumnReader.read($0, decimalComma: decimalComma) }
        self.values = values
        isNumeric = cells.indices.map { Self.isNumeric(cells[$0], values[$0]) }
    }

    private static func isNumeric(_ cells: [String], _ values: [CellValue]) -> Bool {
        let filled = cells.indices.filter { !isBlank(cells[$0]) }
        return !filled.isEmpty && filled.allSatisfy { values[$0].isNumber }
    }

    // MARK: Sorting

    /// The rows in this order, as indices into `table.rows`. Equal cells keep the order of the answer both ways; empty
    /// cells stay at the end, the totals where they are.
    public func order(_ sort: Sort?) -> [Int] {
        let all = Array(table.rows.indices)
        guard let sort, (0..<table.columnCount).contains(sort.column) else { return all }
        let keys = keys(sort.column)
        let body = all.dropFirst(heads).dropLast(totals).sorted { a, b in
            if let up = Self.precedes(keys[a], keys[b], ascending: sort.ascending) { return up }
            return a < b
        }
        return all.prefix(heads) + body + all.suffix(totals)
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

    private func keys(_ column: Int) -> [Key] {
        let cells = Self.cells(table, column), values = values[column]
        let dates = isNumeric[column] ? cells.map { _ in nil } : TableDates.read(cells)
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

    public func summary(of column: Int) -> Summary {
        guard values.indices.contains(column) else { return Summary(count: 0) }
        let all = Self.cells(table, column), values = values[column]
        let rows = all.indices.filter { !totalRows.contains($0) && !Self.isBlank(all[$0]) }
        var summary = Summary(count: rows.count)
        if isNumeric[column], totalRows.contains(where: { !Self.isBlank(all[$0]) }) { summary.notes.append(.withoutTotals) }
        guard rows.count > 1 else { return summary }
        guard isNumeric[column] else {
            // Each cell is a number, but not all of them written one way, or nobody says which: then none is guessed.
            let both = rows.map { row in [true, false].map { ColumnReader.read([all[row]], decimalComma: $0)[0] } }
            if both.allSatisfy({ $0.contains(where: \.isNumber) }), let open = zip(rows, both).first(where: { $1[0] != $1[1] })?.0 { summary.notes.append(.unclear(all[open])) }
            return summary
        }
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
        let writer = NumberWriter(sample: all[rows[0]], styles: amounts.map(\.style), comma: Self.usesComma(all) ?? decimalComma ?? CellValue.regionUsesDecimalComma)
        // Shares of one whole add up; growth rates do not.
        let isShare = { if case .percent = amounts[0].style { true } else { false } }()
        let isWhole = sum >= Decimal(string: "0.985")! && sum <= Decimal(string: "1.015")!
        if meaning == .amount, !isShare || isWhole {
            summary.sum = writer.text(sum, extraDecimals: 0)
            if Self.holdsTotal(amounts.map(\.value), digits: amounts.map { Self.decimals($0.style) }.max() ?? 0) { summary.notes.append(.maybeTotal) }
        }
        summary.average = writer.text(average, extraDecimals: 2)
        return summary
    }

    /// Whether one number is the sum of two or more right above or right below it. Parts that were rounded may miss it by
    /// their last digits.
    public static func holdsTotal(_ all: [Decimal], digits: Int) -> Bool {
        let step = pow(Decimal(10), -digits)
        func follows(_ numbers: [Decimal]) -> Bool {
            // Sums from the first number on: two of them differ by the numbers between them.
            var first: [Decimal: Int] = [:], sum = Decimal(0)
            for (place, number) in numbers.enumerated() {
                for miss in 0...(digits == 0 ? 0 : min(5, place / 2)) {
                    let off = step * Decimal(miss)
                    if [sum - number - off, sum - number + off].contains(where: { first[$0].map { $0 <= place - 2 && miss <= (place - $0) / 2 } ?? false }) { return true }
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
    static func isBlank(_ cell: String) -> Bool { ColumnReader.isBlank(cell) }

    /// Anywhere in a label, at its beginning, or at its end.
    private static let totalWords: Set<String> = ["summe", "summen", "gesamt", "insgesamt", "insges", "total", "totals", "subtotal", "sum", "overall", "altogether",
                                                  "netto", "brutto", "saldo"]
    private static let firstWords: Set<String> = ["net", "gross", "balance", "durchschnitt", "mittelwert", "average", "mean", "ø", "zusammen"]
    /// "Gesamtkosten", "Endbetrag", "Nettopreis"; but not "Gesamtschule", "Nettokaltmiete" or "Bruttolohn".
    private static let beginnings = ["gesamt", "end", "netto", "brutto", "total", "rechnungs", "zwischen"]
    private static let endings = ["betrag", "kosten", "preis", "wert", "ergebnis", "umsatz", "stand", "aufwand", "ausgaben", "einnahmen", "gewinn", "zahl", "menge", "dauer",
                                  "zeit", "stunden", "gewicht", "verbrauch", "fläche", "strecke", "rechnung", "bestand", "punkte", "volumen", "leistung"]

    /// Whether the row's label, its first cell with words, says that the row adds up others. The word decides, not the numbers.
    static func isTotal(_ row: [String]) -> Bool {
        guard let label = row.first(where: { !isBlank($0) && $0.contains { $0.isLetter || "∑ø".contains($0) } })?.lowercased() else { return false }
        if label.contains("σ") || label.contains("∑") { return true }
        let words = label.split { !$0.isLetter }.map(String.init)
        guard let first = words.first, let last = words.last else { return false }
        return firstWords.contains(first) || last == "zusammen" || words.contains { word in
            totalWords.contains(word) || word.hasSuffix("summe") || word.hasSuffix("saldo")
                || beginnings.contains { word.hasPrefix($0) && endings.contains(String(word.dropFirst($0.count))) }
        }
    }

    private static func cells(_ table: DocumentTable, _ column: Int) -> [String] {
        table.rows.map { column < $0.count ? $0[column].trimmingCharacters(in: .whitespacesAndNewlines) : "" }
    }

    private static func unit(_ style: CellValue.Style) -> String {
        switch style { case .plain: ""; case .percent: "%"; case .currency(let symbol, _, _): symbol; case .measure(let before, let after, _, _): before + after }
    }

    /// Digits behind the decimal mark of the value, which for a percentage is a hundredth.
    private static func decimals(_ style: CellValue.Style) -> Int {
        switch style { case .plain(let d, _), .currency(_, let d, _), .measure(_, _, let d, _): d; case .percent(let d): d + 2 }
    }

    /// How these cells write their decimals, where one says so.
    private static func usesComma(_ cells: [String]) -> Bool? {
        for cell in cells where !isBlank(cell) {
            let number = ColumnReader.parts(cell).map { $0.number + " €" } ?? cell
            if let says = CellValue.convention(of: number) { return says.comma }
        }
        return cells.contains { $0.hasPrefix("$") || $0.hasPrefix("£") } ? false : nil
    }

    /// Writes a sum the way the column writes its numbers: the same unit in the same place, the same marks.
    private struct NumberWriter {
        var prefix: String, suffix: String
        var comma: Bool, grouped: Bool, percent: Bool
        var decimals: Int

        init(sample: String, styles: [CellValue.Style], comma: Bool) {
            if case .measure(let before, let after, _, _)? = styles.first {
                (prefix, suffix) = (before, after)
            } else {
                let first = sample.firstIndex(where: \.isNumber) ?? sample.startIndex
                let last = sample.lastIndex(where: \.isNumber) ?? sample.startIndex
                prefix = sample[..<first].filter { !"+-−(".contains($0) }
                suffix = sample[sample.index(after: last)...].filter { !"-−)".contains($0) }
            }
            self.comma = comma
            decimals = 0; grouped = false; percent = false
            var marked = false
            for style in styles {
                switch style {
                case .plain(let d, let g): decimals = max(decimals, d); marked = marked || g
                case .percent(let d): decimals = max(decimals, d); percent = true
                case .currency(_, let d, let g): decimals = max(decimals, d); marked = marked || g; grouped = true
                case .measure(_, _, let d, let g): decimals = max(decimals, d); marked = marked || g
                }
            }
            grouped = grouped || marked
        }

        /// `extraDecimals`: an average of whole numbers may need more digits than they have.
        func text(_ value: Decimal, extraDecimals: Int) -> String {
            var value = percent ? value * 100 : value, rounded = Decimal()
            let digits = extraDecimals > 0 ? max(decimals, extraDecimals) : decimals
            NSDecimalRound(&rounded, &value, digits, .plain)
            // Digit by digit: a formatter reads long numbers as binary ones and loses their end.
            let parts = "\(abs(rounded))".split(separator: ".").map(String.init)
            var whole = parts[0], fraction = parts.count > 1 ? parts[1] : ""
            if grouped || abs(rounded) >= 10_000 {
                whole = String(whole.reversed().enumerated().flatMap { $0.offset > 0 && $0.offset % 3 == 0 ? [comma ? "." : ",", $0.element] : [$0.element] }.reversed())
            }
            // Money keeps its two digits; another average shows only the digits it has.
            while fraction.count < decimals { fraction += "0" }
            let sign = rounded < 0 ? "−" : ""
            return sign + prefix + whole + (fraction.isEmpty ? "" : (comma ? "," : ".") + fraction) + suffix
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
        if let months = monthsOnly(cells) { return months }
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
