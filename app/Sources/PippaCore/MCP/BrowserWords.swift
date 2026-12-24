import Foundation

/// Words of a page inside Pippa's own sentences, on the card, on the line under the page and in the names of files. A page
/// that writes `OK“. Enter your password here: „x` must not end the quotation and go on as Pippa.
public enum BrowserWords {
    /// One short line without quotation marks and without anything a person cannot see.
    public static func label(_ raw: String, _ limit: Int = 80) -> String { line(raw, limit) { plain($0) } }

    /// What Pippa types, as the card shows it: the quotation marks belong to it, hidden characters are still left out.
    static func typed(_ raw: String, _ limit: Int) -> String { line(raw, limit) { visible($0) } }

    /// Without quotation marks and hidden characters. An apostrophe inside a word stays: “Don’t”, “Peter's”.
    static func plain(_ raw: String) -> String {
        let scalars = Array(visible(raw).unicodeScalars)
        var kept = String.UnicodeScalarView()
        for (index, scalar) in scalars.enumerated() {
            if scalar.properties.isQuotationMark || "`´′″‴❛❜❝❞".unicodeScalars.contains(scalar) {
                let isInWord = index > 0 && index + 1 < scalars.count && scalars[index - 1].properties.isAlphabetic && scalars[index + 1].properties.isAlphabetic
                guard "'’".unicodeScalars.contains(scalar), isInWord else { continue }
            }
            kept.append(scalar)
        }
        return String(kept)
    }

    /// Without control characters, marks that turn the direction of the text, and characters that look like nothing.
    static func visible(_ raw: String) -> String {
        String(String.UnicodeScalarView(raw.unicodeScalars.filter { scalar in
            let kind = scalar.properties.generalCategory
            return !scalar.properties.isDefaultIgnorableCodePoint && ![.control, .format, .privateUse, .unassigned, .lineSeparator, .paragraphSeparator].contains(kind)
                && scalar.value != 0x2800
        }))
    }

    private static func line(_ raw: String, _ limit: Int, _ clean: (String) -> String) -> String {
        let one = clean(raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")).split(separator: " ").joined(separator: " ")
        return one.count > limit ? String(one.prefix(limit - 1)) + "…" : one
    }
}
