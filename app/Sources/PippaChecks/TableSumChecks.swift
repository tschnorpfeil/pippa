import Foundation
import PippaCore

/// What a cell means, and what stands under a chosen column: one list for the screen and for the Excel file. Pippa reads
/// what is written and adds it up; what a sum means is for the person to say.
func runTableSumChecks() {
    let de = "Hier ist die Übersicht, die du haben wolltest, mit allen Angaben aus den Unterlagen.", en = "Here is the overview you asked for, with everything from the documents you gave me."

    /// The table of an answer, all the way: Markdown, the answer's language, the screen and the file.
    func read(_ words: String, _ heading: String, _ cells: [String]) -> (shown: String, stored: String) {
        let answer = words + "\n\n| Name | \(heading) |\n|---|---:|\n" + cells.enumerated().map { "| N\($0.offset) | \($0.element) |" }.joined(separator: "\n") + "\n"
        let table = DocumentTable.tables(in: answer)[0], comma = NumberConvention.decimalComma(in: answer), summary = LiveTable(table, decimalComma: comma).summary(of: 1)
        let note = switch summary.note { case nil: ""; case .withoutTotals(let rows)?: ", without \(rows)"; case .maybeTotal?: ", a total?"; case .unclear(let cell)?: ", not “\(cell)”" }
        let sheet = ZipReader(XLSXWriter.data([table], decimalComma: comma))?.read("xl/worksheets/sheet1.xml").map { String(decoding: $0, as: UTF8.self) } ?? ""
        let numbers = sheet.components(separatedBy: "<v>").dropFirst().map { $0.components(separatedBy: "</v>")[0] }
        return ("\(summary.sum ?? summary.average.map { "Ø \($0)" } ?? "–"), \(summary.count)\(note)", numbers.isEmpty ? "text" : numbers.joined(separator: " "))
    }
    func verify(_ name: String, _ cases: [(words: String, heading: String, cells: [String], shown: String, stored: String)]) {
        check("\(name), \(cases.count) columns") {
            var wrong = 0
            for one in cases {
                let found = read(one.words, one.heading, one.cells)
                if found != (one.shown, one.stored) { wrong += 1; print("    \(one.words == de ? "de" : "en") \(one.heading) \(one.cells): \(found.shown) | \(found.stored), not \(one.shown) | \(one.stored)") }
            }
            return wrong == 0
        }
    }

    verify("Sum: ordinary tables", [
        (de, "Betrag", ["800 Euro", "400 Euro"], "1200 Euro, 2", "800 400"), (de, "Gesamt", ["240,00", "45,00"], "285,00, 2", "240 45"), (de, "Gesamtpreis", ["240,00 €", "45,00 €", "285,00 €"], "285,00 €, 2, without 1", "240 45 285"),
        (de, "Betrag", ["240,00 €", "240,00 €", "45,60 €", "285,60 €"], "285,60 €, 2, without 2", "240 240 45.6 285.6"), (de, "Betrag", ["240,00 €", "45,00 €", "285,00 €", "54,15 €", "339,15 €"], "339,15 €, 3, without 2", "240 45 285 54.15 339.15"),
        (de, "Kosten pro Monat", ["800 €", "400 €"], "1.200 €, 2", "800 400"), (en, "Cost per month", ["$800", "$400"], "$1,200, 2", "800 400"), (de, "Preis", ["25,- €", "30,– €"], "55 €, 2", "25 30"), (de, "Preis", ["25,- €", "12,50 €"], "37,50 €, 2", "25 12.5"),
        (de, "Arbeitszeit", ["8,5 h", "7,75 h"], "16,25 h, 2", "8.5 7.75"), (de, "Arbeitszeit", ["8,50 h", "7,75 h"], "16,25 h, 2", "8.5 7.75"), (en, "Hours worked", ["8.5 h", "7.75 h"], "16.25 h, 2", "8.5 7.75"), (de, "Std.", ["8", "7"], "15, 2", "8 7"),
        (de, "Dauer (Min.)", ["30", "45"], "75, 2", "30 45"), (de, "Stk.", ["3", "4"], "7, 2", "3 4"), (de, "Kalorien", ["400", "700"], "1100, 2", "400 700"), (en, "Steps", ["8,400", "10,200"], "18,600, 2", "8400 10200"),
        (de, "Verbrauch", ["310 kWh", "280 kWh"], "590 kWh, 2", "310 280"), (de, "Stromverbrauch", ["310", "280"], "590, 2", "310 280"), (de, "Ist", ["800", "420", "–"], "1220, 2", "800 420"), (en, "Price", ["250 SEK", "100 SEK"], "350 SEK, 2", "250 100"),
        (de, "Betrag", ["CHF 1’200.00", "CHF 300.00"], "CHF 1,500.00, 2", "1200 300"), (de, "Betrag", ["3.000 €", "-800 €", "-400 €", "1.800 €"], "1.800 €, 3, without 1", "3000 -800 -400 1800"),
        (de, "Betrag", ["800 €", "60 €", "860 €", "49 €", "49 €", "909 €"], "909 €, 3, without 3", "800 60 860 49 49 909"), (de, "Menge", ["2", "4", "3", "1", "4"], "14, 5", "2 4 3 1 4"), (en, "Rating", ["4.7", "3.9"], "8.6, 2", "4.7 3.9"), (de, "Bewertung", ["4.7", "3.9"], "8.6, 2", "4.7 3.9"),
        (de, "Preis", ["**1.200 €**", "[80 €](https://example.org)"], "1.280 €, 2", "1200 80"), (de, "Fläche", ["1.200 m²", "9 m²"], "1.209 m², 2", "1200 9"), (de, "Temperatur", ["20 °C", "-5 °C"], "15 °C, 2", "20 -5"),
    ])
    verify("Sum: read the way the answer's language writes, never 1000 times too much", [
        (de, "Preis pro Liter", ["1,759 €", "1,799 €"], "–, 2, not “1,759 €”", "text"), (de, "Preis pro Liter", ["1,759 €", "1,80 €"], "3,559 €, 2", "1.759 1.8"), (en, "Price per gallon", ["$3.459", "$3.599"], "–, 2, not “$3.459”", "text"), (en, "Amount", ["1.200 €", "950 €"], "–, 2, not “1.200 €”", "text"), (de, "Kurs", ["1,085 $", "1,091 $"], "–, 2, not “1,085 $”", "text"),
        (de, "Betrag", ["1.200 €", "950 €"], "2.150 €, 2", "1200 950"), (en, "Amount", ["€1,200", "€950"], "€2,150, 2", "1200 950"), (de, "Gewicht", ["1.200 kg", "950 kg"], "2.150 kg, 2", "1200 950"), (en, "Weight", ["1,200 kg", "950 kg"], "2,150 kg, 2", "1200 950"),
        // One convention for the column: the other language's only where every cell is possible in it and one is impossible here.
        (de, "Betrag", ["$1,200.50", "$800.00"], "$2,000.50, 2", "1200.5 800"), (en, "Amount", ["1.200,50 €", "800,00 €"], "2.000,50 €, 2", "1200.5 800"), (en, "Amount", ["1.200 €", "2.500,50 €"], "3.700,50 €, 2", "1200 2500.5"),
        (de, "Betrag", ["1.500 €", "2,250 €"], "1.502,250 €, 2", "1500 2.25"), (de, "Betrag", ["1.200 €", "4,180.50 €", "1.320,75 €"], "–, 3, not “4,180.50 €”", "text"), (en, "Amount", ["1,000 €", "99,90 €", "12.50 €"], "–, 3, not “99,90 €”", "text"),
        (de, "Betrag", ["1.500", "2.25", "3.750"], "–, 3, not “2.25”", "text"), (de, "Betrag", ["1\u{202F}200\u{00A0}€", "100\u{2009}€", "1\u{2009}200 €"], "2.500 €, 3", "1200 100 1200"), (de, "Menge", ["2 500 g", "1 500 g"], "4.000 g, 2", "2500 1500"),
    ])
    verify("Sum: the whole cell is a number, or nothing is added and the cell is named", [
        (de, "Preis", ["~~199~~ 149 €", "~~120~~ 100 €"], "–, 2, not “~~199~~ 149 €”", "text"), (de, "Preis", ["100 €", "~~199~~ 149 €"], "–, 2, not “~~199~~ 149 €”", "text"), (de, "Preis", ["100<sup>2</sup> €", "100 €"], "–, 2, not “100<sup>2</sup> €”", "text"),
        (de, "Betrag", ["12,5<sup>1</sup>", "100,5"], "–, 2, not “12,5<sup>1</sup>”", "text"), (de, "Preis", ["100[^1] €", "100 €"], "–, 2, not “100[^1] €”", "text"), (de, "Betrag", ["12[1](https://a.example)", "100"], "–, 2, not “12[1]”", "text"),
        (de, "Betrag", ["12[1](#note)", "100"], "–, 2, not “12[1]”", "text"), (de, "Betrag", ["100 €*", "200 €"], "–, 2, not “100 €*”", "text"), (de, "Betrag", ["100 €²", "200 €"], "–, 2, not “100 €²”", "text"), (de, "Betrag", ["100²", "200"], "–, 2, not “100²”", "text"),
        (de, "Betrag", ["50 €-", "20 €-"], "–, 2, not “50 €-”", "text"), (de, "Betrag", ["500 €", "(50 €)"], "–, 2, not “(50 €)”", "text"), (de, "Betrag", ["–50 €", "−20 €", "200 €"], "130 €, 3", "-50 -20 200"), (de, "Menge", ["50 kg-", "20 kg-"], "–, 2", "text"),
        (de, "Betrag", ["100-200 €", "100–200 €", "ab 50 €", "ca. 20 €"], "–, 4, not “100-200 €”", "text"), (de, "Preis", ["ca. 25 €", "10 €"], "–, 2, not “ca. 25 €”", "text"), (de, "Betrag", ["100<br>200 €", "100 €"], "–, 2, not “100 200 €”", "text"),
        (de, "Menge", ["2x500 g", "3x500 g"], "–, 2", "text"), (de, "Kosten", ["9,99 €/Monat", "12,99 €/Monat"], "–, 2, not “9,99 €/Monat”", "text"), (de, "Umsatz", ["1,5 Mio. €", "900 Tsd. €"], "–, 2, not “1,5 Mio. €”", "text"), (de, "Preis", ["25 €", "kostenlos", "5 €"], "–, 3, not “kostenlos”", "text"),
        (de, "Betrag", ["500 € Rabatt", "300 € Rabatt"], "–, 2, not “500 € Rabatt”", "text"),
        // One currency, one unit.
        (en, "Amount", ["€1,200", "3.500"], "–, 2, not “3.500”", "text"), (de, "Betrag", ["1.500 €", "1.250"], "–, 2, not “1.250”", "text"), (de, "Preis", ["5 €", "$5"], "–, 2, not “$5”", "text"), (de, "Preis", ["5 €", "€5"], "10 €, 2", "5 5"),
        (de, "Menge", ["500 g", "1 kg", "1 l"], "–, 3, not “1 kg”", "text"), (de, "Dauer", ["1 Stunde", "3 Stunden"], "–, 2, not “3 Stunden”", "text"), (de, "Menge", ["2 Packungen", "1 Packung"], "–, 2, not “1 Packung”", "text"),
    ])
    verify("Sum: per cents, days, times, months, places and chapters are never added", [
        (de, "Anteil", ["62 %", "20 %"], "Ø 41 %, 2", "0.62 0.2"), (en, "Share", ["12.5%", "5%"], "Ø 8.75%, 2", "0.125 0.05"), (de, "Uhrzeit", ["8:30", "7:45"], "–, 2", "text"), (de, "Stunden", ["8.30", "7.45"], "–, 2, not “8.30”", "text"),
        (de, "Zeit", ["5.30 min", "6.45 min"], "–, 2, not “5.30 min”", "text"), (de, "Uhrzeit", ["9.30", "14.15"], "–, 2, not “9.30”", "text"), (de, "Uhrzeit", ["14 Uhr", "15 Uhr"], "–, 2", "text"), (en, "Time", ["2 pm", "3 pm"], "–, 2", "text"), (en, "Place", ["4th", "5th"], "–, 2", "text"),
        (de, "Termin", ["24.12", "31.12"], "–, 2, not “24.12”", "text"), (en, "Date", ["24.12", "31.12"], "–, 2, not “24.12”", "text"), (de, "Kapitel", ["1.10", "1.11"], "–, 2, not “1.10”", "text"), (en, "Chapter", ["2.3", "2.10"], "–, 2, not “2.3”", "text"),
        (de, "Monat", ["11.2026", "12.2026"], "–, 2, not “11.2026”", "text"), (de, "Tag", ["14.11.2026", "7.11.2026"], "–, 2", "46340 46333"), (en, "Day", ["3 May", "5 May"], "–, 2", "text"), (de, "Tag", ["3. Oktober 2026", "28. Februar 2026"], "–, 2", "46298 46081"),
        (de, "Punkt", ["TOP 1", "TOP 2"], "–, 2", "text"), (de, "Farbe", ["RAL 9010", "RAL 7016"], "–, 2", "text"), (de, "Telefon", ["0171 1234567", "+49 170 1234567"], "–, 2", "text"), (de, "Konto", ["DE89 3704 0044", "0012"], "–, 2", "text"),
    ])
    verify("Sum: a total is found by its amount alone; where that leaves a doubt there is no sum", [
        (de, "Betrag", ["100,00 €", "50,00 €", "150,00 €", "28,50 €", "178,50 €"], "178,50 €, 3, without 2", "100 50 150 28.5 178.5"), (de, "Betrag", ["100,00 €", "50,00 €", "28,50 €", "178,50 €"], "178,50 €, 3, without 1", "100 50 28.5 178.5"),
        (de, "Betrag", ["100 €", "200 €", "300 €", "400 €", "500 €", "900 €"], "1.200 €, 4, without 2", "100 200 300 400 500 900"), (de, "Betrag", ["100 €", "200 €", "", "300 €"], "300 €, 2, without 1", "100 200 300"),
        // Something still follows, it stands on top, it was rounded, or it closes only a part.
        (de, "Betrag", ["100,00 €", "50,00 €", "150,00 €", "50,00 €", "100,00 €"], "–, 5, a total?", "100 50 150 50 100"), (de, "Betrag", ["1.240,00 €", "80,50 €", "1.320,50 €", "40,00 €"], "–, 4, a total?", "1240 80.5 1320.5 40"),
        (de, "Betrag", ["3.000 €", "1.000 €", "450 €", "1.550 €"], "–, 4, a total?", "3000 1000 450 1550"), (de, "Anteil", ["33,33 €", "33,33 €", "33,33 €", "100,00 €"], "–, 4, a total?", "33.33 33.33 33.33 100"), (de, "Betrag", ["3.000 €", "800 €", "400 €", "1.200 €", "1.700 €"], "–, 5, a total?", "3000 800 400 1200 1700"),
        (de, "Menge", ["1", "2", "3"], "–, 3, a total?", "1 2 3"), (de, "Menge", ["2", "1", "3", "5"], "–, 4, a total?", "2 1 3 5"), (de, "Menge", ["5", "2", "1", "3", "4"], "15, 5", "5 2 1 3 4"),
        // Equal rows are rows.
        (de, "Miete", ["800 €", "800 €"], "1.600 €, 2", "800 800"), (de, "Miete", ["800 €", "800 €", "800 €"], "2.400 €, 3", "800 800 800"), (de, "Betrag", ["0 €", "800 €", "800 €"], "1.600 €, 3", "0 800 800"),
        // What it means is not for Pippa to say: every row is in it, and the line tells how many.
        (de, "Betrag", ["800 €", "400 €", "100 €", "250 €"], "1.550 €, 4", "800 400 100 250"), (en, "Amount", ["€1,190.00", "€59.50", "€199.50"], "€1,449.00, 3", "1190 59.5 199.5"), (de, "Restschuld", ["95.000 €", "90.000 €", "85.000 €"], "270.000 €, 3", "95000 90000 85000"),
        (de, "PLZ", ["80331", "50667"], "130.998, 2", "80331 50667"), (de, "Kosten", ["100 €", "200 €", "150 €"], "450 €, 3", "100 200 150"),
    ])

    check("Sum: tables built with subtotals, tax and a total give back what was put in") {
        var random = Dice(state: 31)
        func amount() -> Decimal { Decimal(Int(random.next() % 90_000) + 10_001) / 100 }
        for _ in 0..<3_000 {
            var rows: [Decimal] = [], all = Decimal(0), totals = 0
            let isOne = random.next() % 4 == 0
            for _ in 0..<Int(random.next() % 3 + 1) {
                let group = (0..<(isOne ? 1 : Int(random.next() % 3 + 2))).map { _ in amount() }, sum = group.reduce(0, +)
                rows += group + [sum]; all += sum; totals += 1
            }
            let tax = amount()
            rows += [tax, all + tax]; all += tax; totals += 1
            let cells = rows.map { "\($0) €".replacingOccurrences(of: ".", with: ",") }, summary = LiveTable(DocumentTable(header: ["Betrag"], rows: cells.map { [$0] }), decimalComma: true).summary(of: 0)
            let sum = summary.sum.flatMap { Decimal(string: $0.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: "."), locale: Locale(identifier: "en_US_POSIX")) }
            if sum != all || summary.count != rows.count - totals || summary.note != .withoutTotals(totals) { print("    \(cells): \(summary), not \(all)"); return false }
        }
        return true
    }
    check("Sum: the hint finds every row that equals two or more beside it; of small numbers only one that equals all of them") {
        var random = Dice(state: 3)
        for round in 0..<6_000 {
            let scale = round % 2 == 0 ? 1 : 100
            let numbers = (0..<Int(random.next() % 8)).map { _ in Decimal((Int(random.next() % 9) - 2) * scale) }, filled = numbers.filter { $0 != 0 }
            let expected = filled.indices.contains { row in
                (0..<max(0, row - 1)).contains { filled[$0..<row].reduce(0, +) == filled[row] && (scale == 100 || $0 == 0) }
                    || (row + 3 <= filled.count && (row + 3...filled.count).contains { filled[(row + 1)..<$0].reduce(0, +) == filled[row] && (scale == 100 || $0 == filled.count) })
            }
            if LiveTable.holdsTotal(numbers, digits: 0) != expected { print("    \(numbers): \(expected)"); return false }
        }
        return true
    }
    check("Sum: random columns are the same numbers on the screen and in Excel, a sum has a number in every row, and every row is in it or told") {
        var random = Dice(state: 19)
        func pick<T>(_ all: [T]) -> T { all[Int(random.next() % UInt64(all.count))] }
        let amounts = ["1.200", "1,200", "12", "2,5", "2.5", "0,125", "1.200,50", "1,200.50", "950", "1.250.000", "7.75", "1.30", "2026", "007", "24.12", "–5", "-3", "8:30", "(3)", "~~9~~ 8"]
        for _ in 0..<3_000 {
            let unit = pick([" €", " kg", " h", "", " %", " EUR", "€/l"]), cells = (0..<Int(random.next() % 4 + 2)).map { _ in pick(amounts) + (random.next() % 12 == 0 ? pick([" €", " l", "", "*"]) : unit) }
            let table = DocumentTable.tables(in: pick([de, en]) + "\n\n| A |\n|---|\n" + cells.map { "| \($0) |" }.joined(separator: "\n"))[0], comma = pick([true, false, nil] as [Bool?])
            let live = LiveTable(table, decimalComma: comma), summary = live.summary(of: 0), column = ColumnReader(table.rows.map { $0[0] }, decimalComma: comma)
            let stored = String(decoding: ZipReader(XLSXWriter.data([table], decimalComma: comma))!.read("xl/worksheets/sheet1.xml")!, as: UTF8.self).components(separatedBy: "<v>").count - 1
            var left = 0
            if case .withoutTotals(let rows)? = summary.note { left = rows }
            guard stored == (live.isNumeric[0] ? cells.count : 0), summary.count + left == cells.count, summary.sum == nil || live.isNumeric[0], !live.isNumeric[0] || column.cells.allSatisfy(\.isNumber) else {
                print("    \(cells), \(String(describing: comma)): \(stored) in Excel, \(live.isNumeric[0]) here, \(summary)")
                return false
            }
        }
        return true
    }
}
