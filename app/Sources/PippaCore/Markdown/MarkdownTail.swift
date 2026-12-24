import Foundation

/// The end of a text that is still being typed. Markdown says what a word is only afterwards: "**" may open bold text,
/// "[" a link, "|" a table, "```" code. `cut` finds an end at which nothing on screen has to be taken back later, and
/// `closed` styles what is open as it will look once its end arrives.
enum MarkdownTail {
    /// The address of a link whose own has not arrived yet.
    static let pendingLink = "pending:link"

    /// Where the line from `start` may end on screen, in UTF-8 offsets of `text`.
    /// `hidden`: what follows the end consists of signs that never show, so nothing readable is held back.
    static func cut(_ text: UnsafeBufferPointer<UInt8>, line start: Int, wanted: Int, due: Int, inCode: Bool) -> (end: Int, hidden: Bool) {
        let count = text.count
        let newline = text[min(start, count)...].firstIndex(of: UInt8(ascii: "\n"))
        let end = newline ?? count, complete = newline != nil
        let content = text[start..<end].firstIndex { $0 != 0x20 && $0 != 0x09 } ?? end
        func has(_ prefix: StaticString, at index: Int) -> Bool {
            index + prefix.utf8CodeUnitCount <= end && memcmp(text.baseAddress! + index, prefix.utf8Start, prefix.utf8CodeUnitCount) == 0
        }

        // A fence is a sign, not text; the line that names its language arrives with it.
        if has("```", at: content) { return complete ? (end, true) : (start, true) }
        if inCode {
            if !complete, content < end, text[content..<end].allSatisfy({ $0 == UInt8(ascii: "`") }) { return (start, true) }
            return (max(words(text, from: start, wanted: wanted, end: end, complete: complete), min(due, end)), false)
        }
        if content < end, text[content] == UInt8(ascii: "|") {
            // The line under a table's head, then rows; a row that takes its time shows cell by cell.
            if text[content..<end].allSatisfy({ "|-: ".utf8.contains($0) }) { return complete ? (end, true) : (start, true) }
            if complete, wanted >= end { return (end, false) }
            func bar(_ range: Range<Int>) -> Int? { range.first { text[$0] == UInt8(ascii: "|") && text[$0 - 1] != UInt8(ascii: "\\") } }
            var cell = content + 1, cut = start
            while let next = bar(cell..<end), next < due { cell = next + 1; cut = cell }
            // A long cell shows its beginning rather than nothing.
            guard due > cell else { return (cut, false) }
            let inner = inline(text, cut: min(due, end), body: cell, end: bar(cell..<end) ?? end, due: due, complete: bar(cell..<end) != nil || complete)
            return inner.end <= cell ? (cut, inner.hidden) : inner
        }
        let body = markers(text, from: content, to: end)
        if body == end, !complete { return (start, true) }
        let cut = max(words(text, from: start, wanted: wanted, end: end, complete: complete), min(due, end))
        if cut <= body { return (complete && body == end ? end : start, true) }
        let inner = inline(text, cut: cut, body: body, end: end, due: due, complete: complete)
        return inner.end <= body ? (start, inner.hidden) : inner
    }

    /// Moves `cut` out of signs that say something about the text around them.
    private static func inline(_ text: UnsafeBufferPointer<UInt8>, cut: Int, body: Int, end: Int, due: Int, complete: Bool) -> (end: Int, hidden: Bool) {
        var cut = cut, hidden = false
        for part in constructs(text, from: body, to: end, complete: complete) {
            switch part {
            case .link(_, let close, let after, let finished) where cut >= close && (cut < after || !finished):
                // Inside "](address)": nothing to read there.
                cut = finished ? after : close
                hidden = !finished
            case .bracket(let open, let after) where cut > open && cut < after:
                cut = after
            case .open(let open, let close) where cut > open:
                // "[" may become a link: it waits as long as the text may be behind, then its label reads as one.
                // A number in brackets hardly ever is a link, so it waits for the one sign after "]".
                let end = close ?? cut
                cut = due <= open || text[(open + 1)..<max(open + 1, end)].allSatisfy { (0x30...0x39).contains($0) } ? open : min(cut, end)
            default: break
            }
        }
        // "**" at the end: closing it is `closed`'s work, and whether it opens shows with the next character.
        if cut < end || !complete {
            let before = cut
            while cut > body, "*_~`\\".utf8.contains(text[cut - 1]) { cut -= 1 }
            if cut < before, before == end { hidden = true }
        }
        return (cut, hidden)
    }

    /// The last end of a word up to `wanted`. Half a word at the end of a line would jump to the next one when it grows.
    private static func words(_ text: UnsafeBufferPointer<UInt8>, from start: Int, wanted: Int, end: Int, complete: Bool) -> Int {
        if complete, wanted >= end { return end }
        var cut = min(wanted, end)
        while cut > start, text[cut - 1] != 0x20 && text[cut - 1] != 0x09 { cut -= 1 }
        return cut
    }

    /// Where the text of a line starts after "## ", "- ", "12. " or "> ". `to`: so far the line may be only a marker.
    private static func markers(_ text: UnsafeBufferPointer<UInt8>, from start: Int, to end: Int) -> Int {
        var index = start
        let digits = text[start..<end].prefix { (0x30...0x39).contains($0) }.count
        if digits > 0 {
            guard digits <= 3 else { return start }
            index += digits
            if index < end, text[index] == UInt8(ascii: ".") || text[index] == UInt8(ascii: ")") { index += 1 } else if index < end { return start }
        } else {
            index += text[start..<end].prefix { "-*_+#>~`".utf8.contains($0) }.count
            // "•" is three bytes long.
            if index == start, end - start >= 3, text[start] == 0xE2, text[start + 1] == 0x80, text[start + 2] == 0xA2 { index += 3 }
        }
        guard index > start, index < end else { return index == start ? start : end }
        // Without a space behind it the sign belongs to the text ("**bold**", "-5 °C"), except for a quote.
        guard text[index] == 0x20 || text[start] == UInt8(ascii: ">") else { return start }
        return text[index..<end].firstIndex { $0 != 0x20 } ?? end
    }

    private enum Construct {
        /// "[label](address)": `close` is its "]", `after` the character behind the address.
        case link(open: Int, close: Int, after: Int, finished: Bool)
        /// "[1]": brackets that stay brackets.
        case bracket(open: Int, after: Int)
        /// "[" without its "]" yet, or (`close`) without the character behind it that decides.
        case open(Int, close: Int?)
    }

    private static func constructs(_ text: UnsafeBufferPointer<UInt8>, from start: Int, to end: Int, complete: Bool) -> [Construct] {
        var found: [Construct] = [], index = start
        while index < end {
            switch text[index] {
            case UInt8(ascii: "\\"): index += 2
            case UInt8(ascii: "`"):
                let ticks = text[index..<end].prefix { $0 == UInt8(ascii: "`") }.count
                var close = index + ticks
                while close < end, !(text[close] == UInt8(ascii: "`") && text[close..<end].prefix { $0 == UInt8(ascii: "`") }.count == ticks) {
                    close += max(1, text[close..<end].prefix { $0 == UInt8(ascii: "`") }.count)
                }
                index = close >= end && complete ? index + ticks : close + ticks
            case UInt8(ascii: "["):
                guard let close = text[index..<end].firstIndex(of: UInt8(ascii: "]")) else {
                    if !complete { found.append(.open(index, close: nil)) }
                    return found
                }
                if close + 1 < end, text[close + 1] == UInt8(ascii: "(") {
                    var depth = 0, after = close + 1
                    while after < end {
                        if text[after] == UInt8(ascii: "(") { depth += 1 } else if text[after] == UInt8(ascii: ")") { depth -= 1 }
                        after += 1
                        if depth == 0 { break }
                    }
                    if depth == 0 || !complete { found.append(.link(open: index, close: close, after: after, finished: depth == 0)) }
                    index = after
                } else {
                    found.append(close + 1 == end && !complete ? .open(index, close: close) : .bracket(open: index, after: close + 1))
                    index = close + 1
                }
            default: index += 1
            }
        }
        return found
    }

    /// The blocks still being typed as they will look: open bold, code and links closed, a table's head as a table.
    static func settled(_ open: [MarkdownBlock]) -> [MarkdownBlock] {
        guard let last = open.last else { return open }
        let rest = Array(open.dropLast())
        switch last {
        case .paragraph(let text):
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            if let head = lines.last, head.hasPrefix("|") {
                let cells = MarkdownLineState.cells(head)
                let before = lines.dropLast().joined(separator: "\n")
                return rest + (before.isEmpty ? [] : [.paragraph(before)]) + (cells.isEmpty ? [] : [.table(cells.map(closed), [])])
            }
            return rest + [.paragraph(closed(text))]
        case .heading(let level, let text): return rest + [.heading(level, closed(text))]
        case .quote(let text): return rest + [.quote(closed(text))]
        case .list(var items, let ordered):
            items[items.count - 1].text = closed(items[items.count - 1].text)
            return rest + [.list(items, ordered: ordered)]
        case .table(let header, var rows):
            if let cell = rows.last?.last { rows[rows.count - 1][rows[rows.count - 1].count - 1] = closed(cell) }
            return rest + [.table(header, rows)]
        case .code, .artifact, .rule: return open
        }
    }

    /// `text` with everything closed that is open at its end, so "**Haus" is bold already.
    static func closed(_ text: String) -> String {
        guard text.utf8.contains(where: { "*_~`[".utf8.contains($0) }) else { return text }
        let characters = Array(text)
        var open: [(sign: Character, length: Int, at: Int)] = [], index = 0
        func isSpace(_ index: Int) -> Bool { !characters.indices.contains(index) || characters[index].isWhitespace }
        func isWord(_ index: Int) -> Bool { characters.indices.contains(index) && (characters[index].isLetter || characters[index].isNumber) }
        while index < characters.count {
            let sign = characters[index]
            switch sign {
            case "\\": index += 2; continue
            case "`":
                let ticks = characters[index...].prefix { $0 == "`" }.count
                var close = index + ticks
                while close < characters.count, characters[close...].prefix(while: { $0 == "`" }).count != ticks {
                    close += max(1, characters[close...].prefix { $0 == "`" }.count)
                }
                if close >= characters.count { open.append(("`", ticks, index)); index = characters.count } else { index = close + ticks }
                continue
            case "[":
                if let close = characters[index...].firstIndex(of: "]") {
                    // The label is read on; an address behind it is not.
                    if close + 1 < characters.count, characters[close + 1] == "(", let end = characters[close...].firstIndex(of: ")") { index = end + 1; continue }
                } else { open.append(("[", 1, index)) }
            case "*", "_", "~":
                var length = characters[index...].prefix { $0 == sign }.count
                let next = index + length
                if !isSpace(index - 1) {
                    while length > 0, let match = open.lastIndex(where: { $0.sign == sign && $0.length <= length }) {
                        length -= open[match].length
                        open.removeSubrange(match...)
                    }
                }
                // A single sign inside a word is a sign ("5*3"), two are bold wherever they stand.
                if length > 0, !isSpace(next), length > 1 || !isWord(index - 1), sign != "~" || length == 2 { open.append((sign, min(length, 3), index)) }
                index = next
                continue
            default: break
            }
            index += 1
        }
        guard !open.isEmpty else { return text }
        var end = characters.count
        while end > 0, characters[end - 1].isWhitespace { end -= 1 }
        // An opening sign with nothing behind it yet is not shown.
        while let last = open.last, last.at + last.length >= end { end = min(end, last.at); open.removeLast() }
        while end > 0, characters[end - 1].isWhitespace { end -= 1 }
        return String(characters[..<end]) + open.reversed().map { $0.sign == "[" ? "](\(pendingLink))" : String(repeating: $0.sign, count: $0.length) }.joined()
    }
}
