import CryptoKit
import Foundation

/// When two questions are the same. Merged: case, spacing, typographic quotes and dashes, punctuation at the end of a
/// word, and courtesy around the question that a comma or full stop sets off, or that speaks to Pippa ("Hey Pippa").
/// Never merged: any other word, their order, numbers, umlauts, signs inside a word ("1,5", "C++", "8:30"). In doubt two
/// questions stay two: a missed offer costs nothing.
public enum QuestionDigest {
    static let maxLength = 200

    public static func normalize(_ raw: String) -> String { words(raw).joined(separator: " ") }

    private static func words(_ raw: String) -> [String] {
        // Canonical composition only: the compatibility form would turn "10²" into "102".
        var text = raw.precomposedStringWithCanonicalMapping
        for (variants, plain) in [("’‘ʼ`´", "'"), ("“”„«»", "\""), ("–—‑−", "-")] {
            text = String(text.map { variants.contains($0) ? Character(plain) : $0 })
        }
        text = String(String.UnicodeScalarView(text.unicodeScalars.filter { !RoutineText.isUnsafeScalar($0) || $0 == "\n" || $0 == "\t" }))
        var words = text.lowercased().split(whereSeparator: \.isWhitespace)[...]
        func isCourtesy(_ word: Substring) -> Bool { courtesy.contains(bare(word)) }
        func isSetOff(_ word: Substring) -> Bool { word.last.map { ",.!?".contains($0) } == true }
        // "Danke auf Spanisch" and "What is hello in Greek" ask about the word itself: without a comma it stays.
        let front = words.prefix(while: isCourtesy)
        if front.count == words.count { return [] }
        if let last = front.last, isSetOff(last) || front.count > 1 && last == "pippa" { words = words.dropFirst(front.count) }
        let back = words.reversed().prefix(while: isCourtesy).count
        if let before = words.dropLast(back).last, isSetOff(before) { words = words.dropLast(back) }
        return words.map(bare).filter { !$0.isEmpty }
    }

    private static func bare(_ word: Substring) -> String {
        String(word.reversed().drop { ".,;:!?…".contains($0) }.reversed())
    }

    private static let courtesy: Set<String> = ["hey", "hi", "hello", "hallo", "pippa", "please", "bitte", "ok", "okay", "thanks", "danke"]

    /// The question as it is counted, or `nil` when a routine of it would make no sense: a word or two of small talk, a
    /// pasted text, or something that points at what is open or was said just now, which is another thing every day.
    public static func countable(_ raw: String) -> String? {
        let words = words(raw), text = words.joined(separator: " ")
        guard words.count >= 2, text.count <= maxLength, text.filter(\.isLetter).count >= 6, !smallTalk.contains(text),
              !text.contains("noch mal"), !text.contains("noch einmal") else { return nil }
        for (index, word) in words.enumerated() {
            let before = index > 0 ? words[index - 1] : "", after = index + 1 < words.count ? words[index + 1] : ""
            if things.contains(word), articles.contains(before) { return nil }
            guard pointing.contains(word) else { continue }
            guard harmless[word]?.contains(where: { $0 == before || $0 == after }) == true else { return nil }
        }
        return text
    }

    private static let smallTalk: Set<String> = [
        "good morning", "good evening", "good night", "how are you", "go on", "keep going", "guten morgen", "guten abend", "guten tag", "gute nacht",
        "wie geht's", "wie geht es dir", "wie geht's dir", "mach weiter", "weiter so",
    ]
    private static let pointing: Set<String> = Set([
        "this", "these", "that", "those", "it", "its", "he", "him", "she", "they", "them", "here", "there", "again", "above", "below", "one",
        "dies", "diese", "diesen", "diesem", "dieser", "dieses", "das", "es", "er", "ihn", "ihm", "sie", "ihnen", "hier", "dort", "da", "drin",
        "davon", "damit", "dazu", "darin", "dafür", "darüber", "darauf", "nochmal", "nochmals", "erneut", "oben", "unten",
    ])
    /// Beside one of these words it points at nothing: "Gibt es neue Mails?", "Will it rain?", "this week".
    private static let harmless: [String: Set<String>] = {
        let times: Set<String> = ["week", "weekend", "month", "year", "morning", "afternoon", "evening", "quarter",
                                  "woche", "wochenende", "monat", "monats", "jahr", "jahres", "morgen", "abend", "quartal", "tage"]
        var found = Dictionary(uniqueKeysWithValues: ["this", "these", "dies", "diese", "diesen", "diesem", "dieser", "dieses"].map { ($0, times) })
        found["it"] = ["rain", "snow"]; found["here"] = ["like", "weather"]; found["hier"] = ["wetter"]; found["there"] = ["is", "are"]; found["that"] = ["need", "needs"]
        found["es"] = ["gibt", "gibt's", "wird", "regnet", "schneit"]; found["das"] = ["wetter", "wochenende"]
        return found
    }()
    /// "Translate the letter": the one that is open now.
    private static let things: Set<String> = [
        "document", "file", "pdf", "letter", "text", "email", "e-mail", "mail", "message", "page", "article", "picture", "photo", "image", "screenshot", "table", "attachment",
        "dokument", "datei", "brief", "nachricht", "seite", "artikel", "bild", "foto", "tabelle", "anhang", "webseite", "website",
    ]
    private static let articles: Set<String> = ["the", "der", "die", "das", "den", "dem", "web"]

    /// Says nothing about the question without the key.
    static func digest(_ countable: String, key: SymmetricKey) -> String {
        Data(HMAC<SHA256>.authenticationCode(for: Data(countable.utf8), using: key)).map { String(format: "%02x", $0) }.joined()
    }
}
