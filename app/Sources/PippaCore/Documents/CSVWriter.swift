import Foundation

/// A table as CSV: UTF-8 with a byte order mark (Excel reads umlauts), CRLF, quoted where needed. Where the decimal comma
/// is used (`semicolon`), the separator is ";", as Excel there expects. A text that would start a formula gets a
/// leading apostrophe.
public enum CSVWriter {
    public static func data(_ tables: [DocumentTable], semicolon: Bool = usesDecimalComma()) -> Data {
        let separator = semicolon ? ";" : ","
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

    static func field(_ raw: String, separator: String) -> String {
        var value = raw
        // A spreadsheet runs what starts with = + - @ (also after a tab or return). A plain number keeps its sign.
        if let first = value.unicodeScalars.first, "=+-@\t\r".unicodeScalars.contains(first), !CellValue.parse(value).isNumber,
           value.count > 1 || first != "-" {
            value = "'" + value
        }
        if value.contains(separator) || value.contains("\"") || value.contains("\n") || value.contains("\r") {
            value = "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }
}
