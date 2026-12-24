import CryptoKit
import Foundation

/// When two questions are the same. Merged: case, spacing, typographic quotes and dashes, punctuation at the end of a
/// word, and a "please" or "Hey Pippa" around the question. Never merged: any other word, their order, numbers, umlauts,
/// signs inside a word ("1,5", "C++", "8:30"). In doubt two questions stay two: a missed offer costs nothing.
public enum QuestionDigest {
    static let maxLength = 200

    public static func normalize(_ raw: String) -> String {
        // Canonical composition only: the compatibility form would turn "10²" into "102".
        var text = raw.precomposedStringWithCanonicalMapping
        for (variants, plain) in [("’‘ʼ`´", "'"), ("“”„«»", "\""), ("–—‑−", "-")] {
            text = String(text.map { variants.contains($0) ? Character(plain) : $0 })
        }
        text = String(String.UnicodeScalarView(text.unicodeScalars.filter { !RoutineText.isUnsafeScalar($0) || $0 == "\n" || $0 == "\t" }))
        var words = text.lowercased().split(whereSeparator: \.isWhitespace)
            .map { word -> String in
                var word = word
                while let last = word.last, ".,;:!?…".contains(last) { word.removeLast() }
                return String(word)
            }
            .filter { !$0.isEmpty }
        while let first = words.first, courtesy.contains(first) { words.removeFirst() }
        while let last = words.last, courtesy.contains(last) { words.removeLast() }
        return words.joined(separator: " ")
    }

    private static let courtesy: Set<String> = ["hey", "hi", "hello", "hallo", "pippa", "please", "bitte", "ok", "okay", "thanks", "danke"]

    /// The question as it is counted, or `nil` when a routine of it would make no sense: a word or two of greeting, a
    /// pasted text, or something about "this", which is another thing every day.
    public static func countable(_ raw: String) -> String? {
        let text = normalize(raw)
        let words = text.split(separator: " ").map(String.init)
        guard words.count >= 2, text.count <= maxLength, text.filter(\.isLetter).count >= 6, !greetings.contains(text) else { return nil }
        for (index, word) in words.enumerated() where pointing.contains(word) {
            guard index + 1 < words.count, times.contains(words[index + 1]) else { return nil }
        }
        return text
    }

    private static let greetings: Set<String> = ["good morning", "good evening", "good night", "how are you", "guten morgen", "guten abend",
                                                 "guten tag", "gute nacht", "wie geht's", "wie geht es dir", "wie geht's dir"]
    private static let pointing: Set<String> = ["this", "these", "dies", "diese", "diesen", "diesem", "dieser", "dieses"]
    private static let times: Set<String> = ["week", "weekend", "month", "year", "morning", "afternoon", "evening", "quarter",
                                             "woche", "wochenende", "monat", "monats", "jahr", "jahres", "morgen", "abend", "quartal", "tage"]

    /// Says nothing about the question without the key.
    static func digest(_ countable: String, key: SymmetricKey) -> String {
        Data(HMAC<SHA256>.authenticationCode(for: Data(countable.utf8), using: key)).map { String(format: "%02x", $0) }.joined()
    }
}
