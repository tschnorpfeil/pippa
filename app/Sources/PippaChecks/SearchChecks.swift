import Foundation
import PippaCore

/// ⌘K and the sidebar's search: umlauts in every spelling, one typo, ranking, passages, and the time per key with 2,000
/// conversations of realistic length.
func runSearchChecks() async {
    func found(_ query: String, in texts: [String]) async -> [Int] {
        let search = ConversationSearch()
        await search.update(texts.enumerated().map { SearchableConversation(id: "\($0.offset)", title: "", updated: .distantPast, messages: [$0.element]) })
        return await search.hits(for: SearchQuery(query), limit: 50).hits.compactMap { Int($0.id) }.sorted()
    }
    await checkAsync("Search: ü, ue and u find each other in every direction, and so do ß and ss") {
        let texts = ["Die Überweisung ist da", "Die Ueberweisung ist da", "Die Uberweisung ist da", "Die U\u{308}berweisung ist da", "Etwas anderes"]
        for query in ["Überweisung", "ueberweisung", "uberweis", "ÜBERW", "U\u{308}berweisung"] {
            guard await found(query, in: texts) == [0, 1, 2, 3] else { print("   ", query); return false }
        }
        let streets = await found("strasse", in: ["Hauptstraße 5", "Hauptstrasse 5", "Hauptgasse"])
        let coffee = await found("cafe", in: ["Café am Eck", "Tee"])
        return streets == [0, 1] && coffee == [0]
    }
    await checkAsync("Search: every beginning of a word finds it, also where ue is no umlaut") {
        for word in ["aktuell", "Quelle", "neue", "Israel", "Bauer", "Poesie", "Übergabeprotokoll", "Zuerst"] {
            for length in 2...word.count {
                guard await found(String(word.prefix(length)), in: ["vorher \(word) nachher"]) == [0] else { print("   ", word.prefix(length)); return false }
            }
        }
        return true
    }
    await checkAsync("Search: one typo is forgiven (wrong, missing, extra, swapped), numbers are taken as typed") {
        let texts = ["Kündigungsfrist im Mietvertrag", "Rechnung 2025", "Rechnung 2026"]
        for query in ["Kündigugsfrist", "Kündigungsfirst", "Kündiigungsfrist", "Kumdigung", "mietvetrag"] {
            guard await found(query, in: texts) == [0] else { print("   ", query); return false }
        }
        let year = await found("rechnug 2025", in: texts), none = await found("Fahrrad", in: texts), inside = await found("vertrag", in: texts)
        return year == [1] && none.isEmpty && inside == [0]
    }
    await checkAsync("Search: every word counts, a title beats a text, recent beats old, and a typo comes last") {
        let now = Date(), day = 86_400.0, search = ConversationSearch()
        func conversation(_ id: String, _ title: String, _ days: Double, _ messages: [String]) -> SearchableConversation {
            SearchableConversation(id: id, title: title, updated: now.addingTimeInterval(-days * day), messages: messages)
        }
        await search.update([
            conversation("title-old", "Miete und Nebenkosten", 400, ["Hallo"]),
            conversation("text-new", "Brief", 0, ["Frage", "Die Miete steigt", "Danke"]),
            conversation("text-old", "Brief", 90, ["Die Miete steigt"]),
            conversation("typo", "Brief", 0, ["Die Mitte steigt"]),
            conversation("both", "Brief", 90, ["Die Miete", "steigt um 40 Euro", "Die Miete steigt um 40 Euro"]),
        ])
        let one = await search.hits(for: SearchQuery("miete", now: now), limit: 10)
        let two = await search.hits(for: SearchQuery("miete euro", now: now), limit: 10)
        let few = await search.hits(for: SearchQuery("miete", now: now), limit: 2)
        return one.hits.map(\.id) == ["title-old", "text-new", "both", "text-old", "typo"] && one.hits[1].message == 1 && one.hits[0].message == nil
            && two.hits.map(\.id) == ["both"] && two.hits.first?.message == 2 && few.hits.count == 2 && few.total == 5
    }
    await checkAsync("Search: a changed, renamed or deleted conversation is found as it is now") {
        let search = ConversationSearch(), now = Date()
        func set(_ title: String, _ text: String) async {
            await search.update([SearchableConversation(id: "a", title: title, updated: now, messages: [text]),
                                 SearchableConversation(id: "b", title: "Bleibt", updated: now, messages: ["Unverändert"])])
        }
        func ids(_ query: String) async -> [String] { await search.hits(for: SearchQuery(query), limit: 9).hits.map(\.id) }
        // Often enough that what was replaced is cleared away meanwhile.
        for round in 0..<1_600 { await set("Runde\(round)", "Text\(round)") }
        guard await ids("Runde1599") == ["a"], await ids("Text1599") == ["a"], await ids("Runde7").isEmpty, await ids("bleibt") == ["b"] else { return false }
        await search.remove(["a"])
        let gone = await ids("Runde1599"), stays = await ids("unverändert"), count = await search.count
        return gone.isEmpty && stays == ["b"] && count == 1
    }
    check("Search: the passage shows the found words marked, on one line, without Markdown, and knows its place") {
        let text = "# Überblick\n\nEinleitung ohne Treffer. " + String(repeating: "Fülltext steht hier. ", count: 30)
            + "\n\nDie **Nachzahlung** von 184,37 € ist\nbis zum 15. November fällig. Danach nichts mehr."
        guard let passage = SearchPassage.find("nachzahlung november", in: text) else { return false }
        let marked = passage.parts.filter(\.found).map(\.text)
        return marked == ["Nachzahlung", "November"] && passage.text.hasPrefix("…Die Nachzahlung von 184,37 € ist bis zum 15.") && !passage.text.contains("\n")
            && passage.position > 0.8 && SearchPassage.find("fahrrad", in: text) == nil
            && SearchPassage.find("ueberblick", in: text)?.parts.first == .init("Überblick", found: true)
            && SearchPassage.find("nachzahlng", in: text)?.parts.contains(.init("Nachzahlung", found: true)) == true
    }
    check("Search: short lists rank the title before other words, and every word must be there") {
        let query = SearchQuery("neue unterhaltung")
        let title = SearchEntry(id: "a", title: "Neue Unterhaltung", more: "chat"), other = SearchEntry(id: "b", title: "Chat", more: "neue Unterhaltung beginnen")
        guard let a = title.score(query), let b = other.score(query) else { return false }
        return a > b && title.score(SearchQuery("neue mail")) == nil && title.score(SearchQuery("")) == nil && title.score(SearchQuery("neu unterhaltugn")) != nil
    }
    await checkAsync("Search: under 50 ms per key with 2,000 conversations of realistic length") { await searchSpeed() }
}

/// 2,000 conversations, 20 messages each: short questions and answers of 300 to 2,400 characters from 60,000 different
/// words, common ones far more often than rare ones, as in real text.
private func searchSpeed() async -> Bool {
    var state: UInt64 = 42
    func random(_ below: Int) -> Int { state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Int((state >> 33) % UInt64(below)) }
    let syllables = ["ab", "rech", "nung", "ver", "trag", "kün", "di", "gung", "miet", "e", "zah", "lung", "über", "wei", "sung", "ter", "min", "ka", "len", "der",
                     "fris", "ten", "brief", "amt", "steu", "er", "ge", "halt", "ver", "si", "che", "rung", "auf", "stel", "bank", "kon", "to", "ur", "laub", "haus"]
    let vocabulary = (0..<60_000).map { _ in (0..<(1 + random(4))).map { _ in syllables[random(syllables.count)] }.joined() + (random(3) == 0 ? "\(random(400))" : "") }
    func text(_ length: Int) -> String {
        var text = ""
        while text.utf8.count < length {
            // Zipf by the square of an even number: a few hundred words make up most of the text.
            let place = Double(random(1_000_000)) / 1_000_000
            text += vocabulary[Int(place * place * place * Double(vocabulary.count - 1))] + (random(9) == 0 ? ". " : " ")
        }
        return text
    }
    let now = Date()
    let library = (0..<2_000).map { number in
        SearchableConversation(id: "\(number)", title: text(30), updated: now.addingTimeInterval(-Double(number) * 7_000),
                               messages: (0..<20).map { text($0 % 2 == 0 ? 40 + random(160) : 300 + random(2_100)) })
    }
    let size = library.reduce(0) { $0 + $1.messages.reduce(0) { $0 + $1.utf8.count } }
    let search = ConversationSearch(), clock = ContinuousClock()
    let building = await clock.measure { for start in stride(from: 0, to: library.count, by: 100) { await search.update(Array(library[start..<start + 100])) } }
    var times: [Double] = []
    for typed in ["kündigungsfrist", "ueberweisung steuer", "rechnug vertrag 12", "mietzahlungbrief", "versicherung konto haus", "xyzzyqwert"] {
        for length in 1...typed.count {
            let query = String(typed.prefix(length))
            let took = await clock.measure { _ = await search.hits(for: SearchQuery(query, now: now), limit: 40) }
            times.append(Double(took.components.attoseconds) / 1e15 + Double(took.components.seconds) * 1000)
        }
    }
    times.sort()
    let worst = times.last ?? 0
    #if DEBUG
    let limit = 1_000.0, build = "debug, the limit of 50 ms counts in a release build"
    #else
    let limit = 50.0, build = "release"
    #endif
    print(String(format: "    %d MB of text, index in %.1f s, per key %.1f ms in the middle, %.1f ms at most (%@)", size / 1_000_000,
                 Double(building.components.seconds) + Double(building.components.attoseconds) / 1e18, times[times.count / 2], worst, build))
    return worst < limit
}
