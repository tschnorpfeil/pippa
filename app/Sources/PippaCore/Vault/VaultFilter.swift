import Foundation

/// Takes the complete numbers of the Vault out of everything an AI is about to read. One rule: a complete number is
/// replaced, whatever spaces, marks, case or invisible characters stand between or in its characters. Nothing else is
/// touched, also not a part of a number, so whoever wants to learn a number from what is missing has to know it already.
///
/// Used at the doors, not at the sources: every reply of Pippa's MCP server, every request Pi sends to an AI
/// (`runtime/pippa-tools/vault.ts`), Apple's on-device model, the log and the labels of the run journal. `browse` asks a
/// second time, for the whole page before it is cut into parts.
///
/// What it cannot see: a number in a picture, in words, backwards, or with other letters or digits between its characters.
struct VaultFilter: Sendable {
    /// `plain`: only letters and digits (`Stream.fold`).
    struct Number: Sendable {
        let label: String, plain: [UInt32]
    }
    let numbers: [Number]

    static func plain(_ text: String) -> [UInt32] { Stream([Array(text.unicodeScalars)], .asWritten).plain }

    /// `texts` belong together, in this order: a number spread over several of them is found too. `named`: the replacement
    /// says which entry it was.
    func clean(_ texts: [String], named: Bool) -> [String] {
        let scalars = texts.map { Array($0.unicodeScalars) }
        var found: [(text: Int, range: Range<Int>, mark: String)] = []
        for way in Stream.Way.allCases where way == .asWritten || texts.contains(where: { $0.utf8.contains(where: way.signs.contains) }) {
            let stream = Stream(scalars, way)
            for number in numbers {
                for start in stream.occurrences(of: number.plain) {
                    var mark = named ? "[Vault \(number.label)]" : "[private]"
                    // One place per text it stands in; only the first gets the words.
                    for (text, places) in Dictionary(grouping: stream.places[start..<(start + number.plain.count)], by: \.text).sorted(by: { $0.key < $1.key }) {
                        found.append((text, places[0].range.lowerBound..<places[places.count - 1].range.upperBound, mark))
                        mark = ""
                    }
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

        func occurrences(of wanted: [UInt32]) -> [Int] {
            guard let first = wanted.first, plain.count >= wanted.count else { return [] }
            var found: [Int] = [], at = 0
            while at <= plain.count - wanted.count {
                if plain[at] == first, plain[at..<(at + wanted.count)].elementsEqual(wanted) { found.append(at); at += wanted.count } else { at += 1 }
            }
            return found
        }
    }
}

private extension Unicode.GeneralCategory {
    var isLetter: Bool { [.uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter].contains(self) }
}
