import Foundation

/// Takes the numbers of the Vault out of what a website hands to an AI (`browse`), whatever spaces, marks, case or invisible
/// characters stand between or in their characters. Text in, text out. Nothing else passes it: letters, mails and files are
/// read as they are.
///
/// A website may be guessing, and must not learn from what is missing. So a number goes when it is as long as one of the Vault,
/// has letters and digits in the same places, and begins like it. The second half never decides anything, and every
/// replacement reads the same. "Alike in half of the places, wherever they are" would be no such rule: a page could set known
/// digits wrong and try the others one at a time. The price: the AI doesn't read some numbers of other people either, such as
/// an account at the same bank.
///
/// What it cannot see: a number in a picture, in words, backwards, or with other letters or digits between its characters.
struct VaultFilter: Sendable {
    /// A letter or digit where there is one, any other of its kind elsewhere.
    struct Look: Sendable, Equatable {
        fileprivate let places: [(value: UInt32, isFixed: Bool)]
        /// The first half counts, but not the check digits of an IBAN: they would tell about the second.
        init(_ text: String) {
            let isIBAN = (try? IBAN.canonical(text)) != nil, plain = VaultFilter.plain(text)
            places = plain.enumerated().map { ($0.element, $0.offset < plain.count / 2 && !(isIBAN && (2...3).contains($0.offset))) }
        }
        static func == (a: Look, b: Look) -> Bool { a.places.elementsEqual(b.places, by: ==) }
        fileprivate func fits(_ text: ArraySlice<UInt32>) -> Bool {
            zip(places, text).allSatisfy { place, value in place.isFixed ? place.value == value : VaultFilter.isDigit(place.value) == VaultFilter.isDigit(value) }
        }
    }
    let looks: [Look]

    /// The letters and digits of a text, without case, accents, width or script of digits.
    static func plain(_ text: String) -> [UInt32] { Stream([Array(text.unicodeScalars)], .asWritten).plain }
    static func isDigit(_ value: UInt32) -> Bool { (48...57).contains(value) }

    /// `texts` belong together, in this order: a number spread over several of them is found too.
    func page(_ texts: [String]) -> [String] {
        looks.isEmpty ? texts : Self.replacing(texts) { stream in
            looks.flatMap { look in
                stream.plain.indices.dropLast(look.places.count - 1).map { $0..<($0 + look.places.count) }.filter { look.fits(stream.plain[$0]) }
            }
        }
    }

    /// While the Keychain doesn't answer, nobody knows the numbers. Then every long one goes: nine digits or more with only
    /// marks between them, and every word of eight or more characters with at least four digits.
    static func pageByShape(_ texts: [String]) -> [String] {
        replacing(texts) { stream in
            func runs(least: Int, _ goesOn: (Int) -> Bool, _ counts: (Range<Int>) -> Bool) -> [Range<Int>] {
                var found: [Range<Int>] = [], start = 0
                for at in stream.plain.indices.map({ $0 + 1 }) where at == stream.plain.count || !goesOn(at) {
                    if at - start >= least, counts(start..<at) { found.append(start..<at) }
                    start = at
                }
                return found
            }
            let digits = runs(least: 9) { isDigit(stream.plain[$0]) && isDigit(stream.plain[$0 - 1]) } _: { isDigit(stream.plain[$0.lowerBound]) }
            let words = runs(least: 8) { stream.places[$0].text == stream.places[$0 - 1].text && stream.places[$0].range.lowerBound <= stream.places[$0 - 1].range.upperBound }
                _: { stream.plain[$0].count(where: isDigit) >= 4 }
            return digits + words
        }
    }

    /// `find` says which letters and digits go.
    private static func replacing(_ texts: [String], _ find: (Stream) -> [Range<Int>]) -> [String] {
        let scalars = texts.map { Array($0.unicodeScalars) }
        var found: [(text: Int, range: Range<Int>, mark: String)] = []
        for way in Stream.Way.allCases where way == .asWritten || texts.contains(where: { $0.utf8.contains(where: way.signs.contains) }) {
            let stream = Stream(scalars, way)
            for range in find(stream) {
                var mark = "[private]"
                // One place per text it stands in; only the first gets the words.
                for (text, places) in Dictionary(grouping: stream.places[range], by: \.text).sorted(by: { $0.key < $1.key }) {
                    found.append((text, places[0].range.lowerBound..<places[places.count - 1].range.upperBound, mark))
                    mark = ""
                }
            }
        }
        guard !found.isEmpty else { return texts }
        var result = texts
        for (text, places) in Dictionary(grouping: found, by: \.text) {
            var merged: [(range: Range<Int>, mark: String)] = []
            for place in places.sorted(by: { ($0.range.lowerBound, $1.range.upperBound) < ($1.range.lowerBound, $0.range.upperBound) }) {
                if let last = merged.last, place.range.lowerBound < last.range.upperBound {
                    merged[merged.count - 1] = (last.range.lowerBound..<max(last.range.upperBound, place.range.upperBound), last.mark.isEmpty ? place.mark : last.mark)
                } else { merged.append((place.range, place.mark)) }
            }
            var out = String.UnicodeScalarView(), at = 0
            for (range, mark) in merged {
                out.append(contentsOf: scalars[text][at..<range.lowerBound])
                out.append(contentsOf: mark.unicodeScalars)
                at = range.upperBound
            }
            out.append(contentsOf: scalars[text][at...])
            result[text] = String(out)
        }
        return result
    }

    /// The letters and digits of some texts in a row, and where each one stands.
    private struct Stream {
        /// How a text is read. Every way is tried: `%20` can be a space in an address and a price in a sentence.
        enum Way: CaseIterable {
            case asWritten
            /// `%20`, `\u00a0`, `\n`, `&nbsp;` and `&#49;` are what they stand for.
            case decoded
            /// The same without `<b>` and other tags.
            case withoutTags

            var signs: [UInt8] { self == .withoutTags ? [UInt8(ascii: "<")] : [UInt8(ascii: "%"), UInt8(ascii: "\\"), UInt8(ascii: "&")] }
        }

        private(set) var plain: [UInt32] = []
        private(set) var places: [(text: Int, range: Range<Int>)] = []

        init(_ texts: [[Unicode.Scalar]], _ way: Way) {
            var known: [Unicode.Scalar: [UInt32]] = [:]
            for (text, scalars) in texts.enumerated() {
                var at = 0
                while at < scalars.count {
                    var end = at + 1, meant = [scalars[at]]
                    if way != .asWritten, let sign = Self.sign(scalars, at, tags: way == .withoutTags) { (end, meant) = sign }
                    for scalar in meant {
                        if scalar.value < 0x80 {
                            let value = scalar.value
                            guard (48...57).contains(value) || (97...122).contains(value) || (65...90).contains(value) else { continue }
                            plain.append(value < 65 || value > 90 ? value : value + 32)
                            places.append((text, at..<end))
                        } else {
                            let folded = known[scalar] ?? Self.fold(scalar)
                            known[scalar] = folded
                            for value in folded { plain.append(value); places.append((text, at..<end)) }
                        }
                    }
                    at = end
                }
            }
        }

        /// A letter or digit without its case, accents, width or script of digits. Everything else, also what nobody sees,
        /// gives nothing.
        private static func fold(_ scalar: Unicode.Scalar) -> [UInt32] {
            guard !scalar.properties.isDefaultIgnorableCodePoint else { return [] }
            return String(scalar).decomposedStringWithCompatibilityMapping.lowercased().unicodeScalars.compactMap { part in
                if let digit = part.properties.numericValue, digit >= 0, digit <= 9, digit == digit.rounded(), !part.properties.isIdeographic { return 48 + UInt32(digit) }
                return part.properties.generalCategory.isLetter ? part.value : nil
            }
        }

        /// What the characters from `at` on stand for, and where they end.
        private static func sign(_ text: [Unicode.Scalar], _ at: Int, tags: Bool) -> (Int, [Unicode.Scalar])? {
            func hex(_ range: Range<Int>) -> UInt32? {
                guard range.upperBound <= text.count, !range.isEmpty else { return nil }
                return text[range].allSatisfy(\.properties.isASCIIHexDigit) ? UInt32(String(String.UnicodeScalarView(text[range])), radix: 16) : nil
            }
            switch text[at] {
            case "%":
                var bytes: [UInt8] = [], end = at
                // One character: a byte of ASCII, or all bytes of another one.
                while end < text.count, text[end] == "%", let byte = hex(end + 1..<end + 3), bytes.isEmpty || byte & 0xC0 == 0x80 {
                    bytes.append(UInt8(byte)); end += 3
                    if byte < 0x80 { break }
                }
                return bytes.isEmpty ? nil : (end, Array(String(decoding: bytes, as: UTF8.self).unicodeScalars))
            case "\\":
                // Text inside text is escaped more than once.
                var end = at
                while end < text.count, text[end] == "\\" { end += 1 }
                guard end < text.count else { return (end, []) }
                if text[end] == "u", let value = hex(end + 1..<end + 5) { return (end + 5, [Unicode.Scalar(value)].compactMap { $0 }) }
                return ("nrtbfv".unicodeScalars.contains(text[end]) ? end + 1 : end, [])
            case "&":
                guard let end = text[at..<min(at + 12, text.count)].firstIndex(of: ";"), end > at + 1 else { return nil }
                guard text[at + 1] == "#" else { return text[(at + 1)..<end].allSatisfy(\.properties.isAlphabetic) ? (end + 1, []) : nil }
                let isHex = text[at + 2].properties.lowercaseMapping == "x"
                let value = isHex ? hex(at + 3..<max(at + 3, end)) : UInt32(String(String.UnicodeScalarView(text[(at + 2)..<end])))
                return value.map { (end + 1, [Unicode.Scalar($0)].compactMap { $0 }) }
            case "<" where tags:
                guard at + 1 < text.count, text[at + 1].properties.isAlphabetic || "/!".unicodeScalars.contains(text[at + 1]),
                      let end = text[at..<min(at + 1000, text.count)].firstIndex(of: ">") else { return nil }
                return (end + 1, [])
            default: return nil
            }
        }
    }
}

private extension Unicode.GeneralCategory {
    var isLetter: Bool { [.uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter].contains(self) }
}
