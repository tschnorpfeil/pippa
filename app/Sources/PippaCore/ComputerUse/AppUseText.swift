import Foundation

/// Text from another app, made harmless before anyone reads it.
public enum AppUseText {
    /// Longest name on a card, in a result and beside the frame.
    static let nameLimit = 80

    /// Takes up no space on the card, so nobody sees it: joiners, fillers, variation selectors, tags, an empty braille cell.
    static func isInvisible(_ scalar: Unicode.Scalar) -> Bool { scalar.properties.isDefaultIgnorableCodePoint || scalar.value == 0x2800 }

    /// One line without control characters, invisible characters or marks that turn the reading direction, so a name
    /// cannot forge a second line on the card, show itself backwards or look empty without being it.
    public static func line(_ text: String, _ limit: Int = .max) -> String {
        var out = ""
        var space = false
        for scalar in text.unicodeScalars {
            if scalar.properties.isWhitespace || CharacterSet.newlines.contains(scalar) || scalar == "\t" { space = !out.isEmpty; continue }
            switch scalar.properties.generalCategory {
            case .control, .format, .privateUse, .surrogate, .unassigned, .lineSeparator, .paragraphSeparator: continue
            default: if isInvisible(scalar) { continue }
            }
            if space { out.append(" "); space = false }
            out.unicodeScalars.append(scalar)
        }
        return cut(out, limit)
    }

    /// The app's words inside a sentence or on a line of Pippa's. They always stand between quotation marks there, so they hold
    /// none that could end the quotation and go on as Pippa.
    static func cited(_ text: String, _ limit: Int = nameLimit) -> String {
        line(String(text.map { "“”„«»\"‟〝〞＂".contains($0) ? "'" : $0 }), limit)
    }

    static func cut(_ text: String, _ limit: Int) -> String {
        text.count > limit ? String(text.prefix(max(1, limit - 1))) + "…" : text
    }

    /// Only what the card can show, all of it: no control characters besides line breaks and tabs, nothing invisible and
    /// nothing that turns the reading direction. A joiner or variation selector counts only where it belongs: one inside an
    /// emoji, or one between two letters of a script that needs it. Accents pile up at most as high as real writing does.
    static func isTypable(_ text: String) -> Bool {
        /// Digits count as emoji in Unicode, but nothing is joined to them.
        func isPicture(_ scalar: Unicode.Scalar) -> Bool { scalar.properties.isEmoji && scalar.value > 0xFF }
        let scalars = Array(text.unicodeScalars)
        var marks = 0
        for (index, scalar) in scalars.enumerated() {
            let before = index > 0 ? scalars[index - 1] : nil, after = index + 1 < scalars.count ? scalars[index + 1] : nil
            switch scalar.value {
            case 0xFE0E, 0xFE0F: guard let before, isPicture(before) else { return false }; continue
            case 0x200D, 0x200C:
                guard let before, let after else { return false }
                let emoji = scalar.value == 0x200D && (isPicture(before) || before.value == 0xFE0F) && isPicture(after)
                // Arabic, Persian, Urdu and the scripts of India and Sri Lanka.
                guard emoji || [before, after].allSatisfy({ (0x0600...0x0DFF).contains($0.value) }) else { return false }
                continue
            default: break
            }
            switch scalar.properties.generalCategory {
            case .control: guard ["\n", "\t", "\r"].contains(scalar) else { return false }
            case .format, .privateUse, .surrogate, .unassigned, .lineSeparator, .paragraphSeparator: return false
            case .nonspacingMark, .enclosingMark: marks += 1; guard marks <= 4 else { return false }; if isInvisible(scalar) { return false }; continue
            default: if isInvisible(scalar) { return false }
            }
            marks = 0
        }
        return true
    }

    /// The text of a step on the card: exactly what is typed. Line breaks, tabs and spaces nobody would notice stand there
    /// as signs, so a text cannot start a line of its own or hide something behind a gap.
    static func shown(_ text: String) -> String {
        var out = ""
        let signs = Array(text.replacingOccurrences(of: "\r\n", with: "\n"))
        for (index, sign) in signs.enumerated() {
            let edge = index == 0 || index == signs.count - 1 || signs[index - 1].isWhitespace || signs[index + 1].isWhitespace
            out += sign.isNewline ? " ⏎ " : sign == "\t" ? "⇥" : sign.isWhitespace && (edge || sign != " ") ? "␣" : String(sign)
        }
        return out
    }

    /// Lower case without accents, for comparing names.
    static func folded(_ text: String) -> String {
        line(text).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }}
