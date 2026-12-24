import Foundation

/// A workbook with one sheet per table. Numbers are numbers and dates are dates where the text allows one reading
/// (`ColumnReader`, the same as on screen); every other cell is a string. No cell is ever written as a formula.
public enum XLSXWriter {
    public static func data(_ tables: [DocumentTable], decimalComma: Bool? = CellValue.regionUsesDecimalComma) -> Data {
        var formats: [String] = []   // custom number formats, ids from 164
        var styles: [(format: Int, bold: Bool)] = [(0, false), (0, true)]
        func style(_ code: String) -> Int {
            let id: Int
            if code == "date" { id = 14 }
            else {
                if !formats.contains(code) { formats.append(code) }
                id = 164 + formats.firstIndex(of: code)!
            }
            if let index = styles.firstIndex(where: { $0.format == id && !$0.bold }) { return index }
            styles.append((id, false))
            return styles.count - 1
        }
        let names = sheetNames(tables)
        var sheets: [String] = []
        for table in tables {
            let columns = table.columnCount
            let values: [[CellValue]] = (0..<columns).map { column in
                ColumnReader.read(table.rows.map { column < $0.count ? $0[column] : "" }, decimalComma: decimalComma)
            }
            var widths = [Int](repeating: 8, count: columns)
            var xml: [String] = []
            let header = table.header.isEmpty ? [] : [table.header]
            for (r, row) in (header + table.rows).enumerated() {
                var cells = ""
                for (c, raw) in row.enumerated() {
                    widths[c] = max(widths[c], min(60, (raw.split(separator: "\n").map(\.count).max() ?? 0) + 3))
                    let at = reference(column: c, row: r)
                    let isHeader = r < header.count
                    switch isHeader ? .text(raw) : values[c][r - header.count] {
                    case .text(let text):
                        if text.isEmpty { continue }
                        cells += "<c r=\"\(at)\" t=\"inlineStr\"\(isHeader ? " s=\"1\"" : "")><is><t xml:space=\"preserve\">\(ZipWriter.escape(String(text.prefix(32_767))))</t></is></c>"
                    case .number(let value, let kind):
                        cells += "<c r=\"\(at)\" s=\"\(style(code(kind)))\"><v>\(NSDecimalNumber(decimal: value).description(withLocale: Locale(identifier: "en_US_POSIX")))</v></c>"
                    case .date(let serial):
                        cells += "<c r=\"\(at)\" s=\"\(style("date"))\"><v>\(serial)</v></c>"
                    }
                }
                xml.append("<row r=\"\(r + 1)\">\(cells)</row>")
            }
            let cols = columns == 0 ? "" : "<cols>" + widths.enumerated().map { "<col min=\"\($0 + 1)\" max=\"\($0 + 1)\" width=\"\($1)\" customWidth=\"1\"/>" }.joined() + "</cols>"
            let frozen = header.isEmpty ? "" : "<sheetViews><sheetView workbookViewId=\"0\"><pane ySplit=\"1\" topLeftCell=\"A2\" activePane=\"bottomLeft\" state=\"frozen\"/></sheetView></sheetViews>"
            sheets.append(prolog + "<worksheet xmlns=\"\(main)\">\(frozen)\(cols)<sheetData>\(xml.joined())</sheetData></worksheet>")
        }

        var entries: [(String, String)] = []
        entries.append(("[Content_Types].xml", prolog + "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">"
            + "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/>"
            + "<Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/>"
            + "<Override PartName=\"/xl/styles.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml\"/>"
            + sheets.indices.map { "<Override PartName=\"/xl/worksheets/sheet\($0 + 1).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>" }.joined()
            + "</Types>"))
        entries.append(("_rels/.rels", prolog + "<Relationships xmlns=\"\(packageRels)\"><Relationship Id=\"rId1\" Type=\"\(officeRels)/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>"))
        entries.append(("xl/workbook.xml", prolog + "<workbook xmlns=\"\(main)\" xmlns:r=\"\(officeRels)\"><sheets>"
            + names.enumerated().map { "<sheet name=\"\(ZipWriter.escape($1))\" sheetId=\"\($0 + 1)\" r:id=\"rId\($0 + 1)\"/>" }.joined()
            + "</sheets></workbook>"))
        entries.append(("xl/_rels/workbook.xml.rels", prolog + "<Relationships xmlns=\"\(packageRels)\">"
            + sheets.indices.map { "<Relationship Id=\"rId\($0 + 1)\" Type=\"\(officeRels)/worksheet\" Target=\"worksheets/sheet\($0 + 1).xml\"/>" }.joined()
            + "<Relationship Id=\"rId\(sheets.count + 1)\" Type=\"\(officeRels)/styles\" Target=\"styles.xml\"/></Relationships>"))
        let numFmts = formats.isEmpty ? "" : "<numFmts count=\"\(formats.count)\">" + formats.enumerated().map { "<numFmt numFmtId=\"\(164 + $0)\" formatCode=\"\(ZipWriter.escape($1))\"/>" }.joined() + "</numFmts>"
        entries.append(("xl/styles.xml", prolog + "<styleSheet xmlns=\"\(main)\">\(numFmts)"
            + "<fonts count=\"2\"><font><sz val=\"11\"/><name val=\"Calibri\"/></font><font><b/><sz val=\"11\"/><name val=\"Calibri\"/></font></fonts>"
            + "<fills count=\"2\"><fill><patternFill patternType=\"none\"/></fill><fill><patternFill patternType=\"gray125\"/></fill></fills>"
            + "<borders count=\"1\"><border/></borders><cellStyleXfs count=\"1\"><xf/></cellStyleXfs>"
            + "<cellXfs count=\"\(styles.count)\">" + styles.map { "<xf numFmtId=\"\($0.format)\" fontId=\"\($0.bold ? 1 : 0)\" fillId=\"0\" borderId=\"0\" xfId=\"0\"\($0.format > 0 ? " applyNumberFormat=\"1\"" : "")/>" }.joined()
            + "</cellXfs></styleSheet>"))
        entries += sheets.enumerated().map { ("xl/worksheets/sheet\($0.offset + 1).xml", $0.element) }
        return ZipWriter.archive(entries.map { ($0.0, Data($0.1.utf8)) })
    }

    private static let prolog = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
    private static let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    private static let officeRels = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    private static let packageRels = "http://schemas.openxmlformats.org/package/2006/relationships"

    private static func code(_ style: CellValue.Style) -> String {
        func number(_ decimals: Int, _ grouped: Bool) -> String {
            (grouped ? "#,##0" : "0") + (decimals > 0 ? "." + String(repeating: "0", count: decimals) : "")
        }
        switch style {
        case .plain(let decimals, let grouped): return number(decimals, grouped)
        case .percent(let decimals): return number(decimals, false) + "%"
        case .currency(let symbol, let decimals, let grouped): return number(decimals, grouped) + " \"\(symbol)\""
        case .measure(let before, let after, let decimals, let grouped):
            func words(_ text: String) -> String { text.isEmpty ? "" : "\"" + text.filter { $0 != "\"" } + "\"" }
            return words(before) + number(decimals, grouped) + words(after)
        }
    }

    static func reference(column: Int, row: Int) -> String {
        var n = column + 1, letters = ""
        while n > 0 { letters = String(UnicodeScalar(UInt8(65 + (n - 1) % 26))) + letters; n = (n - 1) / 26 }
        return letters + String(row + 1)
    }

    /// At most 31 characters, none of []:*?/\, unique without regard to case.
    private static func sheetNames(_ tables: [DocumentTable]) -> [String] {
        var used = Set<String>()
        return tables.enumerated().map { index, table in
            let clean = (table.title ?? "").filter { !"[]:*?/\\\n".contains($0) }.trimmingCharacters(in: CharacterSet(charactersIn: " '"))
            let fallback = L("Sheet %lld", table: "Files", index + 1)
            var name = String((clean.isEmpty ? fallback : clean).prefix(31)), n = 2
            while !used.insert(name.lowercased()).inserted { name = String((clean.isEmpty ? fallback : clean).prefix(27)) + " \(n)"; n += 1 }
            return name
        }
    }
}
