import Foundation

/// A table as CSV: UTF-8 with a byte order mark (Excel reads umlauts), CRLF, quoted where needed. Where the decimal comma
/// is used (`semicolon`), the separator is ";", as Excel there expects. A text that would start a formula gets a
/// leading apostrophe.
public enum CSVWriter {
    public static func data(_ tables: [DocumentTable], semicolon: Bool = usesDecimalComma()) -> Data {
        data(tables, separator: semicolon ? ";" : ",")
    }

    static func data(_ tables: [DocumentTable], separator: String) -> Data {
        var lines: [String] = []
        for (index, table) in tables.enumerated() {
            if index > 0 { lines.append("") }
            for row in (table.header.isEmpty ? [] : [table.header]) + table.rows {
                lines.append(row.map { field($0, separator: separator) }.joined(separator: separator))
            }
        }
        return Data(("\u{FEFF}" + lines.joined(separator: "\r\n") + "\r\n").utf8)
    }

    public static func usesDecimalComma(_ locale: Locale = .current) -> Bool { locale.decimalSeparator == "," }

    /// A spreadsheet runs what starts with = + - @ (also after a tab, a return, spaces or a quote). A plain number keeps its sign.
    static func isFormula(_ value: String) -> Bool {
        let value = value.drop { " \u{00A0}\"\t\r\n\r\n".contains($0) }
        guard let first = value.unicodeScalars.first, "=+-@".unicodeScalars.contains(first) else { return false }
        return !CellValue.isAmount(String(value)) && (value.count > 1 || first != "-")
    }

    /// The app that reads the file may take another mark for the next cell, whatever the quotes say: then a formula starts
    /// inside this one. "5,- €" is a price.
    private static let inside = try! NSRegularExpression(pattern: #"([;,\t\r\n][\s\x{A0}"]*)(?!- ?€?\z)([=+@-])"#)

    /// "+49 30 1234567", "+49 (0)30 1234567": digits in groups, nothing a spreadsheet could calculate, and an apostrophe would
    /// be in the way of a call. "+49-30-1234567" and "+49/30/1234567" are sums to it.
    private static func isPhoneNumber(_ value: String) -> Bool { value.wholeMatch(of: /\ *\+[0-9]+(?:\ (?:\(0\)\ ?)?[0-9]+)*/) != nil }

    static func field(_ raw: String, separator: String) -> String {
        var value = isFormula(raw) && !isPhoneNumber(raw) ? "'" + raw : raw
        if !CellValue.isAmount(raw) { value = inside.stringByReplacingMatches(in: value, range: NSRange(value.startIndex..., in: value), withTemplate: "$1'$2") }
        if value.contains(separator) || value.contains("\"") || value.contains("\n") || value.contains("\r") {
            value = "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }
}
