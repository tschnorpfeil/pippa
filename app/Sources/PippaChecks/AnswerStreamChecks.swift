import AppKit
import Foundation
import PippaCore

/// How an answer appears while it comes in: evenly, never far behind, and nothing on screen is ever taken back.
func runAnswerStreamChecks() {
    /// What a reader sees: every character with its look. Two states compare as text on screen, not as Markdown.
    struct Glyph: Equatable { var character: Character; var look: String }
    func glyphs(_ blocks: [MarkdownBlock]) -> [Glyph] {
        func inline(_ text: String, _ kind: String) -> [Glyph] {
            let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
            guard let styled = try? AttributedString(markdown: text, options: options) else { return [] }
            return styled.runs.flatMap { run in
                let intent = run.inlinePresentationIntent ?? []
                let look = kind + (intent.contains(.stronglyEmphasized) ? " bold" : "") + (intent.contains(.emphasized) ? " italic" : "")
                    + (intent.contains(.code) ? " code" : "") + (run.link != nil ? " link" : "")
                return styled[run.range].characters.map { Glyph(character: $0, look: look) }
            }
        }
        var seen: [Glyph] = []
        for (index, block) in blocks.enumerated() {
            let kind: [Glyph] = switch block {
            case .paragraph(let text): inline(text, "text")
            case .heading(let level, let text): inline(text, "h\(level)")
            case .quote(let text): inline(text, "quote")
            case .list(let items, let ordered): items.flatMap { [Glyph(character: "•", look: "mark\($0.indent)\(ordered)")] + inline($0.text, "item") }
            case .table(let header, let rows): header.flatMap { inline($0, "head") + [Glyph(character: "|", look: "")] }
                + rows.flatMap { $0.flatMap { inline($0, "cell") + [Glyph(character: "|", look: "")] } }
            case .code(let text): text.map { Glyph(character: $0, look: "code") }
            case .artifact(let artifact): [Glyph(character: "▣", look: artifact.kind.rawValue)]
            case .rule: [Glyph(character: "―", look: "rule")]
            }
            seen += (index == 0 ? [] : [Glyph(character: "\n", look: "")]) + kind
        }
        return seen
    }
    /// The first state is still there in the second; blanks and an open cell's edge at the end do not count.
    func keeps(_ before: [Glyph], _ after: [Glyph]) -> Bool {
        var end = before.count
        while end > 0, before[end - 1].character.isWhitespace || before[end - 1].character == "|" { end -= 1 }
        return after.count >= end && before[..<end].elementsEqual(after[..<end])
    }

    let answers = [
        """
        ## Überblick

        Die **Hausverwaltung Berger** nennt *184,37 €*, siehe die [Seite der Zentrale](https://www.example.org/a_(b)/c) und `Brief.pdf`. Danach \
        kommt **noch fett** mit 5*3 und 2 * 3, [1] und [Ihr Name] in Klammern, dazu ***sehr wichtig*** und __auch fett__.

        - **Heizung:** 812,40 €
          - davon `Grundkosten`
        - Wasser: 12 % mehr
        1. Prüfen
        12. Überweisen, bis zum 15. November

        > Einwände **innerhalb** von vier Wochen.

        | Jahr | **Ergebnis** | Seite |
        |---|---:|---|
        | 2024 | 90,55 € | [Seite 2](https://example.org/2) |
        | 2025 | **184,37 €** | – |

        ```swift
        let total = 184.37 // **kein** [Link](x)

        | auch | keine Tabelle |
        ```

        ---
        Zum Schluss: -5 °C, #Hashtag und 2026 ist ein Jahr.
        """,
        "```chart\n{\"type\":\"bar\",\"labels\":[\"A\"],\"values\":[1]}\n```\nDazu **zwei Sätze**. Und einer.\n\n```\nnur Text\n```",
        "Ein Satz ohne alles, dann `code mit **Sternen**` und **fett mit `code` darin** am Ende.\nZweite Zeile\\* mit [Link](https://a.example) direkt am Schluss",
        // Four marks hold a text that has three of its own.
        "So:\n\n````markdown\nVorher **roh**\n```swift\nlet a = 1 // **x**\n```\n``` und noch eins\n````\n\nDanach **fett** und [Link](https://a.example) in *einem* Satz.",
        "````draft Liebe Frau Kim,\n```\nls\n````\nIst **das** so recht?",
    ]
    struct Dice { var state: UInt64; mutating func roll(_ range: ClosedRange<Int>) -> Int { state = state &* 6364136223846793005 &+ 1442695040888963407; return range.lowerBound + Int(state >> 33) % range.count } }

    check("Answer stream: nothing on screen is taken back or changes its look, however the text arrives") {
        var problems: [String] = []
        for (number, answer) in answers.enumerated() {
            for (least, most, gap) in [(1, 1, 0.012), (1, 9, 0.03), (3, 60, 0.05), (200, 400, 0.4)] {
                for seed in 1...4 {
                    var reveal = AnswerReveal(), dice = Dice(state: UInt64(seed * 7919 + number)), now = 0.0, sent = "", rest = Substring(answer), next = 0.0
                    var before: [Glyph] = []
                    while reveal.shown < answer.utf8.count, now < 200 {
                        while now >= next, !rest.isEmpty {
                            let piece = rest.prefix(dice.roll(least...most))
                            sent += piece; rest = rest.dropFirst(piece.count); next += gap
                        }
                        if rest.isEmpty, now > next + 1 { _ = reveal.finish(sent) } else { _ = reveal.update(sent, at: now) }
                        let after = glyphs(reveal.blocks)
                        if !keeps(before, after) {
                            let same = zip(before, after).prefix { $0 == $1 }.count
                            problems.append("\(number) pieces \(least)-\(most): “\(String(before.suffix(from: max(0, same - 12)).map(\.character)))” became “\(String(after.suffix(from: min(after.count, max(0, same - 12))).prefix(40).map(\.character)))” \(before.indices.contains(same) ? before[same].look : "") → \(after.indices.contains(same) ? after[same].look : "")")
                        }
                        before = after
                        now += AnswerPace.step
                    }
                    if reveal.blocks != MarkdownBlock.parse(answer) { problems.append("\(number): the end differs from the whole text") }
                    if reveal.restarts != 0 { problems.append("\(number): started over") }
                }
            }
        }
        for problem in Set(problems).sorted().prefix(6) { print("  \(problem)") }
        return problems.isEmpty
    }

    check("Answer stream: never more than 250 ms behind, one word at a time or 400 characters at once") {
        var worst = 0.0
        for (size, gap) in [(6, 0.03), (400, 0.45), (1, 0.1), (3000, 1.0)] {
            var reveal = AnswerReveal(), now = 0.0, sent = "", rest = Substring(answers[0] + "\n\n" + answers[2]), next = 0.0
            var waiting: [(end: Int, at: Double)] = []
            while !(rest.isEmpty && waiting.isEmpty), now < 300 {
                while now >= next, !rest.isEmpty {
                    let piece = rest.prefix(size)
                    sent += piece; rest = rest.dropFirst(size); waiting.append((sent.utf8.count, now)); next += gap
                }
                _ = reveal.update(sent, at: now)
                while let first = waiting.first, first.end <= reveal.accounted {
                    if now - first.at > 0.25 { print("  \(size) at \(gap): \(Int((now - first.at) * 1000)) ms before “\(sent.utf8.prefix(first.end).suffix(30).map { String(UnicodeScalar($0)) }.joined())”") }
                    worst = max(worst, now - first.at); waiting.removeFirst()
                }
                // Signs at the very end wait for what follows them.
                if rest.isEmpty, now > next + 2 { break }
                worst = max(worst, waiting.first.map { reveal.accounted < sent.utf8.count && $0.end - reveal.accounted > 3 ? now - $0.at : 0 } ?? 0)
                now += AnswerPace.step
            }
        }
        print("  worst: \(Int(worst * 1000)) ms")
        return worst <= 0.25
    }

    check("Answer stream: a burst of 400 characters flows in, it does not jump") {
        var pace = AnswerPace(), steps: [Int] = [], before = 0
        pace.arrived(400, at: 0)
        for tick in 0...8 {
            let wanted = pace.advance(to: Double(tick) * AnswerPace.step).wanted
            steps.append(wanted - before); before = wanted
        }
        // One word every 30 ms: every step brings some of it, none brings a heap.
        var words = AnswerPace(), flow: [Int] = [], at = 0
        for tick in 0..<120 {
            let now = Double(tick) / 30
            if Double(at / 6) * 0.03 <= now { while Double(at / 6) * 0.03 <= now { at += 6 }; words.arrived(at, at: now) }
            let wanted = words.advance(to: now).wanted
            flow.append(wanted - (flow.reduce(0, +)))
        }
        let steady = flow.dropFirst(10)
        print("  burst: \(steps) · words: \(steady.min() ?? 0)–\(steady.max() ?? 0) per step")
        return before == 400 && (steps.max() ?? 400) <= 80 && (steady.min() ?? 0) >= 4 && (steady.max() ?? 99) <= 10
    }

    check("Answer stream: open bold, links, code and a table's head look finished while they are typed") {
        func shows(_ typed: String, _ expected: [MarkdownBlock]) -> Bool {
            var reveal = AnswerReveal()
            // Long enough for every wait to be over, never ended.
            for tick in 0...20 { _ = reveal.update(typed, at: Double(tick) / 30) }
            if reveal.blocks != expected { print("  \(typed.debugDescription): \(reveal.blocks)") }
            return reveal.blocks == expected
        }
        return shows("Das ist **sehr wich", [.paragraph("Das ist **sehr wich**")])
            && shows("Das ist **sehr wichtig*", [.paragraph("Das ist **sehr wichtig**")])
            && shows("Siehe [die Seite](https://exam", [.paragraph("Siehe [die Seite](pending:link)")])
            && shows("Siehe [die Seite", [.paragraph("Siehe [die Seite](pending:link)")])
            && shows("Siehe [1]", [.paragraph("Siehe")]) && shows("Siehe [1],", [.paragraph("Siehe [1],")])
            && shows("Datei `Brief", [.paragraph("Datei `Brief`")])
            && shows("Text\n- ", [.paragraph("Text")]) && shows("Text\n12.", [.paragraph("Text")])
            && shows("Text\n\n``", [.paragraph("Text")]) && shows("```swi", [])
            && shows("| Jahr | Betrag", [.table(["Jahr", "Betrag"], [])]) && shows("| Jahr | Betrag |\n|--", [.table(["Jahr", "Betrag"], [])])
            && shows("| Jahr | Betrag |\n|---|---|\n| 2025 | **18", [.table(["Jahr", "Betrag"], [["2025", "**18**"]])])
            && shows("5*3 und 2 * 3", [.paragraph("5*3 und 2 * 3")])
    }

    check("Answer stream: ended, stopped or out of sight, all of it is there at once") {
        var reveal = AnswerReveal()
        _ = reveal.update(answers[0], at: 0)
        let early = reveal.shown < answers[0].utf8.count
        let hidden = reveal.finish(answers[0], ended: false) && reveal.shown == answers[0].utf8.count && !reveal.finished
        _ = reveal.update(answers[0] + " Und weiter", at: 1)
        let goesOn = reveal.shown >= answers[0].utf8.count && reveal.restarts == 0
        let ended = reveal.finish(answers[0] + " Und weiter") && reveal.blocks == MarkdownBlock.parse(answers[0] + " Und weiter")
        // Ask Again: another text in the same place.
        _ = reveal.finish("Neu")
        return early && hidden && goesOn && ended && reveal.restarts == 1 && reveal.blocks == [.paragraph("Neu")]
    }

    check("Reading place: the end is followed until the reader moves up, and again once they are back there") {
        func at(_ top: Double, content: Double = 3000, height: Double = 700, width: Double = 900) -> ReadingPlace.Geometry {
            .init(content: content, top: top, height: height, width: width)
        }
        var place = ReadingPlace(), right = place.follows
        // More text, a smaller window and the bounce at the end are not the reader's.
        place.moved(from: at(2300), to: at(2300, content: 3400)); right = right && place.follows
        place.moved(from: at(2300), to: at(2100, height: 900)); right = right && place.follows
        place.moved(from: at(2310), to: at(2300)); right = right && place.follows
        // Up, by however little; then more text and a little down again leave it where it is.
        place.moved(from: at(2300), to: at(2296)); right = right && !place.follows
        place.moved(from: at(2296), to: at(2296, content: 3400)); right = right && !place.follows
        place.moved(from: at(1000), to: at(1400)); right = right && !place.follows
        place.moved(from: at(1400), to: at(2290)); right = right && place.follows
        place.moved(from: at(2290), to: at(2000)); right = right && !place.follows
        place.toEnd()
        return right && place.follows
    }

    let export = """
    ## Kosten **2025**

    Mehr dazu auf der [Seite der Stadt](https://www.example.org/kosten?x=1) oder https://www.example.org/a/b.

    - **Heizung:** 812,40 €
      - davon Grundkosten
    - Wasser 💧

    3. Belege einsehen
    4. Überweisen

    | Jahr | Betrag |
    |---|---:|
    | 2024 | 90,55 € |
    | 2025 | 184,37 € |

    ```
    a = 1
    ```

    ```chart
    {"type":"bar","title":"Verlauf","unit":"€","labels":["2024","2025"],"series":[{"name":"Nachzahlung","values":[90.55,184.37]}]}
    ```

    ```draft
    An: Anna <anna@example.org>
    Betreff: Belege

    Hallo Anna,

    kann ich die Belege sehen?
    ```

    ---
    """
    check("Answer copied as plain text: no Markdown signs, tables with tabs, a chart as its numbers, a draft as its text") {
        let plain = AnswerExport.plain(export), lines = plain.components(separatedBy: "\n")
        let has = ["Kosten 2025", "Mehr dazu auf der Seite der Stadt oder https://www.example.org/a/b.", "• Heizung: 812,40 €", "  • davon Grundkosten", "3. Belege einsehen", "4. Überweisen",
                   "Jahr\tBetrag", "2025\t184,37 €", "a = 1", "Verlauf", "\tNachzahlung", "Anna (anna@example.org)", "Belege", "kann ich die Belege sehen?"]
        let missing = has.filter { !lines.contains($0) }
        if !missing.isEmpty { print("  missing \(missing) in:\n\(plain)") }
        return missing.isEmpty && !plain.contains("**") && !plain.contains("|") && !plain.contains("```") && !plain.contains("\"type\"") && lines.contains { $0.hasPrefix("2025\t184") && $0.contains("€") }
            && AnswerExport.plain(" ").isEmpty
    }

    check("Answer copied with formatting: bold words, links and a real table") {
        guard let data = AnswerExport.rtf(export), let text = NSAttributedString(rtf: data, documentAttributes: nil) else { return false }
        let words = text.string as NSString
        let link = text.attribute(.link, at: words.range(of: "Seite der Stadt").location, effectiveRange: nil)
        let cell = text.attribute(.paragraphStyle, at: words.range(of: "184,37").location, effectiveRange: nil) as? NSParagraphStyle
        if !"\(link ?? "")".contains("example.org") || !(cell?.textBlocks.first is NSTextTableBlock) { print("  link \(link ?? "-"), cell \(cell?.textBlocks.description ?? "-"), \(text.string.debugDescription)") }
        return "\(link ?? "")".contains("example.org") && cell?.textBlocks.first is NSTextTableBlock && !text.string.contains("**") && !text.string.contains("\"type\"") && AnswerExport.rtf("\n") == nil
    }

    check("Answer read aloud: words in order, a table row by row, code and pictures named, addresses short, no emoji") {
        let parts = AnswerExport.spoken(export, language: "de")
        let expected = ["Kosten 2025", "Mehr dazu auf der Seite der Stadt oder example.org", "Heizung: 812,40 €", "davon Grundkosten", "Wasser", "3. Belege einsehen", "4. Überweisen",
                        "2024: Betrag 90,55 €.", "2025: Betrag 184,37 €.", "Ein Stück Code.", "Verlauf", "Ein Diagramm.", "Hallo Anna,", "kann ich die Belege sehen?"]
        if parts != expected { print("  \(parts)") }
        let long = "| A | B |\n|---|---|\n" + (1...30).map { "| \($0) | x |" }.joined(separator: "\n")
        let rows = AnswerExport.spoken(long, language: "en"), french = AnswerExport.spoken("Bonjour.\n\n```\na = 1\n```", language: "fr")
        return parts == expected && rows.count == 13 && rows.last == "… and 18 more" && french == ["Bonjour."] && AnswerExport.spoken("---", language: "en").isEmpty
    }
}

/// An edited question: Pi's session goes back to before it, and forward again when nothing came of the new one.
func runSessionRewindChecks() {
    let folder = root.appendingPathComponent("rewind-" + UUID().uuidString)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let start = Date(timeIntervalSince1970: 1_790_000_000)
    let stamp = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    func entry(_ role: String, _ text: String, _ seconds: Double) -> String {
        let content = role == "user" ? "\"\(text)\"" : "[{\"type\":\"text\",\"text\":\"\(text)\"}]"
        return #"{"type":"message","id":"\#(Int(seconds * 10))","parentId":null,"timestamp":"\#(start.addingTimeInterval(seconds).formatted(stamp))","message":{"role":"\#(role)","content":\#(content)}}"#
    }
    func file(_ id: String, _ lines: [String]) -> (URL, Data) {
        let url = folder.appendingPathComponent("2026-09-21T00-00-00-000Z_\(id).jsonl")
        let data = Data((["{\"type\":\"session\",\"version\":3,\"id\":\"\(id)\",\"cwd\":\"/\"}"] + lines).map { $0 + "\n" }.joined().utf8)
        try? data.write(to: url)
        return (url, data)
    }
    let turns = [entry("user", "Erste Frage", 0), entry("assistant", "Erste Antwort", 5), #"{"type":"model_change","id":"m","parentId":"50","timestamp":"2026-09-21T00:00:00.000Z"}"#,
                 entry("user", "Zweite Frage", 60), entry("assistant", "Zweite Antwort", 65), entry("user", "Dritte Frage", 120), entry("assistant", "Dritte Antwort", 125)]
    let (own, whole) = file("c1", turns), (scoped, other) = file("c1_online", [entry("user", "Dritte Frage", 121), entry("assistant", "Online", 126)])
    let (early, untouched) = file("c1_early", [entry("user", "Ganz früh", -100), entry("assistant", "Ja", -90)]), (foreign, theirs) = file("c10", turns)
    func text(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
    func data(_ url: URL) -> Data? { try? Data(contentsOf: url) }

    let cuts = PiSessionFiles.rewind(conversation: "c1", in: folder, to: start.addingTimeInterval(59.9), text: "Zweite Frage")
    check("Edited question: Pi's sessions of this conversation end before it, whole lines, and no other session changes") {
        cuts.count == 2 && text(own).hasSuffix("}\n") && text(own).contains("Erste Antwort") && text(own).contains("model_change") && !text(own).contains("Zweite") && !text(own).contains("Dritte")
            && data(scoped) == nil && data(early) == untouched && data(foreign) == theirs
    }
    if let handle = try? FileHandle(forWritingTo: own) { _ = try? handle.seekToEnd(); try? handle.write(contentsOf: Data("{\"type\":\"message\"}\n".utf8)); try? handle.close() }
    PiSessionFiles.restore(cuts)
    check("Edited question: when nothing came of it, each session is byte for byte what it was") { data(own) == whole && data(scoped) == other }

    // A follow-up is dated a moment after Pi wrote it down; the question right before it stays.
    let (steered, _) = file("c2", [entry("user", "Frage", 0), entry("assistant", "Moment", 0.5), entry("user", "Und kürzer bitte", 1), entry("assistant", "Gern", 3)])
    _ = PiSessionFiles.rewind(conversation: "c2", in: folder, to: start.addingTimeInterval(1.2), text: "Und kürzer bitte")
    check("Edited follow-up: found by its words when Pi was a moment earlier") { text(steered).contains("Moment") && !text(steered).contains("kürzer") && !text(steered).contains("Gern") }
    let (later, kept) = file("c3", [entry("user", "Frage", 0), entry("assistant", "Antwort", 5)])
    let none = PiSessionFiles.rewind(conversation: "c3", in: folder, to: start.addingTimeInterval(500), text: "Frage")
    check("Edited question: one Pi never saw leaves its session alone") { none.isEmpty && data(later) == kept }
}
