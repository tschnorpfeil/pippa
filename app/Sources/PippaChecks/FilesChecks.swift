import Foundation
import PDFKit
import PippaCore

/// Document writers, the diff, the search card, `save_document` and Undo of one file. Made-up data only.
func runFilesChecks() async {
    let folder = dir("files")
    let letter = """
    Erika Muster
    Beispielweg 3, 50667 Köln

    # Kündigung zum 31.03.2027

    Sehr geehrte Damen und Herren,

    hiermit **kündige** ich den Vertrag *fristgerecht*.

    - Kundennummer 4711
    - Bitte bestätigen

    1. erstens
    2. zweitens

    | Posten | Betrag |
    |---|---|
    | Grundgebühr | 1.234,56 € |
    | Zuschlag | 0,99 € |
    """
    let rows = (1...90).map { "| Zeile \($0) | \($0),50 € |" }.joined(separator: "\n")
    let long = "# Liste\n\n| Posten | Betrag |\n|---|---|\n" + rows

    /// One cell on its own, as it goes into the Excel file.
    func parse(_ raw: String, decimalComma: Bool? = nil) -> CellValue { XLSXWriter.values([raw], decimalComma: decimalComma)[0] }
    check("cells: German decimals, grouping, currency and percent are numbers in the answer's way of writing; IBAN, postcode and phone stay text") {
        parse("1.234,56 €") == .number(Decimal(string: "1234.56")!, .init(after: " €", decimals: 2, grouped: true))
            && parse("-0,5") == .number(Decimal(string: "-0.5")!, .init(decimals: 1))
            && parse("19 %") == .number(19, .init(after: " %"))
            && parse("1.234", decimalComma: false) == .text("1.234")
            && parse("0.234", decimalComma: false) == .number(Decimal(string: "0.234")!, .init(decimals: 3))
            && parse("1.234", decimalComma: true) == .number(1234, .init(grouped: true))
            && ["DE89370400440532013000", "01067", "+49 170 1234567", "1,2,3", "1.23.45", "=1+1", "@x", "3/4/2026", "3.4.26", "31.02.2026", "1-2"]
                .allSatisfy { if case .text = parse($0, decimalComma: true) { true } else { false } }
    }
    check("cells: only unambiguous dates become dates") {
        parse("2026-03-31") == .date(46112) && parse("31.3.2026") == .date(46112)
    }
    check("csv: semicolon where the comma is decimal, quoting, no formula survives, numbers keep their sign") {
        let table = DocumentTable(header: ["A", "B"], rows: [["=HYPERLINK(\"x\")", "-12,50"], ["+49 170", "@SUM"], ["a;b", "-"]])
        let text = String(decoding: CSVWriter.data([table], semicolon: true), as: UTF8.self)
        return text == "\u{FEFF}A;B\r\n\"'=HYPERLINK(\"\"x\"\")\";-12,50\r\n+49 170;'@SUM\r\n\"a;b\";-\r\n"
    }
    check("csv: a phone number a spreadsheet takes for text or digits stays as it is; one it would calculate is guarded, like every formula") {
        func written(_ cell: String) -> String { String(decoding: CSVWriter.data([DocumentTable(header: ["A"], rows: [[cell]])], semicolon: true), as: UTF8.self).components(separatedBy: "\r\n")[1] }
        return ["+49 30 1234567", "+49 (0)30 1234567", "+49 (0) 30 1234567", "+49170", " +43 1 58858"].allSatisfy { written($0) == $0 }
            && ["+1-555-010-0000", "+49-30-1234567", "+49/30/1234567", "+49 30/1234567", "+49 (0)30/123-45", "+49 30 123-45", "+(1)", "+49 (30) 1", "+49(0)", "+49 ", "+49  30",
                "+A1", "+49 30 A1", "+1+1", "+1*2", "+1=1", "+cmd|x", "+", "+ (", "=1", "-1-1", "+49 30 1,=A1", "+SUM(1)", "+1.5e3 "].allSatisfy { written($0).drop { $0 == "\"" }.hasPrefix("'") }
    }
    // The mark between the cells and the language of the words each say how a number is written; where they disagree, and
    // nothing in the column decides, "1,250" stays the text it is.
    let english = ["Ingredient", "Weight in kilograms", "Wheat flour", "Sugar and cinnamon", "Butter and milk"], german = ["Zutat", "Menge in Kilogramm", "Weizenmehl", "Zucker und Zimt", "Butter und Milch"]
    /// For comma, semicolon and tab, each with German and with English words; "-": every cell is text.
    let written: [(cells: [String], stored: [String])] = [
        (["1.250", "2.125"], ["-", "-", "1250 2125", "-", "1250 2125", "-"]),
        (["1.250", "0.5"], ["1.25 0.5", "1.25 0.5", "-", "1.25 0.5", "-", "1.25 0.5"]),
        (["99.90", "12.50"], ["99.9 12.5", "99.9 12.5", "-", "99.9 12.5", "-", "99.9 12.5"]),
        (["1.250.000", "1.250"], Array(repeating: "1250000 1250", count: 6)),
        (["1,250", "2,125"], ["-", "1250 2125", "-", "-", "-", "1250 2125"]),
        (["27,350 km", "8,125 km"], ["-", "27350 8125", "-", "-", "-", "27350 8125"]),
        (["1,250", "0,5"], ["1.25 0.5", "-", "1.25 0.5", "-", "1.25 0.5", "-"]),
        (["99,90", "12,50"], Array(repeating: "99.9 12.5", count: 6)),
        (["1,250,000", "1,250"], Array(repeating: "1250000 1250", count: 6)),
        (["1.250,50", "20,00"], Array(repeating: "1250.5 20", count: 6)),
        (["1,250.50", "120.00"], Array(repeating: "1250.5 120", count: 6)),
        (["1.250", "0,5"], Array(repeating: "1250 0.5", count: 6)),
        (["1,250", "0.5"], Array(repeating: "1250 0.5", count: 6)),
        // As in an answer (`runTableSumChecks`): where nothing disagrees, the language reads both marks.
        (["1.250", "1,250"], ["-", "1.25 1250", "1250 1.25", "-", "1250 1.25", "1.25 1250"]),
        (["12.500", "1,250"], ["-", "12.5 1250", "12500 1.25", "-", "12500 1.25", "12.5 1250"]),
        (["1,250", "3.50"], ["-", "1250 3.5", "-", "1250 3.5", "-", "1250 3.5"]),
        (["1,250", "300"], ["-", "1250 300", "-", "-", "-", "1250 300"]),
        (["1.250", "300"], ["-", "-", "1250 300", "-", "1250 300", "-"]),
    ]
    check("xlsx from CSV text: a number is the one its writer meant, for every mark between the cells, both languages and both decimal signs, or it stays text") {
        var wrong = 0
        for (cells, expected) in written {
            for (index, stored) in expected.enumerated() {
                let mark = [",", ";", "\t"][index / 2], words = index % 2 == 0 ? german : english
                func row(_ cells: [String]) -> String { cells.map { $0.contains(mark) ? "\"\($0)\"" : $0 }.joined(separator: mark) }
                let text = ([row([words[0], words[1]])] + cells.enumerated().map { row([words[$0 + 2], $1]) }).joined(separator: "\n")
                let sheet = String(decoding: ZipReader(try DocumentExport.data(markdown: text, format: .xlsx))!.read("xl/worksheets/sheet1.xml")!, as: UTF8.self)
                let values = sheet.components(separatedBy: "<v>").dropFirst().map { $0.components(separatedBy: "</v>")[0] }.joined(separator: " ")
                if (values.isEmpty ? "-" : values) != stored { wrong += 1; print("    \(text.debugDescription): \(values), not \(stored)") }
            }
        }
        return wrong == 0
    }
    check("xlsx: numbers are numbers, formula-like text is a string, sheet reads back") {
        let table = DocumentTable(title: "Kosten: 2026/27", header: ["Posten", "Betrag", "Tag"],
                                  rows: [["=1+1", "1.234,56 €", "2026-03-31"], ["Miete & <Strom>", "7,00 €", "bald"]])
        let data = XLSXWriter.data([table])
        guard let zip = ZipReader(data), let sheet = zip.read("xl/worksheets/sheet1.xml").map({ String(decoding: $0, as: UTF8.self) }),
              let book = XLSXReader.workbook(data) else { return false }
        return !sheet.contains("<f>") && sheet.contains("<v>1234.56</v>") && sheet.contains("<v>46112</v>") && sheet.contains("Miete &amp; &lt;Strom&gt;")
            && book.sheets.first?.name == "Kosten 202627" && book.text.contains("=1+1")
    }
    check("pdf: A4 and Letter, text readable, a long table breaks across pages with its heading repeated") {
        let data = try DocumentExport.data(markdown: long, format: .pdf, paper: .a4)
        guard let document = PDFDocument(data: data), document.pageCount >= 2 else { return false }
        let pages = (0..<document.pageCount).map { document.page(at: $0)!.string ?? "" }
        let us = PDFDocument(data: try DocumentExport.data(markdown: letter, format: .pdf, paper: .letter))
        return pages.allSatisfy { $0.contains("Posten") && $0.contains("Betrag") } && pages.joined().contains("Zeile 90")
            && document.page(at: 0)!.bounds(for: .mediaBox).width.rounded() == 595 && us?.page(at: 0)?.bounds(for: .mediaBox).width == 612
    }
    check("docx: heading, list and table structure survive; the heading row repeats") {
        let data = try DocumentExport.data(markdown: letter, format: .docx, paper: .a4)
        guard let xml = ZipReader(data)?.read("word/document.xml").map({ String(decoding: $0, as: UTF8.self) }) else { return false }
        let read = try NSAttributedStringCheck.text(data)
        return xml.contains("Heading1") && xml.contains("<w:numPr>") && xml.contains("<w:tblHeader/>") && xml.contains("<w:b/>")
            && read.contains("Kündigung zum 31.03.2027") && read.contains("1.234,56 €")
    }
    check("tables: found in Markdown with their heading; without one csv refuses") {
        let tables = DocumentTable.tables(in: letter)
        do { _ = try DocumentExport.data(markdown: "no table", format: .csv); return false }
        catch DocumentExport.Failure.noTable {} catch { return false }
        return tables.count == 1 && tables[0].title == "Kündigung zum 31.03.2027" && tables[0].rows.count == 2
    }
    check("save: never overwrites, adds a number; a name is one safe component") {
        let one = try DocumentExport.save(Data("1".utf8), name: "A.csv", in: folder)
        let two = try DocumentExport.save(Data("2".utf8), name: "A.csv", in: folder)
        let kept = try String(contentsOf: one, encoding: .utf8)
        return one.lastPathComponent == "A.csv" && two.lastPathComponent == "A 2.csv" && kept == "1"
            && DocumentExport.fileName("../../.x/b:c.PDF") == "x-b-c.pdf" && DocumentExport.fileName(".pdf") == nil && DocumentExport.fileName("a.exe") == nil
    }

    check("diff: numbers, folds, cut count") {
        let before = (1...30).map { "line \($0)" }.joined(separator: "\n") + "\n"
        let after = before.replacingOccurrences(of: "line 3\n", with: "three\n").replacingOccurrences(of: "line 25\n", with: "line 25\nnew\n")
        let diff = LineDiff(before: before, after: after)
        let big = LineDiff(before: "", after: (1...100).map(String.init).joined(separator: "\n"))
        return diff.added == 2 && diff.removed == 1 && diff.cut == 0
            && diff.rows.contains(.init(kind: .removed, before: 3, text: "line 3")) && diff.rows.contains(.init(kind: .added, after: 3, text: "three"))
            && diff.rows.contains(.init(kind: .added, after: 26, text: "new")) && diff.rows.contains { $0.kind == .folded && $0.count == 18 }
            && big.rows.count == LineDiff.maxRows && big.cut == 60
    }
    check("diff: in words, what is new and what is gone, without list marks unless only they changed") {
        let list = LineDiff(before: "# Packliste\n- Zelt\n- Kocher\n", after: "# Packliste\n- Zelt\n\n- Regenjacke\n")
        let marks = LineDiff(before: "- Zelt\n", after: "* Zelt\n")
        return list.words == (["Regenjacke"], ["Kocher"]) && marks.words == (["* Zelt"], ["- Zelt"])
    }
    check("search card: built from the tool's result, stems marked, named files first, nothing found: no card") {
        let notes = folder.appendingPathComponent("Zahnarzt Notiz.txt")
        write("Termin beim Zahnarzt am Montag, Rechnung folgt.", notes)
        let json: [String: Any] = ["query": "Zahnarzt Rechnungen", "total": 2, "files": [
            ["path": folder.appendingPathComponent("anderes.txt").path, "modified": "2026-10-01T14:03:22+02:00"], ["path": notes.path]]]
        let result = String(decoding: try JSONSerialization.data(withJSONObject: json), as: UTF8.self)
        guard let card = FileSearchCard(result: result)?.withPassages() else { return false }
        let focused = card.focused(on: "I found Zahnarzt Notiz.txt for you.")
        return card.words == ["zahnarzt", "rechnung"] && card.items[0].modified != nil && card.items[1].passage?.contains("Zahnarzt am Montag") == true
            && card.unlisted == 0 && focused.named == 1 && focused.items[0].url == notes && FileSearchCard(result: #"{"files":[],"query":"x"}"#) == nil
    }

    // MARK: save_document through the tool, and Undo

    let home = dir("files-home")
    _ = dir("files-home/Documents")
    let journalFolder = dir("files-journal")
    await checkAsync("save_document: saves to Documents, journals, Undo trashes it only while unchanged; protected folders refused") {
        var host = PippaMCPHost.demo(); host.turns = PippaMCPTurns()
        host.reminderJournal = try Executor(baseDirectory: journalFolder)
        let turn = PippaMCPTurn(); host.turns.begin(turn)
        let protected = ProtectedPaths(roots: [home.appendingPathComponent("Secret")], open: [])
        _ = dir("files-home/Secret")
        let tool = PippaMCPSaveDocument(host: host, turn: turn, scope: turn.writes, home: home, protected: protected)
        let first = await tool.call(["name": "Brief.pdf", "content": letter])
        let second = await tool.call(["name": "Brief.pdf", "content": letter])
        let secret = await tool.call(["name": "x.pdf", "content": letter, "folder": "~/Secret"])
        let hidden = await tool.call(["name": "x.pdf", "content": letter, "folder": "~/.ssh"])
        let library = await tool.call(["name": "x.pdf", "content": letter, "folder": "~/Library/LaunchAgents"])
        let noTable = await tool.call(["name": "x.xlsx", "content": "no table"])
        guard case .savedDocument(let a)? = first.card, case .savedDocument(let b)? = second.card else { return false }
        write("changed by the person", b.url)
        let undo: @Sendable (String) -> RunUndoRecipe? = { RunFileRecipes.recipe($0) }
        let gone = try await host.reminderJournal!.undoFile(run: turn.id, path: a.path, recipe: undo)
        let kept = try await host.reminderJournal!.undoFile(run: turn.id, path: b.path, recipe: undo)
        return !first.isError && a.url.lastPathComponent == "Brief.pdf" && b.url.lastPathComponent == "Brief 2.pdf" && (a.pages ?? 0) >= 1
            && gone?.outcome == .undone && kept?.outcome == .changed && !fm.fileExists(atPath: a.path) && fm.fileExists(atPath: b.path)
            && [secret, hidden, library, noTable].allSatisfy { $0.isError && $0.card == nil }
            && !fm.fileExists(atPath: home.appendingPathComponent("Secret/x.pdf").path)
    }
    let tetris = "<!doctype html>\n<html>\n<!-- | a | b |\n|---|---| -->\n<title>Tetris</title>\n<p>Grüße & **keine** Markierung</p>\n</html>"
    check("Files: a calendar file gets the lines every calendar needs, for each event, and keeps those it has") {
        let stamp = Date(timeIntervalSince1970: 1_798_000_000) // 23 December 2026, 04:26:40 UTC
        let text = "BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:a\nSUMMARY:Zahnarzt\nBEGIN:VALARM\nUID:alarm\nDTSTAMP:x\nEND:VALARM\nEND:VEVENT\nBEGIN:VEVENT\nDTSTAMP:20260101T000000Z\nDTSTART;VALUE=DATE:20270203\nEND:VEVENT\nEND:VCALENDAR"
        let full = DocumentExport.completeCalendar(text, now: stamp).components(separatedBy: "\n")
        let made = full.first { $0.hasPrefix("UID:") && $0 != "UID:a" && $0 != "UID:alarm" } ?? ""
        let expected = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Pippa//Pippa//EN", "BEGIN:VEVENT", "DTSTAMP:20261223T042640Z", "UID:a", "SUMMARY:Zahnarzt", "BEGIN:VALARM", "UID:alarm", "DTSTAMP:x", "END:VALARM", "END:VEVENT",
                        "BEGIN:VEVENT", made, "DTSTAMP:20260101T000000Z", "DTSTART;VALUE=DATE:20270203", "END:VEVENT", "END:VCALENDAR"]
        if full != expected { print(full.joined(separator: "\n")) }
        return full == expected && made.count > 20 && DocumentExport.completeCalendar(full.joined(separator: "\n"), now: .distantPast) == full.joined(separator: "\n")
    }
    await checkAsync("save_document: a text goes into its file as it is; calendar and contact files with CRLF; nothing macOS runs; the refusal names every ending") {
        var host = PippaMCPHost.demo(); host.turns = PippaMCPTurns()
        host.reminderJournal = try Executor(baseDirectory: dir("files-journal-text"))
        let home = dir("files-text-home"); let documents = dir("files-text-home/Documents")
        let turn = PippaMCPTurn(); host.turns.begin(turn)
        let tool = PippaMCPSaveDocument(host: host, turn: turn, scope: turn.writes, home: home, protected: ProtectedPaths(roots: [], open: []))
        func bytes(_ name: String) -> Data? { try? Data(contentsOf: documents.appendingPathComponent(name)) }
        // The page she was refused after four minutes of writing.
        let game = await tool.call(["name": "Tetris.html", "content": tetris]), again = await tool.call(["name": "Tetris.html", "content": "<p>neu</p>"])
        guard !game.isError, !again.isError, case .savedDocument(let card)? = game.card, bytes("Tetris.html") == Data(tetris.utf8), bytes("Tetris 2.html") == Data("<p>neu</p>".utf8),
              card.pages == nil, card.rows == nil else { return false }
        for format in DocumentFormat.allCases where format.isText && ![.ics, .vcf].contains(format) {
            let text = "eins\r\nzwei\n\n| a | ü |\n"
            guard await !tool.call(["name": "Text.\(format.rawValue)", "content": text]).isError, bytes("Text.\(format.rawValue)") == Data(text.utf8) else { print("  .\(format.rawValue)"); return false }
        }
        let calendar = await tool.call(["name": "Termin.ics", "content": "BEGIN:VCALENDAR\r\nVERSION:2.0\nPRODID:x\nSUMMARY:Zahnärztin\rEND:VCALENDAR"])
        let contact = await tool.call(["name": "Anna.vcf", "content": "BEGIN:VCARD\nFN:Anna Muster\nEND:VCARD\n"])
        guard !calendar.isError, !contact.isError, bytes("Termin.ics") == Data("BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:x\r\nSUMMARY:Zahnärztin\r\nEND:VCALENDAR\r\n".utf8),
              bytes("Anna.vcf") == Data("BEGIN:VCARD\r\nFN:Anna Muster\r\nEND:VCARD\r\n".utf8) else { return false }
        let before = try fm.contentsOfDirectory(atPath: documents.path)
        for name in ["x.command", "x.sh", "x.app", "x.webloc", "x.terminal", "x.workflow", "x.py", "x.applescript", "x.scpt", "x.mobileconfig", "x.plist", "x.html.command", "x.url", "x.inetloc", "x.fileloc", "x.pkg", "x", ""] {
            let refused = await tool.call(["name": name, "content": tetris])
            guard refused.isError, refused.card == nil, refused.text.contains("Nothing was saved"), refused.text.contains(".html"), refused.text.contains(".xlsx") else { print("  \(name): \(refused.text)"); return false }
        }
        guard try fm.contentsOfDirectory(atPath: documents.path) == before else { return false }
        // Undo: the saved page goes to the Trash, the one the person went on with stays.
        write("<p>von mir</p>", documents.appendingPathComponent("Tetris 2.html"))
        let undo: @Sendable (String) -> RunUndoRecipe? = { RunFileRecipes.recipe($0) }
        let report = try await host.reminderJournal!.undoRun(turn.id, recipe: undo)
        return report.left.map(\.label) == ["Tetris.html"] && report.left[0].object.fields["path"] == documents.appendingPathComponent("Tetris 2.html").path
            && (try? fm.contentsOfDirectory(atPath: documents.path)) == ["Tetris 2.html"]
    }
    await checkAsync("save_document: CSV text becomes a CSV or Excel file with its cells and its separator; a text that is neither is refused with the reason") {
        var host = PippaMCPHost.demo(); host.turns = PippaMCPTurns()
        host.reminderJournal = try Executor(baseDirectory: dir("files-journal-csv"))
        let home = dir("files-csv-home"); let documents = dir("files-csv-home/Documents")
        let turn = PippaMCPTurn(); host.turns.begin(turn)
        let tool = PippaMCPSaveDocument(host: host, turn: turn, scope: turn.writes, home: home, protected: ProtectedPaths(roots: [], open: []))
        func saved(_ name: String, _ content: String) async -> (text: String?, rows: Int?) {
            guard case .savedDocument(let card)? = await tool.call(["name": name, "content": content]).card else { return (nil, nil) }
            return ((try? Data(contentsOf: card.url)).map { String(decoding: $0, as: UTF8.self) }, card.rows)
        }
        let plain = await saved("Kategorien.csv", "Kategorie;Betrag\nMiete;1200,50\n\"Strom; Gas\";\"8\"\"0\"\n\nSumme;1280,50\n")
        let comma = await saved("Komma.csv", "Name,Amount\r\n\"Miller, Ann\",\"1,200.50\"\r\n=HYPERLINK(1),3"), tab = await saved("Tab.csv", "\u{FEFF}a\tb\n1,5\t2")
        let markdown = await saved("Alt.csv", "| A |\n|---|\n| eins |")
        guard plain.text == "\u{FEFF}Kategorie;Betrag\r\nMiete;1200,50\r\n\"Strom; Gas\";\"8\"\"0\"\r\n\r\nSumme;1280,50\r\n", plain.rows == 3,
              comma.text == "\u{FEFF}Name,Amount\r\n\"Miller, Ann\",\"1,200.50\"\r\n'=HYPERLINK(1),3\r\n", comma.rows == 2,
              tab.text == "\u{FEFF}a\tb\r\n1,5\t2\r\n", markdown.text == "\u{FEFF}A\r\neins\r\n" else { print("  \(plain) \(comma) \(tab) \(markdown)"); return false }
        // A space after the separator, as people write it, does not make the quotes part of the cell.
        let spaced = await saved("Orte.csv", "Name, Ort\nAnna, \"Berlin, Mitte\"\nBen,  \"Bonn\"\nEva, 3\" Rohr")
        // A semicolon in a heading alone does not make it the mark between the cells.
        let note = await saved("Notiz.csv", "Name,Notiz; kurz\nAnna,neu\nBen,alt")
        guard note.text == "\u{FEFF}Name,Notiz; kurz\r\nAnna,neu\r\nBen,alt\r\n" else { print("  \(note)"); return false }
        guard spaced.text == "\u{FEFF}Name, Ort\r\nAnna,\"Berlin, Mitte\"\r\nBen,Bonn\r\nEva,\" 3\"\" Rohr\"\r\n", spaced.rows == 3 else { print("  \(spaced)"); return false }
        guard case .savedDocument(let sheet)? = await tool.call(["name": "Kategorien.xlsx", "content": "Kategorie;Betrag\nMiete;1200,50\nStrom;80,00"]).card,
              let book = XLSXReader.workbook(try Data(contentsOf: sheet.url)), sheet.rows == 2,
              let xml = ZipReader(try Data(contentsOf: sheet.url))?.read("xl/worksheets/sheet1.xml").map({ String(decoding: $0, as: UTF8.self) }),
              book.text.contains("Kategorie"), xml.contains("<v>1200.5</v>") else { return false }
        let count = try fm.contentsOfDirectory(atPath: documents.path).count
        for (content, reason) in [("Das ist kein CSV.\nNur Text.", "neither a Markdown table"), ("Kategorie;Betrag", "neither"), ("Namen\nAnna\nBen", "neither"),
                                  ("Kategorie,Betrag\nMiete,1200,50\nStrom,80", "Row 2 has 3 cells, the first has 2"), ("a;b\n1;\"offen\n2;3", "neither"),
                                  // Every row has a comma as well, and that would cut the amounts in two.
                                  ("Posten;Betrag (netto, EUR)\nMiete;1.200,00\nStrom;85,50;Abschlag\nGas;90,10", "Row 3 has 3 cells, the first has 2"),
                                  ("Posten;Betrag (netto, EUR)\nMiete;1.200,00\nSumme 1.200,00", "Row 3 has 1 cells, the first has 2"),
                                  ("Posten\tBetrag, netto\nMiete\t1,00\nGas\t2,00\tneu", "Row 3 has 3 cells, the first has 2")] {
            for name in ["x.csv", "x.xlsx"] {
                let refused = await tool.call(["name": name, "content": content])
                guard refused.isError, refused.text.contains("Nothing was saved"), refused.text.contains(reason) else { print("  \(name) \(content): \(refused.text)"); return false }
            }
        }
        return try fm.contentsOfDirectory(atPath: documents.path).count == count
    }
    await checkAsync("edit: two changes of one file in an answer are one row, one diff card, and Undo restores the version before both") {
        let journal = try Executor(baseDirectory: dir("files-journal-edit"))
        let file = folder.appendingPathComponent("Einkauf.txt"), copy1 = folder.appendingPathComponent("copy1"), copy2 = folder.appendingPathComponent("copy2")
        let run = UUID()
        func change(_ copy: URL) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: ["tool": "edit", "changes": [["kind": "restore", "file": file.path, "copy": copy.path]]]), as: UTF8.self)
        }
        write("Milch\nBrot\n", copy1); write("Hafermilch\nBrot\n", file)
        try await journal.recordFileChanges(run: run, entry: change(copy1))
        write("Hafermilch\nBrot\n", copy2); write("Hafermilch\nBrot\nEier\n", file)
        try await journal.recordFileChanges(run: run, entry: change(copy2))
        let rows = try await journal.runActions(run: run)
        let cards = FileChangeCard.cards(run: run, rows: rows)
        let outcome = try await journal.undoFile(run: run, path: file.path) { RunFileRecipes.recipe($0) }
        let restored = try String(contentsOf: file, encoding: .utf8)
        return rows.count == 1 && cards.count == 1 && cards[0].diff.added == 2 && cards[0].diff.removed == 1
            && outcome?.outcome == .undone && restored == "Milch\nBrot\n"
    }

    // MARK: Review of 3f8670f

    check("review 3: month.year, spaced ID numbers and long decimals stay text; amounts stay numbers") {
        ["12.2026", "12,2026", "12 345 678 901", "1 234 567", "12.345.678.901", "4 111"].allSatisfy { if case .text = parse($0, decimalComma: true) { true } else { false } }
            && ["1 234,50", "1 234 €", "1.234.567", "0,12345", "12,5"].allSatisfy { parse($0, decimalComma: true).isNumber }
    }
    await checkAsync("review 4: an edit after the person's own save is not merged; Undo keeps their sentence") {
        let journal = try Executor(baseDirectory: dir("files-journal-person"))
        let file = folder.appendingPathComponent("Tagebuch.txt"), copy1 = folder.appendingPathComponent("p1"), copy2 = folder.appendingPathComponent("p2")
        let run = UUID()
        func change(_ copy: URL) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: ["tool": "edit", "changes": [["kind": "restore", "file": file.path, "copy": copy.path]]]), as: UTF8.self)
        }
        write("eins\n", copy1); write("EINS\n", file)
        try await journal.recordFileChanges(run: run, entry: change(copy1))
        write("EINS\nmein Satz\n", file); write("EINS\nmein Satz\n", copy2); write("ZWEI\nmein Satz\n", file)
        try await journal.recordFileChanges(run: run, entry: change(copy2))
        _ = try await journal.undoFile(run: run, path: file.path) { RunFileRecipes.recipe($0) }
        let now = try String(contentsOf: file, encoding: .utf8)
        return now.contains("mein Satz")
    }
    let numbered = "1. eins\n\n2. zwei\n   - dabei\n3. drei\n\n7. sieben"
    check("review 6: numbered lists keep their numbers across blank lines and sub-bullets") {
        let pdf = PDFDocument(data: try DocumentExport.data(markdown: numbered, format: .pdf, paper: .a4))?.string ?? ""
        let docx = ZipReader(try DocumentExport.data(markdown: numbered, format: .docx, paper: .a4))?.read("word/numbering.xml").map { String(decoding: $0, as: UTF8.self) } ?? ""
        let lazy = PDFDocument(data: try DocumentExport.data(markdown: "1. a\n\n1. b\n1. c", format: .pdf, paper: .a4))?.string ?? ""
        return ["1. eins", "2. zwei", "3. drei", "7. sieben"].allSatisfy(pdf.contains) && ["1. a", "2. b", "3. c"].allSatisfy(lazy.contains)
            && docx.contains("<w:startOverride w:val=\"7\"/>") && !docx.contains("<w:num w:numId=\"4\">")
    }
    check("review 7: 1,000 table rows write quickly in every format") {
        let big = "| Datum | Zweck | Betrag |\n|---|---|---|\n" + (1...1000).map { "| 2026-03-01 | Abschlag \($0) | \($0),50 € |" }.joined(separator: "\n")
        var slow = false
        for format in DocumentFormat.allCases {
            let start = Date()
            _ = try DocumentExport.data(markdown: big, format: format, paper: .a4)
            let seconds = Date().timeIntervalSince(start)
            if ProcessInfo.processInfo.environment["PIPPA_TIMES"] != nil { print(String(format: "  %@: %.3f s", format.rawValue, seconds)) }
            // Debug builds are several times slower than the release target of 1 s.
            if seconds > 4 { slow = true }
        }
        return !slow
    }
    check("review 10: what a search found but the card cannot list is counted") {
        FileSearchCard(result: #"{"query":"x","total":9,"files":[{"path":"/tmp/a.txt"},{"path":"/tmp/b.txt"}]}"#)?.unlisted == 7
    }
    check("review 9: PDF links are live and their address prints; an escaped pipe stays in its cell; ligatures read back") {
        let links = try DocumentExport.data(markdown: "Zum [Antrag](https://example.org/antrag) oder [example.org](https://example.org).", format: .pdf, paper: .a4)
        let page = PDFDocument(data: links)?.page(at: 0)
        let targets = (page?.annotations ?? []).compactMap { ($0.action as? PDFActionURL)?.url?.absoluteString ?? $0.url?.absoluteString }
        let text = page?.string ?? ""
        let table = DocumentTable.tables(in: "| A | B |\n|---|---|\n| x \\| y | z |")
        let ligatures = "Offline-Kontaktprofil Grafik affin"
        let data = try DocumentExport.data(markdown: ligatures, format: .pdf, paper: .a4)
        let url = try DocumentExport.save(data, name: "Ligaturen.pdf", in: folder)
        _ = try DocumentExport.verify(url, data: data, format: .pdf, markdown: ligatures)
        return targets.contains("https://example.org/antrag") && text.contains("Antrag (https://example.org/antrag)") && !text.contains("example.org (https")
            && table.first?.rows == [["x | y", "z"]]
    }

    // MARK: Second review

    await checkAsync("second review 1: a saved file, then edited in the same answer, goes to the Trash with one Undo") {
        var host = PippaMCPHost.demo(); host.turns = PippaMCPTurns()
        host.reminderJournal = try Executor(baseDirectory: dir("files-journal-saved"))
        let home = dir("files-saved-home"); _ = dir("files-saved-home/Documents")
        let turn = PippaMCPTurn(); host.turns.begin(turn)
        let tool = PippaMCPSaveDocument(host: host, turn: turn, scope: turn.writes, home: home, protected: ProtectedPaths(roots: [], open: []))
        let saved = await tool.call(["name": "Liste.csv", "content": "| A |\n|---|\n| eins |"])
        guard case .savedDocument(let card)? = saved.card else { return false }
        // Pi names the file by its real path.
        let real = realpath(card.path, nil).map { pointer in defer { free(pointer) }; return String(cString: pointer) } ?? card.path
        let copy = folder.appendingPathComponent("saved-copy")
        try fm.copyItem(atPath: card.path, toPath: copy.path)
        let handle = try FileHandle(forWritingTo: card.url); try handle.seekToEnd(); try handle.write(contentsOf: Data("zwei\r\n".utf8)); try handle.close()
        let entry = String(decoding: try JSONSerialization.data(withJSONObject: ["tool": "edit", "changes": [["kind": "restore", "file": real, "copy": copy.path]]]), as: UTF8.self)
        try await host.reminderJournal!.recordFileChanges(run: turn.id, entry: entry)
        let outcome = try await host.reminderJournal!.undoFile(run: turn.id, path: card.path) { RunFileRecipes.recipe($0) }
        return outcome?.outcome == .undone && outcome?.partly == false && !fm.fileExists(atPath: card.path)
    }

    await checkAsync("save_document: a page is looked at right after it is saved, and what was found comes back; no other file is") {
        var host = PippaMCPHost.demo(); host.turns = PippaMCPTurns()
        let looked = LockedBox([String]())
        host.checkPage = { html in looked.mutate { $0.append(html) }; return "Checked: 1 error when opened." }
        let home = dir("files-looked-home"); _ = dir("files-looked-home/Documents")
        let turn = PippaMCPTurn(); host.turns.begin(turn)
        let tool = PippaMCPSaveDocument(host: host, turn: turn, scope: turn.writes, home: home, protected: ProtectedPaths(roots: [], open: []))
        let page = await tool.call(["name": "Spiel.html", "content": "<p>Hallo</p>"]), text = await tool.call(["name": "Notiz.txt", "content": "<p>Hallo</p>"])
        return looked.value == ["<p>Hallo</p>"] && page.text.contains("Checked: 1 error when opened. Saved as") && !page.isError && !text.text.contains("Checked") && !text.isError
    }

    // The answer's language (true: decimal comma), the column as written, what is stored: "t" text, a number, or "d:" a day.
    let columns: [(Bool, [String], [String])] = [
        (true, ["1.000 €", "99.90 €"], ["t", "t"]), (false, ["1.000 €", "99.90 €"], ["1", "99.9"]),
        (true, ["1.500", "9.00", "18.45"], ["t", "t", "t"]), (false, ["1.500", "9.00", "18.45"], ["1.5", "9", "18.45"]),
        (true, ["1.500 €", "2.000 €", "12.000 €"], ["1500", "2000", "12000"]), (false, ["1.500 €", "2.000 €", "12.000 €"], ["t", "t", "t"]),
        (true, ["1.500 €"], ["1500"]), (false, ["1.500 €"], ["t"]),
        (true, ["$1,500"], ["t"]), (false, ["$1,500"], ["1500"]), (true, ["£2,000", "£3,500"], ["t", "t"]),
        (true, ["$1.500"], ["1500"]), (true, ["1,500 $"], ["t"]), (true, ["1,500"], ["t"]), (false, ["1.500", "12"], ["t", "t"]),
        (true, ["1,0856"], ["1.0856"]), (false, ["1.0856"], ["1.0856"]), (true, ["1.0856"], ["1.0856"]), (false, ["1,0856"], ["1.0856"]),
        (false, ["1.0856", "1.25"], ["1.0856", "1.25"]), (true, ["1.0856", "99.90"], ["t", "t"]),
        (true, ["DE89 3704 0044 0532 0130 00"], ["t"]), (true, ["DE89370400440532013000"], ["t"]),
        (true, ["007"], ["t"]), (false, ["007", "12"], ["t", "t"]),
        (true, ["+49 170 1234567"], ["t"]), (false, ["+491701234567"], ["t"]), (true, ["030 123456"], ["t"]),
        (true, ["12.2026"], ["t"]), (false, ["12.2026"], ["t"]), (true, ["12,2026"], ["t"]),
        (true, ["12 345 678 901"], ["t"]), (true, ["1 500 €"], ["1500"]), (true, ["1 234 567"], ["t"]),
        (true, ["(1.234,56 €)"], ["t"]), (false, ["($1,500.00)"], ["t"]), (true, ["(3)"], ["t"]),
        (true, ["-12,50 €", "1.234,00 €"], ["-12.5", "1234"]), (true, ["12,50-"], ["t"]),
        (true, ["14.30 Uhr", "1.500 €"], ["t", "t"]), (true, ["31.03.2026", "1.500"], ["d:46112", "t"]),
        (true, ["2026-03-31"], ["d:46112"]), (true, ["§ 4.2", "1.234 €"], ["t", "t"]),
        (false, ["1,234.56", "7.00"], ["1234.56", "7"]), (true, ["1.234,56", "7"], ["1234.56", "7"]),
        (true, ["1.234.567", "99.90"], ["t", "t"]), (false, ["1,234,567", "2,000"], ["1234567", "2000"]),
        (true, ["12,5 %", "19 %"], ["0.125", "0.19"]), (false, ["12.5%"], ["0.125"]),
        (true, ["0,125", "0,5"], ["0.125", "0.5"]), (true, ["1.500", "0.5"], ["t", "t"]),
        (true, ["4711", "12"], ["4711", "12"]), (true, ["1234567890123456"], ["t"]), (true, ["12.345.678.901"], ["t"]),
        (true, ["CHF 1'500.50"], ["1500.5"]),
    ]
    func describe(_ value: CellValue) -> String {
        switch value {
        case .text: "t"
        case .number(let number, let style): "\(style.unit == "%" ? number / 100 : number)"
        case .date(let day): "d:\(day)"
        }
    }
    func stored(_ comma: Bool, _ cells: [String]) -> [String] {
        return XLSXWriter.values(cells, decimalComma: comma).map(describe)
    }
    check("second review 2: one convention per column, \(columns.count) columns") {
        var wrong = 0
        for (comma, cells, expected) in columns {
            let found = stored(comma, cells)
            if found != expected { wrong += 1; print("  \(comma ? "de" : "en") \(cells): \(found), expected \(expected)") }
        }
        return columns.count >= 40 && wrong == 0
    }
}
