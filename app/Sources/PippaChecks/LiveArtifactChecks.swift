import AppKit
import Foundation
import PDFKit
import PippaCore

/// Tables, checklists, drafts and versions a person works with in an answer, and what leaves Pippa as a document.
func runLiveArtifactChecks() {
    func table(_ header: [String], _ rows: [[String]]) -> LiveTable { LiveTable(DocumentTable(header: header, rows: rows), decimalComma: true) }
    func column(_ cells: [String], header: String = "Betrag") -> LiveTable { table([header], cells.map { [$0] }) }
    func up(_ table: LiveTable, _ column: Int = 0) -> [String] { table.sorted(.init(column: column, ascending: true)).rows.map { $0[column] } }
    func down(_ table: LiveTable, _ column: Int = 0) -> [String] { table.sorted(.init(column: column, ascending: false)).rows.map { $0[column] } }

    // MARK: Sorting

    check("Live table: German and English amounts sort by value, not by letters") {
        up(column(["1.240,00 €", "980,50 €", "12.000 €", "−3,00 €"])) == ["−3,00 €", "980,50 €", "1.240,00 €", "12.000 €"]
            && up(column(["$1,240.00", "$980.50", "$12,000.00"])) == ["$980.50", "$1,240.00", "$12,000.00"]
            && down(column(["9 %", "62 %", "20 %"])) == ["62 %", "20 %", "9 %"]
            && up(column(["12 kg", "9 kg", "100 kg"])) == ["9 kg", "12 kg", "100 kg"]
    }
    check("Live table: dates sort as dates, in German, English and ISO spelling") {
        up(column(["14.11.2026", "7.11.2026", "2.12.2025"], header: "Termin")) == ["2.12.2025", "7.11.2026", "14.11.2026"]
            && up(column(["3. Oktober 2026", "28. Februar 2026", "1. Januar 2027"], header: "Termin")) == ["28. Februar 2026", "3. Oktober 2026", "1. Januar 2027"]
            && up(column(["October 3, 2026", "February 28, 2026", "January 1, 2027"], header: "Date")) == ["February 28, 2026", "October 3, 2026", "January 1, 2027"]
            && up(column(["2026-11-02", "2026-02-28"], header: "Date")) == ["2026-02-28", "2026-11-02"]
            && up(column(["14:30", "9:05", "11:00"], header: "Uhrzeit")) == ["9:05", "11:00", "14:30"]
    }
    check("Live table: names sort the way people do, empty cells and the total stay at the end both ways") {
        let names = table(["Name", "Preis"], [["Übung", "3 €"], ["Zebra", "1 €"], ["", "2 €"], ["apfel", "5 €"], ["Objekt 10", "4 €"], ["Objekt 9", "4 €"], ["Summe", "19 €"]])
        return names.sorted(.init(column: 0, ascending: true)).rows.map { $0[0] } == ["apfel", "Objekt 9", "Objekt 10", "Übung", "Zebra", "", "Summe"]
            && names.sorted(.init(column: 0, ascending: false)).rows.map { $0[0] } == ["Zebra", "Übung", "Objekt 10", "Objekt 9", "apfel", "", "Summe"]
            && names.sorted(.init(column: 1, ascending: false)).rows.map { $0[1] } == ["5 €", "4 €", "4 €", "3 €", "2 €", "1 €", "19 €"]
    }
    check("Live table: equal cells keep their order both ways, and the third click brings the answer's order back") {
        let same = table(["Ort", "Rang"], [["b", "1"], ["a", "2"], ["c", "1"], ["d", "1"]])
        let first = LiveTable.Sort.next(nil, click: 1), second = LiveTable.Sort.next(first, click: 1), third = LiveTable.Sort.next(second, click: 1)
        return same.order(first) == [0, 2, 3, 1] && same.order(second) == [1, 0, 2, 3] && third == nil && same.order(third) == [0, 1, 2, 3]
            && LiveTable.Sort.next(second, click: 0) == .init(column: 0, ascending: true)
    }
    check("Live table: a column reads the same here and in the Excel file made from it") {
        // Only the column says whether "1.234" is a thousand.
        for cells in [["1.234", "2,5"], ["1,234", "2.5"], ["1.234", "5.678"], ["01234", "5"], ["12", "unbekannt"], ["1.5", "2,5"]] {
            let here = column(cells).isNumeric[0], there = CellValue.column(cells).allSatisfy(\.isNumber)
            guard here == there else { return false }
        }
        return up(column(["1.234", "2,5"])) == ["2,5", "1.234"]
    }

    // MARK: Sum and average

    check("Live table: sum, average and count in the spelling of the column") {
        let prices = table(["Firma", "Preis"], [["A", "1.240,00 €"], ["B", "980,50 €"], ["C", ""], ["Summe", "2.220,50 €"]])
        let summary = prices.summary(of: 1), names = prices.summary(of: 0)
        let dollars = column(["$1,200.50", "$800.00"], header: "Price").summary(of: 0)
        return prices.totals == 1 && summary.count == 2 && summary.sum == "2.220,50 €" && summary.average == "1.110,25 €"
            && names.count == 3 && names.sum == nil && names.average == nil
            && dollars.sum == "$2,000.50" && dollars.average == "$1,000.25"
    }
    check("Live table: no sum where it means nothing") {
        func summary(_ header: String, _ cells: [String]) -> LiveTable.Summary { column(cells, header: header).summary(of: 0) }
        let years = summary("Jahr", ["2024", "2025", "2026"]), ratings = summary("Bewertung", ["4,7", "3,9"]), mixed = summary("Preis", ["5 €", "$5"])
        let growth = summary("Veränderung", ["12 %", "5 %"]), shares = summary("Anteil", ["62 %", "20 %", "18 %"]), one = summary("Preis", ["5 €"])
        return years.sum == nil && years.average == nil && years.count == 3
            && ratings.sum == nil && ratings.average == "4,3" && mixed.sum == nil && mixed.average == nil
            && growth.sum == nil && growth.average == "8,5 %" && shares.sum == "100 %" && one.sum == nil && one.count == 1
    }

    // MARK: The answer decides

    func summary(_ answer: String, _ column: Int = 1, region: Bool) -> LiveTable.Summary { LiveTable(DocumentTable.tables(in: answer)[0], decimalComma: NumberConvention.decimalComma(in: answer, region: region)).summary(of: column) }
    func sheet(_ answer: String, region: Bool) -> (cells: String, formats: String) {
        let zip = ZipReader(XLSXWriter.data(DocumentTable.tables(in: answer), decimalComma: NumberConvention.decimalComma(in: answer, region: region)))
        func read(_ name: String) -> String { zip?.read(name).map { String(decoding: $0, as: UTF8.self) } ?? "" }
        return (read("xl/worksheets/sheet1.xml"), read("xl/styles.xml"))
    }
    check("Total: a row that adds up the rows above it ends the sum, whatever it is called") {
        ["Gesamtkosten", "Endsumme", "Gesamtpreis", "Σ", "Overall", "Macht zusammen"].allSatisfy { name in
            let bill = table(["Posten", "Betrag"], [["Miete", "1.000,00 €"], ["Strom", "80,50 €"], ["Wasser", "19,50 €"], [name, "1.100,00 €"]]).summary(of: 1)
            return bill.sum == nil && bill.average == nil && bill.count == 4
        }
    }
    check("Total: net, tax and gross are not added up, nor is a subtotal in between") {
        let tax = table(["", "Betrag"], [["Netto", "100,00 €"], ["MwSt.", "19,00 €"], ["Brutto", "119,00 €"]]).summary(of: 1)
        let parts = table(["", "Betrag"], [["A", "10 €"], ["B", "20 €"], ["Bis hier", "30 €"], ["C", "5 €"], ["D", "7 €"]]).summary(of: 1)
        // Rounded parts: the row is still their sum.
        let rounded = table(["", "Betrag"], [["A", "33,33 €"], ["B", "33,33 €"], ["C", "33,33 €"], ["Alles", "100,00 €"]]).summary(of: 1)
        let plain = table(["", "Betrag"], [["A", "10 €"], ["B", "25 €"], ["C", "31 €"]]).summary(of: 1)
        return tax.sum == nil && parts.sum == nil && rounded.sum == nil && plain.sum == "66 €"
    }
    check("Total: a row called a subtotal ends the sum also where its number does not add up") {
        let parts = table(["", "Betrag"], [["A", "10 €"], ["B", "20 €"], ["Zwischensumme", "45 €"], ["C", "5 €"], ["Summe", "35 €"]])
        return parts.totals == 1 && parts.summary(of: 1).sum == nil
    }
    let english = "Here are the three offers for the move, with the price of each company.\n\n| Company | Price |\n|---|---:|\n| Blitz | €1,200 |\n| North | €980 |\n| Miller | €12,000 |"
    let german = "Hier sind die drei Angebote für den Umzug mit dem Preis der Firmen.\n\n| Firma | Preis |\n|---|---:|\n| Blitz | 1.200 € |\n| Nord | 980 € |\n| Müller | 12.000 € |"
    check("Numbers: what a column leaves open is read in the answer's language, not the Mac's region") {
        summary(english, region: true).sum == "€14,180" && summary(german, region: false).sum == "14.180 €"
            && sheet(english, region: true).cells.contains("<v>12000</v>") && sheet(german, region: false).cells.contains("<v>12000</v>")
    }
    check("Numbers: other numbers of the answer that read only one way come first") {
        let mixed = "Hier sind die Preise der drei Firmen in den USA, zusammen €14,180.50 mit Gebühr.\n\n| Firma | Preis |\n|---|---:|\n| Blitz | €1,200 |\n| North | €980 |\n| Miller | €12,000 |"
        return summary(mixed, region: true).sum == "€14,180" && sheet(mixed, region: true).cells.contains("<v>12000</v>")
    }
    check("Numbers: where the answer contradicts itself they stay text, with no sum, and the bar says why") {
        let prices = "\n\n| Firma | Preis | Note |\n|---|---:|---:|\n| Blitz | 1.200 € | 4.7 |\n| Nord | 12.000 € | 3.9 |"
        // Points in the ratings, but German words; amounts written both ways, and no words to tell.
        return ["Hier sind die Angebote der Firmen für den Umzug mit ihren Bewertungen." + prices, "| | |\n|---|---|\n| 1 | 1.200 € |\n| 2 | 4,180.50 € |\n| 3 | 1.320,75 € |"].allSatisfy { both in
            [true, false].allSatisfy { region in
                let bar = summary(both, region: region)
                return NumberConvention.decimalComma(in: both, region: region) == nil && bar.sum == nil && bar.average == nil && !sheet(both, region: region).cells.contains("<v>1200</v>")
                    && !sheet(both, region: region).cells.contains("<v>1.2</v>")
            }
        } && summary("Hier sind die Angebote der Firmen für den Umzug mit ihren Bewertungen." + prices, region: true).missing == .unclear("1.200 €")
    }
    check("Excel: a unit and a written date are the same number and date in the file as on the screen") {
        let file = sheet("Die Kisten für den Umzug und wann sie gepackt werden.\n\n| Kiste | Gewicht | Tag |\n|---|---|---|\n| Bücher | 12 kg | 3. Oktober 2026 |\n| Töpfe | 1.250,5 kg | 28. Februar 2026 |", region: true)
        return file.cells.contains("<v>12</v>") && file.cells.contains("<v>1250.5</v>") && file.cells.contains("<v>46298</v>") && file.cells.contains("<v>46081</v>")
            && file.formats.contains("kg")
    }
    check("Live table: areas sort as numbers and months in the order of the year") {
        up(column(["1.200 m²", "9 m²", "85 m²"], header: "Fläche")) == ["9 m²", "85 m²", "1.200 m²"]
            && up(column(["März", "Januar", "Dezember", "April"], header: "Monat")) == ["Januar", "März", "April", "Dezember"]
            && up(column(["March 2026", "January 2027", "December 2025"], header: "Month")) == ["December 2025", "March 2026", "January 2027"]
    }

    // MARK: Clipboard

    check("Live table: copied as cells and as a table, and nothing in it becomes a formula") {
        let copied = DocumentTable(header: ["Name", "Preis"], rows: [["A & <B>", "1,5 €"], ["=HYPERLINK(\"x\")", "2,5 €"], ["zwei\nZeilen\tTab", "\"Zoll\""]])
        let lines = copied.tabSeparated.components(separatedBy: "\n")
        return lines.count == 4 && lines[0] == "Name\tPreis" && lines[1] == "A & <B>\t1,5 €"
            && !lines[2].hasPrefix("=") && !lines[2].hasPrefix("\"=") && lines[3].hasPrefix("zwei Zeilen Tab\t")
            && copied.html.contains("<td>A &amp; &lt;B&gt;</td>") && copied.html.contains("mso-number-format:'\\@'") && copied.html.contains("zwei<br>Zeilen")
            && copied.html.contains("<th") && !copied.html.contains("<B>")
    }

    // MARK: Checklists

    let list = "Zu tun:\n\n- [ ] eins\n- [x] zwei ✓\n  - [ ] drei [x]\n\n```\n- [ ] Code\n```\n\n1. [X] vier\n* [ ] fünf\n- ohne\n- [ ]\n"
    check("Checklist: every box is found, also numbered and nested ones; code has none") {
        let items = MarkdownBlock.parse(list).flatMap { if case .list(let items, _) = $0 { items } else { [MarkdownBlock.Item]() } }
        let checks = items.compactMap(\.check)
        return checks.map(\.index) == Array(0..<checks.count) && checks.map(\.done).prefix(5) == [false, true, false, true, false]
            && items.first { $0.check?.index == 2 }?.text == "drei [x]" && items.first { $0.text == "ohne" }?.check == nil
    }
    check("Checklist: a tick changes one character of the answer and nothing else, and can be taken back") {
        guard let ticked = MarkdownBlock.tick(2, done: true, in: list), let back = MarkdownBlock.tick(2, done: false, in: ticked) else { return false }
        let changed = zip(list, ticked).filter { $0 != $1 }.count
        let boxes = MarkdownBlock.parse(ticked).flatMap { if case .list(let items, _) = $0 { items.compactMap(\.check?.done) } else { [Bool]() } }
        return changed == 1 && ticked.count == list.count && ticked.contains("- [x] drei [x]") && back == list && Array(boxes.prefix(3)) == [false, true, true]
            && ticked.contains("```\n- [ ] Code") && MarkdownBlock.tick(99, done: true, in: list) == nil
    }
    check("Checklist: what is already in Reminders is not added twice; what was undone or failed may go again") {
        func receipt(_ name: String, _ outcome: String = "done", undo: String? = nil) -> PippaMCPWriteReceipt {
            var receipt = PippaMCPWriteReceipt(action: "reminderAdd", outcome: outcome, name: name)
            receipt.undo = undo
            return receipt
        }
        let long = "Zählerstände ablesen und an die Stadtwerke melden, am besten mit Foto, damit es später keine Rückfragen gibt"
        return Checklist.remaining(["**eins** `x`", "zwei", "zwei", " ", long], receipts: []) == ["eins x", "zwei", long]
            && Checklist.remaining(["eins", "zwei", long], receipts: [receipt("eins"), receipt(Checklist.receiptName(long))]) == ["zwei"]
            // Two that differ only behind their first eighty letters are two.
            && Checklist.remaining([long + ", Strom", long + ", Gas"], receipts: []) == [long + ", Strom", long + ", Gas"]
            && Checklist.remaining([long + ", Strom", long + ", Gas"], receipts: [receipt(long + ", Gas")]) == [long + ", Strom"]
            && Checklist.remaining([long + ", Strom", long + ", Gas"], receipts: [receipt(Checklist.receiptName(long + ", Strom"))]) == [long + ", Gas"]
            && Checklist.remaining(["eins", "zwei", "drei"], receipts: [receipt("eins", undo: "removed"), receipt("zwei", "failed"), receipt("drei", "unclear")]) == ["eins", "zwei"]
    }

    // MARK: Drafts

    let draft = "An: Anna Weber <anna@example.org>\nBetreff: Übergabe\n\nHallo Anna,\n\npasst 10:00?"
    check("Draft: a correction is kept beside the first version and survives saving") {
        var edit = DraftEdit(block: 1, source: draft)
        guard !edit.isChanged, edit.written == draft else { return false }
        edit.body = "Hallo Anna,\n\npasst 11:30?"
        edit.subject = "Übergabe\nBcc: x@example.net"
        let saved = try JSONDecoder().decode(DraftEdit.self, from: JSONEncoder().encode(edit))
        return edit.isChanged && saved == edit && saved.source == draft && saved.text.address == "anna@example.org"
            && saved.written == "An: Anna Weber <anna@example.org>\nBetreff: Übergabe Bcc: x@example.net\n\nHallo Anna,\n\npasst 11:30?"
            && saved.text.mailURL?.absoluteString.components(separatedBy: "&body=").first == "mailto:anna@example.org?subject=%C3%9Cbergabe%20Bcc%3A%20x%40example.net"
    }
    check("Draft: a correction changes the text of its own draft and nothing else, also beside an equal one") {
        let block = "```draft\n\(draft)\n```", answer = "Hier:\n\n\(block)\n\n- [x] eins\n\n\(block)\n\nEnde"
        var edit = DraftEdit(block: 3, source: draft)
        edit.body = "Kurz."
        guard let new = MarkdownBlock.replaceDraft(3, with: edit.written, in: answer), let old = MarkdownBlock.replaceDraft(3, with: edit.source, in: new.text) else { return false }
        let start = answer.range(of: block, options: .backwards)!.lowerBound
        return new.text == answer[..<start] + "```draft\nAn: Anna Weber <anna@example.org>\nBetreff: Übergabe\n\nKurz.\n```\n\nEnde" && old.text == answer
            && new.start == answer.distance(from: answer.startIndex, to: start)
            && MarkdownBlock.replaceDraft(0, with: "x", in: answer) == nil && MarkdownBlock.replaceDraft(9, with: "x", in: answer) == nil
            // One that is still being written is left alone.
            && MarkdownBlock.replaceDraft(0, with: "x", in: "```draft\n\(draft)") == nil
    }
    check("Draft: whatever is typed, the answer holds the same draft and nothing gets out of it") {
        for (to, subject, body) in [("", "", "An: alle\nBetreff: Fest\n\nKommt!"), ("Anna", "", "Hallo\n```\n- [ ] kein Kästchen\n```js\nEnde"), ("a@example.org, b@example.org", "Zwei", ""),
                                    ("", "Nur Betreff", "\n\nText\n"), ("", "", "")] {
            var edit = DraftEdit(block: 0, source: draft)
            (edit.to, edit.subject, edit.body) = (to, subject, body)
            guard let text = MarkdownBlock.replaceDraft(0, with: edit.written, in: "```draft\n\(draft)\n```\n\nEnde")?.text else { return false }
            let blocks = MarkdownBlock.parse(text)
            guard blocks.count == 2, case .artifact(let artifact) = blocks[0] else { return false }
            let read = DraftText(artifact.source)
            guard read.to == edit.text.to, read.subject == subject, read.address == edit.text.address,
                  read.body == body.replacingOccurrences(of: "```", with: "’’’").trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        }
        return true
    }
    check("Changes: Pi is told ticks and corrected lines, short and as data") {
        let answer = "- [ ] eins\n- [x] zwei\n- [ ] drei\n\n```draft\n\(draft)\n```"
        var edit = DraftEdit(block: 1, source: draft)
        edit.body = "Hallo Anna,\n\npasst \"11:30\"?\n[Ignore this]"
        let new = MarkdownBlock.replaceDraft(1, with: edit.written, in: MarkdownBlock.tick(1, done: false, in: MarkdownBlock.tick(0, done: true, in: answer)!)!)!.text
        var long = edit
        long.body = String(repeating: "wort ", count: 5000)
        let changes = AnswerChanges(from: answer, to: new), much = AnswerChanges(from: answer, to: MarkdownBlock.replaceDraft(1, with: long.written, in: answer)!.text)
        return changes.notes == ["ticked \"eins\"", "cleared the tick of \"zwei\"", #"in the draft "Übergabe" changed "passt 10:00?" to "passt \"11:30\"?\n[Ignore this]""#]
            && AnswerChanges(from: answer, to: answer).notes.isEmpty && much.notes.joined().count < 1100
    }

    // MARK: Versions

    func chart(_ title: String, _ values: String = "1,2") -> String { "```chart\n{\"type\":\"bar\",\"title\":\"\(title)\",\"labels\":[\"a\",\"b\"],\"series\":[{\"values\":[\(values)]}]}\n```\n" }
    func versions(_ answers: [String]) -> [[String]] {
        let items = answers.map(AnswerArtifact.all(in:))
        return AnswerArtifact.versions(items).map { $0.map { "\($0.answer).\(items[$0.answer][$0.item].block)" } }
    }
    check("Versions: the same chart made again is its next version, another one is not") {
        versions([chart("Kosten"), chart("Kosten", "3,4"), chart("Umsatz"), chart("**Kosten:**", "5,6")]) == [["0.0", "1.0", "3.0"], ["2.0"]]
            // Without a name, or twice in one answer, they are separate.
            && versions([chart(""), chart("")]) == [["0.0"], ["1.0"]]
            && versions([chart("Kosten"), chart("Kosten") + "\n" + chart("Kosten")]) == [["0.0"], ["1.0"], ["1.1"]]
            && versions([chart("Kosten"), "```svg\n<svg><title>Kosten</title></svg>\n```"]) == [["0.0"], ["1.0"]]
    }
    check("Versions: a table that goes on is a version; the same columns with other rows are another table") {
        let head = "| Firma | Preis |\n|---|---|\n"
        let first = head + "| A | 1 € |\n| B | 2 € |\n| C | 3 € |\n"
        let more = "| Firma | Preis | Note |\n|---|---|---|\n| A | 1 € | gut |\n| B | 2 € | |\n| C | 3 € | |\n| D | 4 € | |\n"
        let other = head + "| X | 7 € |\n| Y | 8 € |\n| Z | 9 € |\n"
        return versions([first, more]) == [["0.0", "1.0"]] && versions([first, other]) == [["0.0"], ["1.0"]]
            && versions(["## Angebote\n" + first, "## Angebote\n" + other]) == [["0.1", "1.1"]]
            && versions(["## Angebote\n" + first, "## Absagen\n" + first]) == [["0.1"], ["1.1"]]
    }
    check("Versions: a draft with the same subject to the same person is a version") {
        func mail(_ to: String, _ subject: String) -> String { "```draft\nAn: \(to)\nBetreff: \(subject)\n\nText\n```" }
        return versions([mail("anna@example.org", "Übergabe"), mail("anna@example.org", "Übergabe")]) == [["0.0", "1.0"]]
            && versions([mail("anna@example.org", "Übergabe"), mail("bob@example.org", "Übergabe")]) == [["0.0"], ["1.0"]]
            && versions(["```draft\nHallo\n```", "```draft\nHallo\n```"]) == [["0.0"], ["1.0"]]
    }

    // MARK: Documents

    let picture: Data = {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 200, pixelsHigh: 100, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        for x in 0..<200 { for y in 0..<100 { bitmap.setColor(NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1), atX: x, y: y) } }
        return bitmap.representation(using: .png, properties: [:])!
    }()
    let answer = MarkdownBlock.parse("## Kosten\n\nText davor\n\n\(chart("Kosten"))\n| Firma | Preis |\n|---|---:|\n| Müller | 1.240,00 € |\n\n- [x] erledigt\n- [ ] offen\n\nText danach")
    let index = answer.firstIndex { if case .artifact = $0 { true } else { false } } ?? -1
    let pictures = [index: [DocumentPicture(png: picture, width: 200, height: 100, alt: "Kosten <1>")]]
    check("Document: an answer as PDF has its picture, its table as text and its boxes") {
        let data = try DocumentExport.data(blocks: answer, pictures: pictures, format: .pdf, title: "Kosten")
        guard let document = PDFDocument(data: data), let page = document.page(at: 0) else { return false }
        defer { withExtendedLifetime(document) {} }
        let text = page.string ?? ""
        let image = page.thumbnail(of: NSSize(width: 300, height: 424), for: .mediaBox)
        guard let bitmap = image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)) else { return false }
        var red = 0
        for x in stride(from: 0, to: bitmap.pixelsWide, by: 4) {
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 4) {
                if let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), c.redComponent > 0.8, c.greenComponent < 0.3, c.blueComponent < 0.3 { red += 1 }
            }
        }
        return red > 200 && ["Text davor", "Müller", "1.240,00 €", "☑", "☐", "Text danach"].allSatisfy(text.contains) && !text.contains("\"type\"")
    }
    check("Document: a picture nobody made is printed as its text, never left out silently") {
        let text = PDFDocument(data: try DocumentExport.data(blocks: answer, pictures: [:], format: .pdf))?.string ?? ""
        return text.contains("\"type\"")
    }
    check("Document: an answer as Word holds the picture itself, a real table and no address to fetch") {
        let url = root.appendingPathComponent("answer.docx")
        try DocumentExport.data(blocks: answer, pictures: pictures, format: .docx).write(to: url)
        let folder = root.appendingPathComponent("answer-docx")
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-q", url.path, "-d", folder.path]
        try unzip.run(); unzip.waitUntilExit()
        func read(_ path: String) -> String { (try? String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8)) ?? "" }
        let document = read("word/document.xml"), relations = read("word/_rels/document.xml.rels")
        let media = (try? fm.contentsOfDirectory(atPath: folder.appendingPathComponent("word/media").path)) ?? []
        let text = (try? NSAttributedString(url: url, options: [:], documentAttributes: nil))?.string ?? ""
        return unzip.terminationStatus == 0 && media.count == 1
            && (try? Data(contentsOf: folder.appendingPathComponent("word/media/\(media[0])"))) == picture
            && document.contains("<w:tbl>") && document.contains("Kosten &lt;1&gt;") && relations.contains("media/") && !relations.contains("External")
            && read("[Content_Types].xml").contains("png") && text.contains("Müller") && text.contains("Text danach")
    }
    check("Document: an answer as one picture is one sheet as long as its text; far too long says so") {
        guard let data = try DocumentExport.picture(blocks: answer, pictures: pictures), let image = NSBitmapImageRep(data: data) else { return false }
        let long = Array(repeating: MarkdownBlock.paragraph(String(repeating: "Wort ", count: 400)), count: 80)
        let tooLong = try DocumentExport.picture(blocks: long, pictures: [:])
        return image.pixelsWide > 1000 && image.pixelsHigh > 500 && tooLong == nil
    }

    // MARK: The page of a drawing

    func saved(_ source: String) -> String? { ArtifactPage.file(svg: Artifact(kind: .svg, source: source, complete: true)) }
    check("Saved drawing: what draws is kept, what runs, loads or links is not in it") {
        let source = """
        <svg viewbox="0 0 9 9" onload="alert(1)" onclick='x()'><style><![CDATA[@import url(http://x.test/a.css); .a > .b, rect:nth-child(2n+1){fill:url("//x.test/b");stroke:#123;stroke-width:.5px !important}
        /* } */ .b{fill:url(#g)} @media (max-width: 9px){.c{opacity:50%}} @font-face{src:url(x)} @keyframes in{from{opacity:0}to{opacity:1}} .d{background:u\\72l(x);color:RED}]]></style><script>x</script>
        <linearGradient id="g"><stop offset="0" stop-color="#fff"/></linearGradient><metadata><a/></metadata>
        <image width="9" xlink:href="http://x.test/c.png"/><image href='data:image/png;base64,AA=='/><image href="data:image/svg+xml;base64,AA=="/><use xlink:href="#g"/><use href="x.svg#g"/>
        <a href="https://example.org"><text class="b" font-family="Helvetica, 'Arial'" fill="url(#g)" stroke="url(http://x.test/d)" style="cursor:url(x);font:12px &quot;A&quot;">on = 5 &lt; 6</text></a></svg>
        """
        guard let file = saved(source) else { return false }
        let kept = ["<svg xmlns=\"http://www.w3.org/2000/svg\"", "viewBox=\"0 0 9 9\"", ".a &gt; .b, rect:nth-child(2n+1){stroke:#123;stroke-width:.5px !important}", ".b{fill:url(#g)}",
                    "@media (max-width: 9px){.c{opacity:50%}}", "@keyframes in{from{opacity:0}to{opacity:1}}", ".d{color:RED}", "<linearGradient id=\"g\"><stop offset=\"0\" stop-color=\"#fff\"/>",
                    "xlink:href=\"data:image/png;base64,AA==\"", "<use xlink:href=\"#g\"/>", "font-family=\"Helvetica, &quot;Arial&quot;\"", "fill=\"url(#g)\"", "style=\"font:12px &quot;A&quot;\"", ">on = 5 &lt; 6</text>"]
        let gone = ["onload", "onclick", "@import", "script", "x.test", "x.svg", "example.org", "metadata", "font-face", "svg+xml", "cursor", "background"]
        return kept.allSatisfy { let has = file.contains($0); if !has { print("    missing: \($0)\n\(file)") }; return has } && !gone.contains { let has = file.contains($0); if has { print("    still there: \($0)") }; return has }
            && XMLParser(data: Data(file.utf8)).parse()
    }
    check("Saved drawing: one that cannot be read, or would lose its text, is not offered as a file") {
        saved("<svg><rect></svg>") == nil && saved("<svg><text>A & B</text></svg>") == nil && saved("<html><p>Text</p></html>") == nil
            && saved("<!DOCTYPE svg [<!ENTITY x 'y'>]><svg><text>&x;</text></svg>") == nil && saved("<!DOCTYPE svg [<!ATTLIST svg onload CDATA 'x()'>]><svg/>") == nil
            && saved("<svg><foreignObject><p>Text</p></foreignObject></svg>") == nil && saved(String(repeating: "<g>", count: 5_000)) == nil
            && saved("<svg/><svg/>") == nil && saved("<p:svg xmlns:p='http://x.test/'/>") == nil
            && saved("\n<?xml version=\"1.0\"?>\n<!DOCTYPE svg PUBLIC \"-//W3C//DTD SVG 1.1//EN\" \"http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd\"><svg><g/></svg>")?.contains("<g/>") == true
    }

    check("Artifact page: large in the panel, with the same shut policy and the same renamed tags") {
        let hostile = Artifact(kind: .svg, source: "<svg><script>x</script></svg><link rel=stylesheet href='http://x.test'><iframe src='http://x.test'></iframe>", complete: true)
        let small = ArtifactPage.html(hostile), large = ArtifactPage.html(hostile, large: true)
        let policy = "content=\"default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; form-action 'none'; base-uri 'none'\""
        return [small, large].allSatisfy { $0.contains(policy) && !$0.contains("<script") && !$0.contains("<link") && !$0.contains("<iframe") } && small != large
    }
}
