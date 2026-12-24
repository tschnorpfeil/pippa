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
            let here = column(cells).isNumeric[0], there = CellValue.column(cells, decimalComma: true).allSatisfy(\.isNumber)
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
    check("Sum: only what adds up is summed: one currency, a quantity in one unit, or plain numbers under a heading that counts") {
        let sums: [(heading: String, cells: [String], sum: String?)] = [
            ("Preis", ["5 €", "7,50 €"], "12,50 €"), ("", ["5 €", "7 €"], "12 €"), ("Price", ["$5", "$7.50"], "$12.50"), ("Kosten", ["CHF 1'200", "CHF 900.50"], "CHF 2,100.50"),
            ("Buchung", ["(500 €)", "300 €", "5,00- €", "-€5"], "−210,00 €"), ("Umsatz", ["5 €", "7 €"], "12 €"), ("Dauer", ["1,5 h", "2,25 h"], "3,75 h"), ("Dauer (min)", ["90 min", "30 min"], "120 min"),
            ("Arbeitszeit", ["2 Stunden", "3 Stunden"], "5 Stunden"), ("Gewicht", ["1.200 kg", "950 kg"], "2.150 kg"), ("Verbrauch", ["12 kWh", "8 kWh"], "20 kWh"), ("Strecke", ["3 km", "4,5 km"], "7,5 km"),
            ("Material", ["3 Stück", "4 Stück"], "7 Stück"), ("Milch", ["2 l", "0,5 l"], "2,5 l"), ("Anzahl", ["3", "4"], "7"), ("Menge (Kartons)", ["1.200", "300"], "1.500"), ("Betrag", ["12,50", "7,50"], "20,00"),
            ("Kosten in €", ["100", "50"], "150"), ("Quantity", ["3", "4"], "7"),
            // Dates, times, clocks and years.
            ("Datum", ["24.12", "31.12"], nil), ("Betrag am", ["14.11.2026", "7.11.2026"], nil), ("Uhrzeit", ["9:05", "11:00"], nil), ("Dauer", ["1h30", "2h30"], nil), ("Dauer", ["1.30 h", "2.45 h"], nil),
            ("Dauer", ["1:30 h", "2:45 h"], nil), ("Jahr", ["2024", "2025"], nil), ("Gründungsjahr", ["1850", "1920"], nil), ("Jahr", ["1.850", "1.920"], nil), ("Laufzeit", ["2 Jahre", "3 Jahre"], nil),
            // Percent, rates, averages, scores and names.
            ("Anteil", ["62 %", "20 %", "18 %"], nil), ("Rabatt", ["10 %", "5 %"], nil), ("Stundensatz", ["45 €", "60 €"], nil), ("Preis pro Nacht", ["80 €", "90 €"], nil), ("Price per night", ["$80", "$90"], nil),
            ("€/kg", ["3 €", "4 €"], nil), ("Preis", ["500 €/Monat", "300 €/Monat"], nil), ("Einzelpreis", ["5 €", "6 €"], nil), ("Unit price", ["$5", "$6"], nil), ("Ø Kosten", ["5 €", "6 €"], nil),
            ("Durchschnittspreis", ["5 €", "6 €"], nil), ("Average cost", ["$5", "$6"], nil), ("Kontostand", ["500 €", "300 €"], nil), ("Zählerstand", ["1.234 kWh", "1.456 kWh"], nil), ("Kilometerstand", ["12.000 km", "15.000 km"], nil), ("Meter reading", ["200 kWh", "300 kWh"], nil), ("Größe", ["1,80 m", "1,75 m"], nil), ("Height", ["180 cm", "175 cm"], nil), ("Bewertung", ["4,7", "3,9"], nil), ("Punkte", ["12", "15"], nil), ("Kundennummer", ["4711", "4712"], nil),
            ("ID", ["12", "13"], nil), ("Rang", ["1", "2"], nil), ("Temperatur", ["20 °C", "25 °C"], nil), ("Tempo", ["50 km/h", "30 km/h"], nil), ("Alter", ["34", "36"], nil), ("Wert", ["3", "4"], nil), ("", ["3", "4"], nil),
            // What is not one kind of amount.
            ("Preis", ["5 €", "$5"], nil), ("Preis", ["5 €", "5"], nil), ("Preis", ["10–20 €", "30–40 €"], nil), ("Preis", ["500 €¹", "300 €²"], nil), ("Preis", ["500 €", "300 €²"], nil), ("Preis", ["500 € Rabatt", "300 € Rabatt"], nil),
            ("Gewicht", ["1 kg", "500 g"], nil), ("Preis", ["100 €", "5,– €"], nil), ("Umsatz", ["1,5 Mio. €", "900 Tsd. €"], nil), ("Preis", ["ca. 5 €", "ca. 6 €"], nil), ("Preis", ["0,125 €", "0,250 €"], nil), ("Preis", ["5 €"], nil),
        ]
        var wrong = 0
        for (heading, cells, sum) in sums {
            let found = column(cells, header: heading).summary(of: 0)
            if found.sum != sum || found.count != cells.count { wrong += 1; print("    \(heading) \(cells): \(found.sum ?? "–"), not \(sum ?? "–")") }
        }
        return wrong == 0
    }
    check("Average: beside every sum, and for ratings, temperatures, shares and rates; never for years or numbers that are names") {
        func average(_ heading: String, _ cells: [String]) -> String? { column(cells, header: heading).summary(of: 0).average }
        return average("Preis", ["5 €", "6 €"]) == "5,5 €" && average("Bewertung", ["4,7", "3,9"]) == "4,3" && average("Temperatur", ["20 °C", "25 °C"]) == "22,5 °C" && average("Veränderung", ["12 %", "5 %"]) == "8,5 %"
            && average("Stundensatz", ["45 €", "60 €"]) == "52,5 €" && average("Jahr", ["2024", "2025"]) == nil && average("Kundennummer", ["4711", "4712"]) == nil && average("Preis", ["5 €", "$5"]) == nil
    }

    // MARK: The answer decides

    func summary(_ answer: String, _ column: Int = 1) -> LiveTable.Summary { LiveTable(DocumentTable.tables(in: answer)[0], decimalComma: NumberConvention.decimalComma(in: answer)).summary(of: column) }
    func sheet(_ answer: String) -> (cells: String, formats: String) {
        let zip = ZipReader(XLSXWriter.data(DocumentTable.tables(in: answer), decimalComma: NumberConvention.decimalComma(in: answer)))
        func read(_ name: String) -> String { zip?.read(name).map { String(decoding: $0, as: UTF8.self) } ?? "" }
        return (read("xl/worksheets/sheet1.xml"), read("xl/styles.xml"))
    }
    let parts = [["Miete", "1.000,00 €"], ["Strom", "80,50 €"], ["Wasser", "19,50 €"]]
    func bill(_ rows: [(String, String)]) -> LiveTable.Summary { table(["Posten", "Betrag"], rows.map { [$0.0, $0.1] }).summary(of: 1) }
    check("Total: a row stays out of the sum when its label says so and its amount is the sum of the others") {
        ["Gesamtkosten", "Endsumme", "Gesamtpreis", "Σ", "∑ Kosten", "Overall", "Macht zusammen", "Kosten insgesamt", "Total 2026", "Grand total", "Sub-total", "Zwischensumme",
         "Summe (netto)", "Rechnungsbetrag brutto", "Nettobetrag", "Saldo", "Net", "**Gesamt**"].allSatisfy { name in
            [0, 3].allSatisfy { place in
                [("1.100,00 €", true), ("951,00 €", false), ("1.100,01 €", false)].allSatisfy { amount, fits in
                    var rows = parts
                    rows.insert([InlineText.plain(name), amount], at: place)
                    let bill = table(["Posten", "Betrag"], rows).summary(of: 1)
                    let isRight = fits ? bill.sum == "1.100,00 €" && bill.average == "366,67 €" && bill.count == 3 && bill.notes == [.withoutTotals]
                        : bill.sum == nil && bill.average == nil && bill.count == 4 && bill.notes == [.maybeTotal]
                    if !isRight { print("    \(name) \(amount) at \(place): \(bill)") }
                    return isRight
                }
            }
        }
    }
    check("Total: shops and rows that are only called so are never left out silently: no sum, and the bar says why") {
        let doubtful: [(String, [(String, String)])] = [
            ("the supermarket Netto", [("Rewe", "82,10 €"), ("Netto", "41,30 €"), ("Aldi", "120,00 €")]), ("the petrol station Total", [("Aral", "82,10 €"), ("Total", "41,30 €"), ("Shell", "120,00 €")]),
            ("a shop that happens to equal those before it", [("Rewe", "10 €"), ("Aldi", "20 €"), ("Netto", "30 €"), ("Lidl", "5 €")]), ("a shop that equals the one before it", [("Rewe", "10 €"), ("Netto", "10 €")]),
            ("houses", [("Haus A gesamt", "10 €"), ("Haus B gesamt", "20 €"), ("Haus C gesamt", "31 €")]), ("a total that was added up wrongly", [("A", "10 €"), ("B", "20 €"), ("Summe", "31 €")]),
            ("tax that is already in it", [("A", "59,50 €"), ("B", "59,50 €"), ("Summe", "119,00 €"), ("Darin MwSt.", "19,00 €")]), ("net, tax and gross without what they are for", [("Netto", "100,00 €"), ("MwSt.", "19,00 €"), ("Brutto", "119,00 €")]),
            ("an average row", [("A", "10 €"), ("B", "20 €"), ("Durchschnitt", "15 €")]),
        ]
        return doubtful.allSatisfy { name, rows in
            let found = bill(rows)
            if found.sum != nil || found.average != nil || found.notes != [.maybeTotal] || found.count != rows.count { print("    \(name): \(found)") }
            return found.sum == nil && found.average == nil && found.notes == [.maybeTotal] && found.count == rows.count
        }
    }
    check("Total: subtotals, net, tax and gross, and a total for some columns only") {
        let groups = bill([("A", "1 €"), ("B", "2 €"), ("Zwischensumme", "3 €"), ("C", "4 €"), ("D", "5 €"), ("Zwischensumme", "9 €"), ("Gesamt", "12 €")])
        let tax = bill([("Transport", "100,00 €"), ("Kartons", "50,00 €"), ("Netto", "150,00 €"), ("MwSt. 19 %", "28,50 €"), ("Brutto", "178,50 €")])
        let two = table(["Posten", "Menge", "Preis"], [["A", "2 kg", "5 €"], ["B", "3 kg", "7 €"], ["Summe", "", "12 €"]])
        let odd = table(["Posten", "Menge", "Preis"], [["A", "2 kg", "5 €"], ["B", "3 kg", "7 €"], ["Summe", "9 kg", "12 €"]])
        return groups.sum == "12 €" && groups.count == 4 && tax.sum == "178,50 €" && tax.count == 3 && [groups, tax].allSatisfy { $0.notes == [.withoutTotals] }
            && two.summary(of: 1).sum == "5 kg" && two.summary(of: 1).notes.isEmpty && two.summary(of: 2).sum == "12 €" && two.summary(of: 0).count == 2
            && odd.summary(of: 1).sum == nil && odd.summary(of: 1).notes == [.maybeTotal] && odd.summary(of: 2).sum == "12 €"
    }
    check("Total: a label that only begins like one is an ordinary row") {
        ["Gesamtschule Nord", "Nettokaltmiete", "Totalschaden", "Bruttolohn Jana", "Sommerfest", "Summer camp"].allSatisfy { name in
            table(["Posten", "Betrag"], parts + [[name, "100,00 €"]]).summary(of: 1).sum == "1.200,00 €"
        } && table(["Posten", "Betrag"], parts).summary(of: 1).notes.isEmpty
    }
    check("Total: without such a word every row is summed, and where one equals its neighbours the bar says that it may be one") {
        func hours(_ cells: [String]) -> LiveTable.Summary { column(cells, header: "Dauer").summary(of: 0) }
        let below = hours(["4 h", "4 h", "8 h"]), above = hours(["8 h", "4 h", "4 h"]), none = hours(["4 h", "4 h", "9 h"]), same = hours(["0 h", "4 h", "4 h"])
        let all = bill([("Transport", "500 €"), ("Kartons", "451 €"), ("Zu zahlen", "951 €")]), rounded = bill([("A", "33,33 €"), ("B", "33,33 €"), ("C", "33,33 €"), ("Alles", "100,00 €")])
        return below.sum == "16 h" && above.sum == "16 h" && all.sum == "1.902 €" && [below, above, all, rounded].allSatisfy { $0.notes == [.maybeTotal] } && none.sum == "17 h" && none.notes.isEmpty && same.notes.isEmpty
    }
    check("Total: the hint finds every row that equals two or more beside it, and no other") {
        var random = Dice(state: 3)
        for _ in 0..<3_000 {
            let numbers = (0..<Int(random.next() % 8)).map { _ in Decimal(Int(random.next() % 9)) - 2 }, filled = numbers.filter { $0 != 0 }
            let expected = filled.indices.contains { row in
                (0..<max(0, row - 1)).contains { filled[$0..<row].reduce(0, +) == filled[row] }
                    || (row + 3 <= filled.count && (row + 3...filled.count).contains { filled[(row + 1)..<$0].reduce(0, +) == filled[row] })
            }
            if LiveTable.holdsTotal(numbers, digits: 0) != expected { print("    \(numbers): \(expected)"); return false }
        }
        return true
    }
    check("Live table: totals at the top and at the end stay there when the others are sorted") {
        let sorted = table(["Posten", "Betrag"], [["Gesamt", "6 €"], ["B", "2 €"], ["C", "1 €"], ["A", "3 €"], ["Summe", "6 €"]])
        // A shop with such a name is a row like the others, wherever it stands.
        let shops = table(["Laden", "Betrag"], [["Rewe", "82,10 €"], ["Aldi", "20,00 €"], ["Netto", "41,30 €"]])
        return sorted.order(.init(column: 1, ascending: true)) == [0, 2, 1, 3, 4] && sorted.order(.init(column: 0, ascending: false)) == [0, 2, 1, 3, 4]
            && shops.order(.init(column: 1, ascending: true)) == [1, 2, 0] && shops.totals == 0
    }
    check("Live table: extreme numbers and random tables are sorted, summed and written, and the sum is right") {
        let far = column(["0,0000001 m", "5.000.000.000.000 m", "10.000.000.000.000 m", "40.000.000.000.000 m"], header: "Länge").summary(of: 0)
        guard far.sum == "55.000.000.000.000,0000001 m" else { print("    \(far)"); return false }
        var random = Dice(state: 7)
        func pick<T>(_ all: [T]) -> T { all[Int(random.next() % UInt64(all.count))] }
        let extreme = ["0,0000001", "40.000.000.000.000", "−999.999.999.999.999", "999.999.999.999.999", "0,000000000000001", "0", "1", "−1", "12,5", "99999999999999999999999999", "1.000.000.000.000,01", "4", "8"]
        let odd = ["", "–", "1e99", "14.11.2026", "3. Oktober 2026", "31.12.9999", "2026-02-30", "Text", "+5", "(3)", "12.2026", "1/2", "NaN", "∞", "٣", "12 %", "100.000.000.000 %", "$5", "0,5 kg", "99:99", "13/13/9999"]
        let labels = ["Miete", "Summe", "Gesamt", "A", "", "Netto", "4", "Σ"]
        for _ in 0..<4_000 {
            let unit = pick([" m", " €", "", " kg", " %"]), isOdd = random.next() % 4 == 0
            let rows = (0..<Int(random.next() % 9)).map { _ in [pick(labels), isOdd && random.next() % 2 == 0 ? pick(odd) : pick(extreme) + unit] }
            let live = table(["", "Betrag"], rows), sheet = XLSXWriter.data([live.table], decimalComma: true)
            guard !sheet.isEmpty, !live.table.html.isEmpty else { return false }
            for column in 0..<live.table.columnCount {
                for up in [true, false] { guard live.order(.init(column: column, ascending: up)).sorted() == Array(rows.indices) else { return false } }
                let summary = live.summary(of: column)
                guard column == 1, let sum = summary.sum else { continue }
                // The same sum, added up here from the rows that count.
                let counted = rows.filter { !["Summe", "Gesamt", "Netto", "Σ"].contains($0[0]) && $0[1] != "" && $0[1] != "–" }
                let values = ColumnReader.read(counted.map { $0[1] } + [sum], decimalComma: true).compactMap { if case .number(let value, _) = $0 { value } else { nil } }
                // Longer than fifteen digits a number is a name to the reader: nothing to compare with.
                guard values.count == counted.count + 1 else { continue }
                if abs(values.dropLast().reduce(0, +) - values.last!) > Decimal(string: "0.0000000001")! { print("    \(rows): \(sum)"); return false }
            }
        }
        return column(["0,0000001 m", "40.000.000.000.000 m", "1 m"], header: "Länge").summary(of: 0).sum == "40.000.000.000.001,0000001 m"
    }
    let german = "Hier ist, was auf der Rechnung der Umzugsfirma zu den einzelnen Posten steht.", english = "Here is what the invoice from the moving company says about each of the items."
    func offer(_ words: String, _ heading: String, _ cells: [String], more: String = "") -> String {
        words + "\n\n| Name | \(heading) |\n|---|---:|\n" + zip(["Anna", "Ben", "Carla", "David"], cells).map { "| \($0) | \($1) |" }.joined(separator: "\n") + more
    }
    /// The numbers of the second column in the Excel file; the rest of its cells are text.
    func stored(_ answer: String) -> [String] { sheet(answer).cells.components(separatedBy: "<v>").dropFirst().map { $0.components(separatedBy: "</v>")[0] } }
    check("Numbers: money never has three decimals: three digits behind one mark are thousands in either language, here and in Excel") {
        let money: [([String], String, [String])] = [
            (["1.200 €", "950 €", "300 €"], "2.450 €", ["1200", "950", "300"]), (["1.200 €", "2.500 €"], "3.700 €", ["1200", "2500"]), (["1.200 EUR", "950 EUR"], "2.150 EUR", ["1200", "950"]),
            (["$1.200", "$900"], "$2.100", ["1200", "900"]), (["€1,200", "€950"], "€2,150", ["1200", "950"]), (["$1,200", "$900"], "$2,100", ["1200", "900"]), (["1,200 $", "12,000 $"], "13,200 $", ["1200", "12000"]),
        ]
        return money.allSatisfy { cells, sum, numbers in
            [german, english].allSatisfy { words in
                let answer = offer(words, "Betrag", cells), found = summary(answer).sum
                if found != sum || stored(answer) != numbers { print("    \(cells) in \(words == german ? "German" : "English"): \(found ?? "–"), \(stored(answer))") }
                return found == sum && stored(answer) == numbers
            }
        }
    }
    check("Numbers: without a currency three digits behind one mark count only as the thousands of the answer's language, or where the column shows its way of writing") {
        let cases: [(String, [String], String?, [String])] = [
            (german, ["1.200 kg", "950 kg"], "2.150 kg", ["1200", "950"]), (english, ["1,200 kg", "950 kg"], "2,150 kg", ["1200", "950"]),
            // The other language's thousands, or a decimal number with three digits: nobody can say.
            (german, ["1,200 kg", "950 kg"], nil, ["950"]), (english, ["1.200 kg", "950 kg"], nil, ["950"]), ("", ["1.200 kg", "950 kg"], nil, ["950"]), (german, ["1,200", "950"], nil, ["950"]),
            // Another value of the column says it.
            (german, ["1,200 kg", "2.5 kg"], "1,202.5 kg", ["1200", "2.5"]), (english, ["1.200 kg", "2,5 kg"], "1.202,5 kg", ["1200", "2.5"]), (english, ["1.200 kg", "1.200.000 kg"], "1.201.200 kg", ["1200", "1200000"]),
            (german, ["0,125 kg", "1,250 kg"], "1,375 kg", ["0.125", "1.25"]),
            // Both ways in one column.
            (german, ["1.200,5 kg", "2,300.5 kg"], nil, []), (german, ["1.200 €", "4,180.50 €", "1.320,75 €"], nil, []),
        ]
        return cases.allSatisfy { words, cells, sum, numbers in
            let answer = offer(words, "Menge", cells), found = summary(answer)
            let isRight = found.sum == sum && stored(answer) == numbers && (sum != nil || { if case .unclear? = found.notes.first { true } else { false } }())
            if !isRight { print("    \(cells) in \(words == german ? "German" : words == english ? "English" : "no language"): \(found), \(stored(answer))") }
            return isRight
        }
    }
    check("Numbers: an answer that writes its other numbers the other way does not decide by its language") {
        let prose = german + " Zusammen sind es 14,180.50 €.", ratings = "\n\n| Name | Note |\n|---|---|\n| Anna | 4.7 |\n| Ben | 3.9 |"
        return summary(offer(prose, "Gewicht", ["1.200 kg", "950 kg"])).notes == [.unclear("1.200 kg")]
            && summary(offer(german, "Gewicht", ["1.200 kg", "950 kg"], more: ratings)).notes == [.unclear("1.200 kg")]
            // Money is clear by itself.
            && summary(offer(prose, "Preis", ["1.200 €", "950 €"])).sum == "2.150 €"
    }
    check("Numbers: random columns are the same numbers on the screen and in Excel, and a sum has a number in every row") {
        var random = Dice(state: 19)
        func pick<T>(_ all: [T]) -> T { all[Int(random.next() % UInt64(all.count))] }
        let amounts = ["1.200", "1,200", "12", "2,5", "2.5", "0,125", "1.200,50", "1,200.50", "950", "1.250.000", "7.75", "1.30", "2026", "007"]
        for _ in 0..<1_500 {
            let unit = pick([" €", " kg", " h", "", " %", " EUR"]), cells = (0..<Int(random.next() % 3 + 2)).map { _ in pick(amounts) + (random.next() % 12 == 0 ? pick([" €", " l", ""]) : unit) }
            let answer = offer(pick([german, english, ""]), pick(["Betrag", "Menge", "Dauer", "Wert"]), cells), live = LiveTable(DocumentTable.tables(in: answer)[0], decimalComma: NumberConvention.decimalComma(in: answer))
            let count = stored(answer).count, sum = live.summary(of: 1).sum
            if (count == cells.count) != live.isNumeric[1] || (sum != nil && count != cells.count) { print("    \(cells): \(count) in Excel, \(live.isNumeric[1]) here, \(sum ?? "–")"); return false }
        }
        return true
    }
    check("Excel: a unit and a written date are the same number and date in the file as on the screen") {
        let file = sheet("Die Kisten für den Umzug und wann sie gepackt werden.\n\n| Kiste | Gewicht | Tag |\n|---|---|---|\n| Bücher | 12 kg | 3. Oktober 2026 |\n| Töpfe | 1.250,5 kg | 28. Februar 2026 |")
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

    check("CSV and clipboard: a cell that starts a formula is harmless whatever mark the reading app takes for the next cell") {
        func lines(_ text: String, _ separator: Character) -> [String] {
            // As an app splits a file: quotes count only where a cell begins with one.
            var cells: [String] = [], cell = "", isQuoted = false, characters = Array(text.unicodeScalars), index = 0
            characters.append("\n")
            while index < characters.count {
                let next = Character(characters[index])
                if isQuoted { if next == "\"" { if index + 1 < characters.count, characters[index + 1] == "\"" { cell += "\""; index += 1 } else { isQuoted = false } } else { cell.append(next) } }
                else if next == "\"", cell.isEmpty { isQuoted = true }
                else if next == separator || next == "\n" || next == "\r" { cells.append(cell); cell = "" }
                else { cell.append(next) }
                index += 1
            }
            return cells
        }
        var random = Dice(state: 23)
        let pieces = ["=1+1", "@SUM(A1)", "+cmd|' /C calc'!A0", "-2+3", ";", ",", "\t", "\n", "\r\n", "\"", " ", "Miete", "5,00", "'", "-5", "|"]
        let given = ["Miete,=1+1", "Miete;=1+1", "Miete\t=1+1", "Miete, =1+1", "Miete,\"=1+1\"", "a\n=1+1", "a;b,@x", "=1+1", "Miete;-2+3"] + (0..<4_000).map { _ in (0..<Int(random.next() % 6 + 1)).map { _ in pieces[Int(random.next() % UInt64(pieces.count))] }.joined() }
        for text in given {
            let table = DocumentTable(header: ["A", "B"], rows: [[text, "x"], ["y", text]])
            for (file, own) in [(String(decoding: CSVWriter.data([table], semicolon: true), as: UTF8.self), ";"), (String(decoding: CSVWriter.data([table], semicolon: false), as: UTF8.self), ","), (table.tabSeparated, "\t")] {
                for separator: Character in [";", ",", "\t"] {
                    for cell in lines(String(file.drop { $0 == "\u{FEFF}" }), separator) {
                        let start = cell.trimmingCharacters(in: CharacterSet(charactersIn: " \"\u{00A0}"))
                        // A plain number keeps its sign, also where the next cell runs into it.
                        if let first = start.first, "=@+-".contains(first), start.range(of: #"(?s)^[-+][\d.,]+\s*([;,\t](?![=+@-]).*)?$"#, options: .regularExpression) == nil {
                            print("    \(text.debugDescription) for “\(own)” read with “\(separator)”: \(cell.debugDescription)")
                            return false
                        }
                    }
                }
            }
        }
        // Ordinary words stay as they are.
        return ["Müller, Anna", "3,5 bis 4", "a;b", "5,- €", "100,-", "-1.234,50 €", "-", "Straße 5; 2. Stock", "Rock-'n'-Roll, Jazz"].allSatisfy { !String(decoding: CSVWriter.data([DocumentTable(header: ["A"], rows: [[$0]])], semicolon: true), as: UTF8.self).replacingOccurrences(of: "-'n'-", with: "").contains("'") }
    }
    check("Panel: the conversation keeps its 420 pt beside a list of any width, or the panel covers it") {
        for list in stride(from: CGFloat(200), through: 340, by: 20) {
            for window in stride(from: CGFloat(400), through: 2400, by: 1) {
                let limit = PanelRoom.limit(window: window, list: list), shown = window < PanelRoom.compactBelow ? 0 : list
                let isRight = PanelRoom.covers(window: window, list: list) ? limit == window : limit >= PanelRoom.minPanel && window - shown - limit >= PanelRoom.minConversation
                if !isRight { print("    a window of \(window) pt with a list of \(list) pt: panel \(limit), conversation \(window - shown - limit)"); return false }
            }
        }
        return PanelRoom.limit(window: 640, list: 248) == 640 && PanelRoom.limit(window: 2000, list: 248) == 760 && !PanelRoom.covers(window: 1100, list: 340)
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
    check("Draft: a correction takes the place of the whole draft, also of words on its opening line and between longer marks") {
        for (open, close) in [("```draft Hallo Anna,", "```"), ("``` draft Hallo Anna,", "```"), ("````draft", "````"), ("  ```Draft  Hallo Anna,", "  ```")] {
            let answer = "Hier:\n\n\(open)\npasst 10:00?\n\(close)\n\nEnde"
            guard let new = MarkdownBlock.replaceDraft(1, with: "Betreff: Neu\n\nKurz.", in: answer) else { print("    \(open): not found"); return false }
            let blocks = MarkdownBlock.parse(new.text)
            guard blocks.count == 3, case .artifact(let artifact) = blocks[1], artifact.kind == .draft, artifact.complete, artifact.source == "Betreff: Neu\n\nKurz.", blocks[2] == .paragraph("Ende") else {
                print("    \(open): \(new.text.debugDescription)")
                return false
            }
        }
        return true
    }
    check("Draft: whatever is typed, the answer holds the same draft and nothing gets out of it") {
        for (to, subject, body) in [("", "", "An: alle\nBetreff: Fest\n\nKommt!"), ("Anna", "", "Hallo\n```\n- [ ] kein Kästchen\n```js\nEnde"), ("a@example.org, b@example.org", "Zwei", ""),
                                    ("", "Nur Betreff", "\n\nText\n"), ("", "", ""),
                                    ("Anna <a@example.org>\nBetreff: Falsch\n\nWeg", "Übergabe", "Text"), ("a@example.org\n```\nraus", "Übergabe", "Text"), ("Anna\r\nWeber\u{2028}<a@example.org>", "Eins", "a\r\n```\r\nb")] {
            var edit = DraftEdit(block: 0, source: draft)
            (edit.to, edit.subject, edit.body) = (to, subject, body)
            guard let text = MarkdownBlock.replaceDraft(0, with: edit.written, in: "```draft\n\(draft)\n```\n\nEnde")?.text else { return false }
            let blocks = MarkdownBlock.parse(text)
            guard blocks.count == 2, case .artifact(let artifact) = blocks[0] else { return false }
            let read = DraftText(artifact.source)
            guard read.to == edit.text.to, !read.to.contains(where: \.isNewline), read.subject == subject, read.address == edit.text.address,
                  read.body == body.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "```", with: "’’’").trimmingCharacters(in: .whitespacesAndNewlines) else {
                print("    \(to.debugDescription) → \(read)")
                return false
            }
        }
        return true
    }
    check("Draft: random typing never gets out of the draft, and its three fields stay apart") {
        var random = Dice(state: 11)
        let pieces = ["a", " ", "\n", "\r\n", "\r", "```", "`", "|", "- [ ] ", "An:", "To: ", "Betreff:", "Subject: ", "*", "#", "<a@example.org>", ",", "\t", "\u{2028}", "\u{85}", "~~~", "Ende"]
        func text() -> String { (0..<Int(random.next() % 7)).map { _ in pieces[Int(random.next() % UInt64(pieces.count))] }.joined() }
        for _ in 0..<5_000 {
            var edit = DraftEdit(block: 0, source: draft)
            (edit.to, edit.subject, edit.body) = (text(), text(), text())
            let blocks = MarkdownBlock.replaceDraft(0, with: edit.written, in: "```draft\n\(draft)\n```\n\nSchluss").map { MarkdownBlock.parse($0.text) } ?? []
            guard blocks.count == 2, case .artifact(let artifact) = blocks[0], artifact.complete, artifact.kind == .draft, blocks[1] == .paragraph("Schluss") else {
                print("    out of its block: \(edit)")
                return false
            }
            let read = DraftText(artifact.source), bare = CharacterSet(charactersIn: "* \t").union(.whitespacesAndNewlines)
            func same(_ a: String, _ b: String) -> Bool { a.trimmingCharacters(in: bare) == b.trimmingCharacters(in: bare) }
            guard same(read.to, edit.text.to), same(read.subject, edit.text.subject), read.address == edit.text.address else { print("    \(edit) → \(read)"); return false }
        }
        return true
    }
    check("Changes: two corrections in a long letter are both told, on their own") {
        let lines = (1...40).map { "Zeile \($0) mit einigen Worten, die niemand geändert hat." }, long = lines.joined(separator: " ")
        for letter in [lines.joined(separator: "\n"), long] {
            let source = "Betreff: Lang\n\n" + letter
            var edit = DraftEdit(block: 0, source: source)
            edit.body = letter.replacingOccurrences(of: "Zeile 2 mit einigen", with: "Zeile 2 mit wenigen").replacingOccurrences(of: "Zeile 39 mit einigen", with: "Zeile 39 mit sieben")
            let answer = "```draft\n\(source)\n```", notes = AnswerChanges(from: answer, to: MarkdownBlock.replaceDraft(0, with: edit.written, in: answer)!.text).notes.joined(separator: "; ")
            guard notes.contains("wenigen"), notes.contains("sieben"), !notes.contains("Zeile 20"), notes.count < 400 else { print("    \(notes.count): \(notes.prefix(300))"); return false }
        }
        return true
    }
    check("Changes: too many to list are counted, and the draft as it is now goes with them") {
        let words = (1...300).map { "wort\($0)" }, source = "Betreff: Viel\n\n" + words.joined(separator: " ")
        var edit = DraftEdit(block: 0, source: source)
        edit.body = words.enumerated().map { $0.offset % 10 == 5 ? "neu\($0.offset)" : $0.element }.joined(separator: " ")
        let answer = "```draft\n\(source)\n```", notes = AnswerChanges(from: answer, to: MarkdownBlock.replaceDraft(0, with: edit.written, in: answer)!.text).notes.joined(separator: "; ")
        // All of it is there: the first and the last correction, and everything between them.
        return notes.contains("more") && [5, 105, 295].allSatisfy { notes.contains("neu\($0)") } && notes.count < edit.body.count + 1_600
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
            && AnswerChanges(from: answer, to: answer).notes.isEmpty && much.notes.joined().count < 9_000 && much.notes.joined().contains("more")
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
        <svg viewbox="0 0 9 9" onload="alert(1)" onclick='x()'><style><![CDATA[@import url(http://x.test/a.css); .a > .b, rect:nth-child(2n+1){stroke:#123;stroke-width:.5px !important}
        /* } */ .b{fill:url(#g)} @media (max-width: 9px){.c{opacity:50%}} @font-face{src:url(x)} @keyframes in{from{opacity:0}to{opacity:1}} .d{color:RED}]]></style><script>x</script>
        <linearGradient id="g"><stop offset="0" stop-color="#fff"/></linearGradient><metadata><a/></metadata>
        <image width="9" xlink:href="http://x.test/c.png"/><image href='data:image/png;base64,AA=='/><use xlink:href="#g"/><use href="x.svg#g"/>
        <a href="https://example.org"><text class="b" font-family="Helvetica, 'Arial'" fill="url(#g)" style="cursor:url(x);font:12px &quot;A&quot;">on = 5 &lt; 6</text></a></svg>
        """
        guard let file = saved(source) else { return false }
        let kept = ["<svg xmlns=\"http://www.w3.org/2000/svg\"", "viewBox=\"0 0 9 9\"", ".a &gt; .b, rect:nth-child(2n+1){stroke:#123;stroke-width:.5px !important}", ".b{fill:url(#g)}",
                    "@media (max-width: 9px){.c{opacity:50%}}", "@keyframes in{from{opacity:0}to{opacity:1}}", ".d{color:RED}", "<linearGradient id=\"g\"><stop offset=\"0\" stop-color=\"#fff\"/>",
                    "xlink:href=\"data:image/png;base64,AA==\"", "<use xlink:href=\"#g\"/>", "font-family=\"Helvetica, &quot;Arial&quot;\"", "fill=\"url(#g)\"", "style=\"font:12px &quot;A&quot;\"", ">on = 5 &lt; 6</text>"]
        let gone = ["onload", "onclick", "@import", "script", "x.test", "x.svg", "example.org", "metadata", "font-face", "cursor"]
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

    check("Saved drawing: what it shows is all there, or it is not offered as a file") {
        func drawing(_ inner: String) -> String { "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 9 9'>\(inner)</svg>" }
        // Names with a dot or a colon, alternatives by language, geometry in a style sheet.
        let whole: [(String, [String])] = [
            ("<linearGradient id='a.b:c'/><rect id='x.y' width='9' height='9' fill='url(#a.b:c)' style='stroke:url(\"#a.b:c\")'/><use href='#x.y'/>", ["fill=\"url(#a.b:c)\"", "stroke:url(#a.b:c)", "\"#x.y\"", "id=\"a.b:c\""]),
            ("<style>#x\\.y,.a\\:b{fill:red}</style><rect id='x.y' width='9' height='9'/>", ["#x\\.y,.a\\:b{fill:red}"]),
            ("<switch><text systemLanguage='de'>Hallo</text><text>Hello</text></switch>", ["<switch>", "systemLanguage=\"de\"", "Hello"]),
            ("<style>circle{cx:4px;cy:4px;r:3px}rect{x:1px;y:1px;rx:2px;ry:2px;width:3px;height:3px}path{d:path(\"M0 0L9 9\")}</style><circle/><rect/><path/>",
             ["cx:4px;cy:4px;r:3px", "x:1px;y:1px;rx:2px;ry:2px;width:3px;height:3px", "d:path(&quot;M0 0L9 9&quot;)"]),
            // What nobody sees may go: a script, a handler, a link, notes of the drawing program, a pointer, a font from elsewhere.
            ("<script>x</script><metadata><a/></metadata><style>@import 'http://x.test/a.css';@charset 'utf-8';text{cursor:pointer;-webkit-tap-highlight-color:red}</style><a href='https://x.test'><text onclick='x()' data-a='1'>Text</text></a>", ["<text>Text</text>"]),
        ]
        for (inner, kept) in whole {
            guard let file = saved(drawing(inner)), kept.allSatisfy(file.contains), !file.contains("x.test") else { print("    lost: \(inner)\n    \(saved(drawing(inner)) ?? "–")"); return false }
        }
        for inner in ["<rect width='9' height='9'><animate attributeName='x' to='9' dur='1s'/></rect>", "<circle r='3'><animateTransform attributeName='transform' type='rotate' to='90' dur='1s'/></circle>",
                      "<circle r='3'><animateMotion path='M0 0L9 9' dur='1s'/></circle>", "<rect><set attributeName='fill' to='red'/></rect>", "<rect fill='url(http://x.test/a) red'/>",
                      "<rect style='fill:paint(x)'/>", "<style>@font-face{font-family:f;src:url(data:font/woff2;base64,AA==)}</style><text>Text</text>", "<style>@layer a{rect{fill:red}}</style><rect/>",
                      "<style>g{rect{fill:red}}</style><g><rect/></g>", "<style>rect{offset-path:path('M0 0L9 9')}</style><rect/>", "<rect id='a b' fill='url(\"#a b\")'/>", "<use href='#a(b'/>",
                      "<image href='data:image/svg+xml;base64,AA=='/>", "<style>rect{fill:url('//x.test/b')}</style><rect/>", "<style>rect{background:u\\72l(x)}</style><rect/>", "<rect stroke='url(http://x.test/d)'/>"] where saved(drawing(inner)) != nil {
            print("    silently less: \(inner)\n    \(saved(drawing(inner))!)")
            return false
        }
        return true
    }
    check("Saved drawing: words and shapes that Pippa shows are in the file, or it is not offered") {
        func drawing(_ inner: String) -> String { "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 100 100'>\(inner)</svg>" }
        let less = ["<text x='5' y='20'>Total <b>1200</b></text>", "<rect width='9' height='9'/><p>Legend: red is rent</p>", "<rect width='9' height='9'/><div>Legend</div>", "<g xmlns='http://example.org/'><rect width='9' height='9'/></g>",
                    "<text xmlns='http://example.org/'>Rent</text>", "<text>Rent <tspan xmlns='http://www.w3.org/1999/xhtml'>1200</tspan></text>", "<text>Rent <x:b xmlns:x='http://example.org/'>1200</x:b></text>",
                    "<img src='data:image/png;base64,AAAA'/>", "<rect width='9' height='9'/><table><tr><td>Rent</td></tr></table>", "<text>Rent</text><span>!</span>", "<h1>Rent</h1>", "<text>a<br/>b</text>",
                    "<text>Rent<unknown>1200</unknown></text>", "<circle xmlns='' r='9'/>", "<metadata/><text><metadata>Rent</metadata></text><section>Rent</section>"]
        for inner in less { if let file = saved(drawing(inner)) { print("    silently less: \(inner)\n    \(file)"); return false } }
        let whole = ["<text>Total <tspan font-weight='bold'>1200</tspan></text>", "<metadata><rdf:RDF xmlns:rdf='http://www.w3.org/1999/02/22-rdf-syntax-ns#'><rdf:li>Notes</rdf:li></rdf:RDF></metadata><text>A &amp; B &#8364; &#x20AC;</text>",
                     "<sodipodi:namedview xmlns:sodipodi='http://sodipodi.sourceforge.net/DTD/sodipodi-0.dtd' id='base'/><title>Plan</title><desc>Our plan</desc><rect width='9' height='9'/>",
                     "<!-- <p>Notes</p> --><text><![CDATA[5 < 6]]></text>", "<script>x</script><g><text>a > b</text></g>"]
        for inner in whole where saved(drawing(inner)) == nil { print("    refused: \(inner)"); return false }
        return true
    }
    check("Saved drawing: one that nests too deep is refused before it can use up the stack") {
        func nested(_ depth: Int) -> String { "<svg>" + String(repeating: "<g>", count: depth) + String(repeating: "</g>", count: depth) + "</svg>" }
        return saved(nested(150)) != nil && saved(nested(230)) == nil && saved(nested(100_000)) == nil
    }

    check("Artifact page: large in the panel, with the same shut policy and the same renamed tags") {
        let hostile = Artifact(kind: .svg, source: "<svg><script>x</script></svg><link rel=stylesheet href='http://x.test'><iframe src='http://x.test'></iframe>", complete: true)
        let small = ArtifactPage.html(hostile), large = ArtifactPage.html(hostile, large: true)
        let policy = "content=\"default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; form-action 'none'; base-uri 'none'\""
        // Any way a browser reads a tag's name, no tree of its own opens.
        let trees = ["<template shadowrootmode=open>", "<TEMPLATE\nshadowrootmode='closed'>", "<template/shadowrootmode=open>", "<template>", "</template>", "<Template\tshadowrootmode=open", "<<template>", "<template\u{0C}x>"]
        guard trees.allSatisfy({ ArtifactPage.html(Artifact(kind: .html, source: $0 + "<a href='x'>x</a>", complete: true)).range(of: #"</?template"#, options: [.regularExpression, .caseInsensitive]) == nil }) else { return false }
        return [small, large].allSatisfy { $0.contains(policy) && !$0.contains("<script") && !$0.contains("<link") && !$0.contains("<iframe") } && small != large
    }
}

/// The same numbers on every run.
private struct Dice {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
