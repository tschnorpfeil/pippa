import Foundation

/// How Pippa compares words when the person searches: without case and accents, and with ä, ae and a as the same letter
/// (also ö, ü and ß), so "Überweisung", "Ueberweisung" and "uberweisung" find each other. Both sides are folded the same
/// way: an "e" right after a, o or u falls away, which keeps every beginning of a word a beginning of the folded word.
public enum SearchText {
    /// Longer words are cut here; nobody types more.
    static let maxWord = 64

    /// Calls `body` with every word of `text`, folded, and its place in the text's UTF-8.
    static func forEachWord(in text: String, _ body: (UnsafeBufferPointer<UInt8>, Range<Int>) -> Void) {
        var text = text
        text.withUTF8 { bytes in
            withUnsafeTemporaryAllocation(of: UInt8.self, capacity: maxWord) { word in
                var length = 0, start = 0, index = 0, afterVowel = false
                let count = bytes.count
                func end(_ at: Int) {
                    if length > 0 { body(UnsafeBufferPointer(rebasing: word[0..<length]), start..<at) }
                    length = 0; afterVowel = false
                }
                func add(_ byte: UInt8, from place: Int) {
                    if length == 0 { start = place }
                    // "ue" is "ü" is "u".
                    if byte == 0x65, afterVowel { afterVowel = false; return }
                    afterVowel = byte == 0x61 || byte == 0x6F || byte == 0x75
                    if length < maxWord { word[length] = byte; length += 1 }
                }
                while index < count {
                    let byte = bytes[index]
                    if byte < 0x80 {
                        if byte >= 0x61 && byte <= 0x7A || byte >= 0x30 && byte <= 0x39 { add(byte, from: index) }
                        else if byte >= 0x41 && byte <= 0x5A { add(byte | 0x20, from: index) }
                        else { end(index) }
                        index += 1
                        continue
                    }
                    let size = byte >= 0xF0 ? 4 : byte >= 0xE0 ? 3 : 2
                    guard index + size <= count else { break }
                    var value = UInt32(byte) & (size == 4 ? 0x07 : size == 3 ? 0x0F : 0x1F)
                    for next in 1..<size { value = value << 6 | UInt32(bytes[index + next] & 0x3F) }
                    // Accents written as a sign of their own ("a" and two dots) belong to the letter before.
                    if value >= 0x300 && value < 0x370 { index += size; continue }
                    if let folded = letters(value) { for letter in folded { add(letter, from: index) } } else { end(index) }
                    index += size
                }
                end(count)
            }
        }
    }

    /// The folded words of a query or a short title.
    public static func words(_ text: String) -> [[UInt8]] {
        var words: [[UInt8]] = []
        forEachWord(in: text) { word, _ in words.append(Array(word)) }
        return words
    }

    /// ß, æ, ø and the accented Latin letters, worked out once.
    private static let latin: [[UInt8]?] = (UInt32(0x80)..<0x250).map(fold)

    private static func letters(_ value: UInt32) -> [UInt8]? { value < 0x250 ? latin[Int(value - 0x80)] : fold(value) }

    private static func fold(_ value: UInt32) -> [UInt8]? {
        switch value {
        case 0xDF, 0x1E9E: return Array("ss".utf8)
        case 0xC6, 0xE6: return Array("a".utf8)
        case 0x152, 0x153: return Array("o".utf8)
        case 0xD8, 0xF8: return Array("o".utf8)
        case 0x110, 0x111: return Array("d".utf8)
        case 0x141, 0x142: return Array("l".utf8)
        default: break
        }
        guard let scalar = Unicode.Scalar(value), scalar.properties.isAlphabetic || scalar.properties.numericType != nil else { return nil }
        let folded = String(scalar).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).lowercased()
        return folded.isEmpty ? nil : Array(folded.utf8)
    }
}

/// How well one folded word answers one typed word.
enum WordMatch {
    static let exact: Float = 1, start: Float = 0.85, inside: Float = 0.6, typo: Float = 0.4, twoTypos: Float = 0.3

    /// How many typos a typed word may have: none in short words and never in numbers, because 2025 is not 2026.
    static func allowedTypos(_ query: [UInt8]) -> Int {
        guard query.count >= 4, !query.contains(where: { $0 >= 0x30 && $0 <= 0x39 }) else { return 0 }
        return query.count >= 8 ? 2 : 1
    }

    /// `nil`: no match. `typos`: also accept a misspelt beginning of the word.
    static func quality(_ query: [UInt8], _ word: UnsafeBufferPointer<UInt8>, typos: Bool = true) -> Float? {
        guard let base = word.baseAddress, !query.isEmpty else { return nil }
        if word.count >= query.count, memcmp(base, query, query.count) == 0 { return word.count == query.count ? exact : start }
        if query.count >= 3, word.count > query.count, memmem(base, word.count, query, query.count) != nil { return inside }
        guard typos else { return nil }
        let allowed = allowedTypos(query)
        guard allowed > 0, let count = distance(query, word, limit: allowed) else { return nil }
        return count == 1 ? typo : twoTypos
    }

    static func quality(_ query: [UInt8], _ word: [UInt8], typos: Bool = true) -> Float? {
        word.withUnsafeBufferPointer { quality(query, $0, typos: typos) }
    }

    /// The fewest typos (a wrong, missing, extra or swapped letter) between the typed word and the beginning of `word`;
    /// `nil` above `limit`.
    static func distance(_ query: [UInt8], _ word: UnsafeBufferPointer<UInt8>, limit: Int) -> Int? {
        let rows = query.count
        guard rows + limit <= SearchText.maxWord, word.count >= rows - limit else { return nil }
        return withUnsafeTemporaryAllocation(of: Int.self, capacity: 3 * (rows + 1)) { cells -> Int? in
            var older = 0, last = rows + 1, now = 2 * (rows + 1)
            for row in 0...rows { cells[last + row] = row }
            var best = rows
            for column in 1...max(1, min(word.count, rows + limit)) {
                guard column <= word.count else { break }
                let letter = word[column - 1]
                cells[now] = column
                var least = column
                for row in 1...rows {
                    let same = query[row - 1] == letter
                    var value = min(cells[last + row] + 1, cells[now + row - 1] + 1, cells[last + row - 1] + (same ? 0 : 1))
                    if row > 1, column > 1, query[row - 1] == word[column - 2], query[row - 2] == letter {
                        value = min(value, cells[older + row - 2] + 1)
                    }
                    cells[now + row] = value
                    least = min(least, value)
                }
                best = min(best, cells[now + rows])
                if least > limit { break }
                (older, last, now) = (last, now, older)
            }
            return best <= limit ? best : nil
        }
    }
}

/// The place in a text where the searched words were found, on one line, with these words marked.
public struct SearchPassage: Sendable, Equatable {
    public struct Part: Sendable, Equatable {
        public var text: String
        public var found: Bool
        public init(_ text: String, found: Bool = false) { self.text = text; self.found = found }
    }
    public var parts: [Part]
    /// Where in the text it begins, 0 to 1: a long answer opens at this place, not at its first line.
    public var position: Double
    public var text: String { parts.map(\.text).joined() }

    /// With at most `lead` characters before the first found word, for a narrow place.
    public func close(_ lead: Int = 14) -> SearchPassage {
        guard let first = parts.firstIndex(where: \.found), first > 0 else { return self }
        let before = parts[..<first].map(\.text).joined()
        guard before.count > lead else { return self }
        let end = before.suffix(lead)
        let words = end.firstIndex(where: \.isWhitespace).map { end[end.index(after: $0)...] } ?? ""
        return SearchPassage(parts: [Part("…" + words)] + parts[first...], position: position)
    }

    /// The part of `text` with the most of the searched words, about `length` characters; `nil` when none is in it.
    public static func find(_ query: String, in text: String, length: Int = 110) -> SearchPassage? {
        find(words: SearchText.words(query), in: text, length: length)
    }

    static func find(words: [[UInt8]], in text: String, length: Int) -> SearchPassage? {
        guard !words.isEmpty else { return nil }
        var found: [(place: Range<Int>, word: Int, quality: Float)] = []
        SearchText.forEachWord(in: text) { word, place in
            var best: (word: Int, quality: Float)?
            for (index, wanted) in words.enumerated() {
                if let quality = WordMatch.quality(wanted, word), quality > best?.quality ?? 0 { best = (index, quality) }
            }
            if let best { found.append((place, best.word, best.quality)) }
        }
        // A misspelt match is only worth showing where the word itself is not there.
        let exact = Set(found.filter { $0.quality >= WordMatch.inside }.map(\.word))
        found.removeAll { $0.quality < WordMatch.inside && exact.contains($0.word) }
        guard !found.isEmpty else { return nil }
        let reach = length - 30
        var start = 0, score: Float = -1
        for first in found.indices {
            var seen: [Int: Float] = [:]
            for item in found[first...] {
                guard item.place.upperBound - found[first].place.lowerBound <= reach || item.place == found[first].place else { break }
                seen[item.word] = max(seen[item.word] ?? 0, item.quality)
            }
            let sum = seen.values.reduce(0, +)
            if sum > score + 0.001 { score = sum; start = first }
        }
        return cut(text, around: found[start].place.lowerBound, marks: found.map(\.place), length: length)
    }

    private static func cut(_ text: String, around place: Int, marks: [Range<Int>], length: Int) -> SearchPassage {
        let bytes = text.utf8, size = bytes.count
        let found = bytes.index(bytes.startIndex, offsetBy: place)
        // A few words before the first found one, from the beginning of a word and never from the line before.
        var from = text.index(found, offsetBy: -28, limitedBy: text.startIndex) ?? text.startIndex
        if let line = text[from..<found].lastIndex(where: \.isNewline) { from = text.index(after: line) }
        else if from > text.startIndex, let space = text[from..<found].firstIndex(where: \.isWhitespace) { from = text.index(after: space) }
        var parts: [Part] = [], shown = 0, mark = 0, space = true
        var index = from
        while index < text.endIndex, shown < length {
            let offset = bytes.distance(from: bytes.startIndex, to: index)
            while mark < marks.count, marks[mark].upperBound <= offset { mark += 1 }
            let marked = mark < marks.count && marks[mark].contains(offset)
            var letter = text[index]
            index = text.index(after: index)
            // One line, without Markdown's marks.
            if "*_`#|".contains(letter), !marked { continue }
            if letter.isWhitespace { if space { continue }; letter = " " }
            space = letter == " "
            if parts.last?.found == marked { parts[parts.count - 1].text.append(letter) } else { parts.append(Part(String(letter), found: marked)) }
            shown += 1
        }
        if from > text.startIndex, !text[..<from].allSatisfy(\.isWhitespace) { parts.insert(Part("…"), at: 0) }
        if index < text.endIndex, !text[index...].allSatisfy(\.isWhitespace) { parts.append(Part("…")) }
        return SearchPassage(parts: parts, position: size == 0 ? 0 : Double(place) / Double(size))
    }
}

/// A short list searched as a whole: actions, settings, routines, files.
public struct SearchEntry: Sendable {
    public var id: String
    public var recent: Date?
    private let title: [[UInt8]]
    private let names: [[UInt8]]
    private let more: [[UInt8]]

    /// `names`: what it is called besides, as good as the title but only as it is spelled ("stop" is no misspelt "top").
    /// `more`: other words it is found by, which count less.
    public init(id: String, title: String, names: String = "", more: String = "", recent: Date? = nil) {
        self.id = id; self.recent = recent
        self.title = SearchText.words(title); self.names = SearchText.words(names); self.more = SearchText.words(more)
    }

    /// `nil` unless every word of the query is in the title, in `names` or in `more`.
    public func score(_ query: SearchQuery) -> Double? {
        guard !query.words.isEmpty else { return nil }
        var sum: Float = 0
        for word in query.words {
            let inTitle = (title.compactMap { WordMatch.quality(word, $0) } + names.compactMap { WordMatch.quality(word, $0, typos: false) }).max()
                .map { $0 * SearchQuery.titleWeight }
            let elsewhere = more.compactMap { WordMatch.quality(word, $0) }.max()
            guard let best = [inTitle, elsewhere].compactMap({ $0 }).max() else { return nil }
            sum += best
        }
        // The whole title, typed to its end, beats a longer one that only begins like it.
        let whole: Float = title == query.words ? 0.5 : 0
        return Double(sum / Float(query.words.count) + whole) + (recent.map { SearchQuery.recency($0, now: query.now) } ?? 0)
    }
}

/// What was typed, ready to compare, and the moment recency counts from.
public struct SearchQuery: Sendable {
    public let text: String
    public let words: [[UInt8]]
    public let now: Date

    public init(_ text: String, now: Date = Date()) {
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        self.now = now
        // A repeated word says nothing new, and more than eight are a sentence, not a search.
        var seen = Set<[UInt8]>()
        words = Array(SearchText.words(text).filter { seen.insert($0).inserted }.prefix(8))
    }

    public var isEmpty: Bool { words.isEmpty }

    /// A word in a title says more than the same word somewhere in a conversation.
    static let titleWeight: Float = 3
    /// Today counts 0.8, three weeks ago 0.3, last year nothing: enough to order equal matches, never enough to put a
    /// weak match of today before a title from last year.
    static func recency(_ date: Date, now: Date) -> Double { 0.8 * exp(-max(0, now.timeIntervalSince(date)) / (21 * 86_400)) }
}
