import Foundation

/// The sheet a document is made for, in points, with margins a letter would have.
public struct PaperSize: Equatable, Sendable {
    public struct Margins: Equatable, Sendable { public var top, left, bottom, right: Double }
    public var width, height: Double
    public var margins: Margins
    public var textWidth: Double { width - margins.left - margins.right }

    private static func mm(_ value: Double) -> Double { value * 72 / 25.4 }
    public static let a4 = PaperSize(width: 595.28, height: 841.89, margins: .init(top: mm(25), left: mm(25), bottom: mm(22), right: mm(20)))
    public static let letter = PaperSize(width: 612, height: 792, margins: .init(top: 72, left: 72, bottom: 72, right: 72))

    /// US Letter where it is the paper in the shops, A4 everywhere else.
    public static func of(_ locale: Locale = .current) -> PaperSize {
        ["US", "CA", "MX", "CL", "CO", "VE", "PH", "GT", "CR", "PA", "DO", "SV", "NI", "PR"].contains(locale.region?.identifier ?? "") ? .letter : .a4
    }
}

/// Column widths for a table: by each column's content, never narrower than its longest word where there is room.
enum ColumnWidths {
    static func fit(header: [String], rows: [[String]], columns: Int, total: Double, measure: (String) -> Double) -> [Double] {
        var natural = [Double](repeating: 0, count: columns), word = [Double](repeating: 0, count: columns)
        for row in [header] + rows {
            for (c, cell) in row.enumerated() where c < columns {
                for line in InlineText.plain(cell).split(separator: "\n") {
                    natural[c] = max(natural[c], measure(String(line)))
                    for part in line.split(separator: " ") { word[c] = max(word[c], measure(String(part))) }
                }
            }
        }
        for c in 0..<columns where natural[c] == 0 { natural[c] = total / Double(columns) / 2; word[c] = 0 }
        let sum = natural.reduce(0, +)
        if sum <= total { return natural.map { $0 + (total - sum) * $0 / sum } }
        // Too wide: every column gets its longest word first, the rest goes by how much each still wants.
        let floor = word.map { min($0, total / 2) }
        let floorSum = floor.reduce(0, +)
        if floorSum >= total { return floor.map { $0 * total / floorSum } }
        let extra = zip(natural, floor).map { max(0, $0 - $1) }, extraSum = extra.reduce(0, +)
        return zip(floor, extra).map { $0 + (total - floorSum) * (extraSum > 0 ? $1 / extraSum : 0) }
    }

    static func isNumberColumn(_ rows: [[String]], _ column: Int) -> Bool {
        let values = rows.compactMap { column < $0.count ? InlineText.plain($0[column]).trimmingCharacters(in: .whitespaces) : nil }.filter { !$0.isEmpty }
        // Once for the column: asking for every value reads the whole column each time.
        let comma = CellValue.decimalComma(of: values) ?? true
        return !values.isEmpty && values.allSatisfy { if case .text = CellValue.parse($0, decimalComma: comma) { false } else { true } }
    }
}
