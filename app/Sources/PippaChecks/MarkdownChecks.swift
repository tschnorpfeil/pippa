import Foundation
import PippaCore

/// The answer's Markdown blocks: what a full parse finds, that parsing while the answer streams in finds the same at
/// every step, and that streaming reads each character about once instead of the whole text on every new word.
func runMarkdownChecks() {
    let fixtures = [
        """
        ## Überblick
        Dein aktueller Stand ist **ETF-Portfolio.md**,
        zuletzt geändert am 1. November.

        - **MSCI World:** 62 %
          - davon Sparplan 400 €
            der Rest einmalig
        - **Anleihen:** 20 %
        1. Erst prüfen
        2. Dann überweisen

        > Einwände gehen innerhalb von vier Wochen.

        ```swift
        let total = 184.37

        print(total)
        ```

        | Jahr | Ergebnis |
        |---|---:|
        | 2024 | 90,55 € |
        | 2025 | 184,37 € |

        ---
        # Ende
        Nach der Tabelle.
        """,
        """
        | kein | Kopf |
        Text gleich danach
        ### Drei
        * Stern
        + Plus
        • Punkt
        10) Zehn
        ***
        ```
        offen bis zum Schluss
        | keine | Tabelle |
        """,
        "Eine Zeile ohne Umbruch, die einfach weitergeht und weitergeht.",
        "Hier:\n```chart\n{\"type\":\"bar\"}\n```\nDazu\n```svg\n<svg>\n\n</svg>\n```\n```HTML\n<p>offen</p>",
        "\n\n# A\n\n\n- a\n\n- b\n|a|\n|-|\n|1|\n\n___",
    ]

    check("Markdown: a full parse finds every kind of block") {
        let blocks = MarkdownBlock.parse(fixtures[0])
        let expected: [MarkdownBlock] = [
            .heading(2, "Überblick"),
            .paragraph("Dein aktueller Stand ist **ETF-Portfolio.md**,\nzuletzt geändert am 1. November."),
            .list([.init(text: "**MSCI World:** 62 %", indent: 0),
                   .init(text: "davon Sparplan 400 € der Rest einmalig", indent: 1),
                   .init(text: "**Anleihen:** 20 %", indent: 0)], ordered: false),
            .list([.init(text: "Erst prüfen", indent: 0, number: 1), .init(text: "Dann überweisen", indent: 0, number: 2)], ordered: true),
            .quote("Einwände gehen innerhalb von vier Wochen."),
            .code("let total = 184.37\n\nprint(total)"),
            .table(["Jahr", "Ergebnis"], [["2024", "90,55 €"], ["2025", "184,37 €"]]),
            .rule,
            .heading(1, "Ende"),
            .paragraph("Nach der Tabelle."),
        ]
        if blocks != expected { print("  got: \(blocks)") }
        return blocks == expected
    }

    check("Markdown: lines that only look like blocks stay text, an open code fence holds the rest") {
        let blocks = MarkdownBlock.parse(fixtures[1])
        let expected: [MarkdownBlock] = [
            .paragraph("| kein | Kopf |\nText gleich danach"),
            .heading(3, "Drei"),
            .list([.init(text: "Stern", indent: 0), .init(text: "Plus", indent: 0), .init(text: "Punkt", indent: 0)], ordered: false),
            .list([.init(text: "Zehn", indent: 0, number: 10)], ordered: true),
            .rule,
            .code("offen bis zum Schluss\n| keine | Tabelle |"),
        ]
        if blocks != expected { print("  got: \(blocks)") }
        return blocks == expected
    }

    check("Markdown: fences marked chart, svg and html are pictures, complete once closed; other code stays code") {
        let blocks = MarkdownBlock.parse(fixtures[3] + "\n```\n```svgo\nx\n```\n```json\n{}\n```")
        return blocks == [
            .paragraph("Hier:"), .artifact(Artifact(kind: .chart, source: #"{"type":"bar"}"#, complete: true)),
            .paragraph("Dazu"), .artifact(Artifact(kind: .svg, source: "<svg>\n\n</svg>", complete: true)),
            .artifact(Artifact(kind: .html, source: "<p>offen</p>", complete: true)), .code("x"), .code("{}"),
        ] && MarkdownBlock.parse(fixtures[3]).last == .artifact(Artifact(kind: .html, source: "<p>offen</p>", complete: false))
    }

    check("Chart: labels as text or numbers, gaps, and `values` without series") {
        let chart = ChartSpec(json: #"{"type":"Line","unit":"€","labels":[2024,"2025",1.5],"values":[1,null,-3.5]}"#)
        return chart?.labels == ["2024", "2025", "1.5"] && chart?.series == [.init(name: "", values: [1, nil, -3.5])]
            && chart?.unit == "€" && chart?.decimals == 2 && chart?.drawing == .line
    }

    check("Chart: refuses what does not add up") {
        [#"{"type":"bar","labels":["A","B"],"values":[1]}"#, #"{"type":"bar","labels":[],"values":[]}"#,
         #"{"type":"radar","labels":["A"],"values":[1]}"#, #"{"type":"bar","labels":["A"],"values":[null]}"#,
         #"{"type":"bar","labels":["A"]}"#, #"{"type":"bar","labels":["A"],"values":["1"]}"#, "{"].allSatisfy { ChartSpec(json: $0) == nil }
    }

    check("Chart: slices only for a few shares of a whole, a table for what no picture can show") {
        func drawing(_ type: String, _ values: [Double], rows: Int = 1) -> ChartSpec.Kind? {
            let row = #"{"values":\#(values)}"#
            return ChartSpec(json: #"{"type":"\#(type)","labels":\#(Array(values.indices)),"series":[\#(Array(repeating: row, count: rows).joined(separator: ","))]}"#)?.drawing
        }
        let many = Array(repeating: 1.0, count: 41)
        return drawing("pie", [1, 2]) == .pie && drawing("pie", [1, -2]) == .bar && drawing("pie", [0, 0]) == .bar
            && drawing("pie", Array(many.prefix(7))) == .bar && drawing("pie", [1], rows: 2) == .bar && drawing("bar", many) == nil
            && drawing("line", many) == .line && drawing("line", [1]) == .bar && drawing("line", [1, 2], rows: 9) == nil
    }

    check("Chart: as many decimals as the numbers need, two or none for money") {
        func decimals(_ values: String, _ unit: String = "") -> Int? {
            ChartSpec(json: #"{"type":"line","unit":"\#(unit)","labels":[1,2],"values":[\#(values)]}"#)?.decimals
        }
        return decimals("1,2") == 0 && decimals("1.5,2") == 1 && decimals("1.5,2", "€") == 2 && decimals("1.234,2") == 2
            && decimals("0.001,0.004") == 3 && decimals("0,0") == 0 && decimals("0.25,0.5") == 2
    }

    check("Draft: recipient and subject from the top, the rest is the text; the mail link carries all of it") {
        let mail = DraftText("An: Anna Weber <anna@example.org>\n**Betreff:** Übergabe & Schlüssel\n\nHallo Anna,\n\npasst 10:00?\n")
        let letter = DraftText("Muster GmbH\nWeg 1\n\nBetreff: Kündigung\n\nHiermit")
        let odd = DraftText("To: x@example.org?bcc=y@example.org\n\na")
        return mail.recipient == "Anna Weber" && mail.address == "anna@example.org" && mail.subject == "Übergabe & Schlüssel"
            && mail.body == "Hallo Anna,\n\npasst 10:00?"
            && mail.mailURL?.absoluteString == "mailto:anna@example.org?subject=%C3%9Cbergabe%20%26%20Schl%C3%BCssel&body=Hallo%20Anna%2C%0D%0A%0D%0Apasst%2010%3A00%3F"
            && letter.recipient == nil && letter.body.hasPrefix("Muster GmbH") && letter.body.hasSuffix("Hiermit")
            && odd.address == nil && DraftText("To: x@example.org?attach=a").address == nil
            && DraftText("To: Anna <anna@example.org>, Bob <bob@example.org>").address == nil
            && DraftText("To: Anna <anna@example.org> <evil@example.net>").address == nil
            && DraftText("An: Anna <anna@example.org>\r\nBetreff: B\r\n\r\nAn: Alle\r\nText") == DraftText("An: Anna <anna@example.org>\nBetreff: B\n\nAn: Alle\nText")
            && DraftText("An: Anna\n\nAn: Alle\nText").body == "An: Alle\nText"
            && DraftText("").body.isEmpty
            && MarkdownBlock.parse("```draft\nHallo") == [.artifact(Artifact(kind: .draft, source: "Hallo", complete: false))]
    }

    check("Artifact page: a policy without network or scripts, loading tags inert, text and drawing untouched") {
        let page = ArtifactPage.html(Artifact(kind: .html, source: "<LINK rel=preconnect><Script>x</script><meta/><p>a < b, linked</p><linearGradient id='g'/>", complete: true))
        let named = ArtifactPage.file(svg: Artifact(kind: .svg, source: "<svg viewBox='0 0 1 1'/>", complete: true))
        return page.contains("default-src 'none'") && page.contains("<x-LINK rel=preconnect><x-Script>x</x-script><x-meta/><p>a < b, linked</p><linearGradient id='g'/>")
            && named == #"<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="0 0 1 1"/>"#
    }

    check("Markdown: every prefix in 37-character steps parses the same while streaming as in one go") {
        var mismatches: [String] = []
        for fixture in fixtures {
            var stream = MarkdownStream()
            let characters = Array(fixture)
            var length = 0
            while true {
                let prefix = String(characters[..<length])
                stream.update(prefix)
                if stream.blocks != MarkdownBlock.parse(prefix) { mismatches.append(prefix) }
                if length == characters.count { break }
                length = min(characters.count, length + 37)
            }
            if stream.restarts != 0 { mismatches.append("restarted: \(fixture.prefix(20))") }
        }
        // Every single step as well, so a block boundary falling inside a step can't hide a difference.
        for fixture in fixtures {
            var stream = MarkdownStream()
            var prefix = ""
            for character in fixture {
                prefix.append(character)
                stream.update(prefix)
                if stream.blocks != MarkdownBlock.parse(prefix) { mismatches.append(prefix); break }
            }
        }
        for mismatch in mismatches.prefix(3) { print("  differs after: \(mismatch.suffix(60).debugDescription)") }
        return mismatches.isEmpty
    }

    check("Markdown: a text that does not continue the last one starts over") {
        var stream = MarkdownStream()
        stream.update("# Eins\n\nAlt")
        stream.update("Neu\n\n- a")
        return stream.restarts == 1 && stream.blocks == MarkdownBlock.parse("Neu\n\n- a")
    }

    check("Markdown: streaming 30,000 characters reads at most three times the text") {
        var text = ""
        var round = 0
        while text.utf8.count < 30_000 {
            round += 1
            text += fixtures[0] + "\n\n"
            text += "Absatz \(round): " + String(repeating: "Ein längerer Satz über Nebenkosten, Fristen und Termine. ", count: 1 + round % 9) + "\n\n"
            text += "| Monat | Betrag |\n|---|---|\n" + (1...6).map { "| \($0) | \($0 * 37),00 € |\n" }.joined() + "\n"
        }
        var stream = MarkdownStream()
        let characters = Array(text)
        var prefix = ""
        var start = 0
        var updates = 0
        while start < characters.count {
            prefix += String(characters[start..<min(characters.count, start + 40)])
            start += 40
            stream.update(prefix)
            updates += 1
        }
        let length = text.utf8.count
        let ratio = Double(stream.scanned) / Double(length)
        let reparse = updates * length / 2
        print("  \(length) bytes in \(updates) updates: read \(stream.scanned) (\(String(format: "%.2f", ratio))×); parsing everything per update: ~\(reparse)")
        return stream.restarts == 0 && stream.scanned <= 3 * length && stream.blocks == MarkdownBlock.parse(text)
    }
}
