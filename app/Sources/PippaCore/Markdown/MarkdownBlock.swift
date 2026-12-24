import Foundation

/// The answer's Markdown as blocks: paragraphs, headings, lists, quotes, code and tables. Small models write all of
/// these; inline-only parsing showed "## Überblick" and "- item" literally. Inline styling (bold, code spans, links)
/// stays inside each block's text.
public enum MarkdownBlock: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        public var text: String
        public var indent: Int
        /// An ordered item's number as written; `nil` for a bullet.
        public var number: Int?
        /// "- [ ]" or "- [x]": something to tick off.
        public var check: Check?
        public init(text: String, indent: Int, number: Int? = nil, check: Check? = nil) {
            self.text = text; self.indent = indent; self.number = number; self.check = check
        }
    }

    public struct Check: Equatable, Sendable {
        /// Its place among all the boxes of the text, from 0: how a tick finds its line again (`tick`).
        public var index: Int
        public var done: Bool
        public init(index: Int, done: Bool) { self.index = index; self.done = done }
    }

    case paragraph(String)
    case heading(Int, String)
    case list([Item], ordered: Bool)
    case quote(String)
    case code(String)
    /// A code fence marked `chart`, `svg`, `html` or `draft`: shown as a picture or a card.
    case artifact(Artifact)
    case table([String], [[String]])
    case rule

    /// The whole text at once. While an answer streams in, `MarkdownStream` gives the same blocks for less work.
    public static func parse(_ text: String) -> [MarkdownBlock] {
        var stream = MarkdownStream()
        stream.update(text)
        return stream.blocks
    }

    /// The text with one box ticked or cleared: a single character changes, so nothing else in it moves. `nil`: there is
    /// no such box.
    public static func tick(_ index: Int, done: Bool, in text: String) -> String? {
        var state = MarkdownLineState(), blocks: [MarkdownBlock] = []
        let lines = text.utf8.split(separator: 0x0A, omittingEmptySubsequences: false).map(Substring.init)
        var line = 0
        while line < lines.count {
            let before = state.checks
            let usedNext = state.take(lines[line], next: line + 1 < lines.count ? lines[line + 1] : nil, into: &blocks)
            if state.checks > before, before == index {
                guard let open = lines[line].firstIndex(of: "[") else { return nil }
                let box = text.index(after: open)
                return text.replacingCharacters(in: box...box, with: done ? "x" : " ")
            }
            line += usedNext ? 2 : 1
        }
        return nil
    }

    /// The text with another draft in the fence that is its block number `block`; `start` is where that fence begins, in
    /// characters. `nil`: there is no finished draft in that place.
    public static func replaceDraft(_ block: Int, with draft: String, in text: String) -> (text: String, start: Int)? {
        var state = MarkdownLineState(), blocks: [MarkdownBlock] = []
        let lines = text.utf8.split(separator: 0x0A, omittingEmptySubsequences: false).map(Substring.init)
        var line = 0, fence: Int?
        while line < lines.count {
            if !state.isInFence { fence = nil }
            let usedNext = state.take(lines[line], next: line + 1 < lines.count ? lines[line + 1] : nil, into: &blocks)
            if state.isInFence { fence = fence ?? line }
            else if let fence, blocks.count == block + 1 {
                guard case .artifact(let artifact) = blocks[block], artifact.kind == .draft else { return nil }
                // From right behind the word: the draft may begin on that line.
                guard let word = lines[fence].range(of: Artifact.Kind.draft.rawValue, options: .caseInsensitive) else { return nil }
                let start = lines[fence].startIndex, body = word.upperBound..<lines[line].startIndex
                return (text.replacingCharacters(in: body, with: draft.isEmpty ? "\n" : "\n" + draft + "\n"), text.distance(from: text.startIndex, to: start))
            }
            if blocks.count > block { return nil }
            line += usedNext ? 2 : 1
        }
        return nil
    }
}

/// What the parser carries from one line to the next: the paragraph or list being collected, or an open code fence or
/// table. Lines go in one at a time; a block leaves through `take` as soon as a line ends it.
struct MarkdownLineState: Sendable {
    private enum Mode: Sendable {
        case text
        /// `String`: the marks that close it, as many as opened it.
        case code([String], Artifact.Kind?, String)
        case table([String], [[String]])
    }

    private var mode = Mode.text
    private var paragraph: [String] = []
    private var items: [MarkdownBlock.Item] = []
    private var ordered = false
    /// Boxes to tick found so far.
    private(set) var checks = 0

    var isInFence: Bool { if case .code = mode { true } else { false } }

    /// A line starting with "|" may be a table head; only the line under it tells.
    func needsNextLine(_ raw: Substring) -> Bool {
        guard case .text = mode else { return false }
        return Self.trimmed(raw).hasPrefix("|")
    }

    /// Takes one line; `next` is the line after it, if there is one yet. Returns true when `next` was used up too
    /// (the separator under a table head).
    mutating func take(_ raw: Substring, next: Substring?, into blocks: inout [MarkdownBlock]) -> Bool {
        let line = Self.trimmed(raw)
        switch mode {
        case .code(var code, let kind, let fence):
            if line.hasPrefix(fence) {
                blocks.append(Self.fenced(code, kind, complete: true))
                mode = .text
            } else {
                code.append(String(raw))
                mode = .code(code, kind, fence)
            }
            return false
        case .table(let header, var rows):
            if line.hasPrefix("|") {
                // Let go of the state's copy first, or every row copies the table.
                mode = .text
                rows.append(Self.cells(line))
                mode = .table(header, rows)
                return false
            }
            blocks.append(.table(header, rows))
            mode = .text
        case .text:
            break
        }

        let indent = raw.prefix { $0 == " " || $0 == "\t" }.count / 2
        if line.isEmpty { flush(into: &blocks); return false }
        if line.hasPrefix("```") {
            flush(into: &blocks)
            let marks = line.prefix { $0 == "`" }, kind = Artifact.kind(fence: line)
            // Small models begin the text right behind the word: `draft Dear Ms Kim,` must not lose its first line.
            let rest = kind == .draft ? Self.trimmed(Self.trimmed(line.dropFirst(marks.count)).dropFirst(5)) : ""
            mode = .code(rest.isEmpty ? [] : [String(rest)], kind, String(marks))
            return false
        }
        if let level = Self.headingLevel(line) {
            flush(into: &blocks)
            blocks.append(.heading(level, String(Self.trimmed(line.drop { $0 == "#" }))))
            return false
        }
        if line == "---" || line == "***" || line == "___" {
            flush(into: &blocks)
            blocks.append(.rule)
            return false
        }
        if line.hasPrefix("|"), let next, Self.isTableSeparator(next) {
            flush(into: &blocks)
            mode = .table(Self.cells(line), [])
            return true
        }
        if line.hasPrefix(">") {
            flush(into: &blocks)
            blocks.append(.quote(String(Self.trimmed(line.dropFirst()))))
            return false
        }
        if let item = Self.bullet(line) {
            if !paragraph.isEmpty || (!items.isEmpty && ordered) { flush(into: &blocks) }
            ordered = false
            items.append(listItem(item, indent: indent, number: nil))
            return false
        }
        if let item = Self.numbered(line) {
            if !paragraph.isEmpty || (!items.isEmpty && !ordered) { flush(into: &blocks) }
            ordered = true
            items.append(listItem(item, indent: indent, number: Int(line.prefix { $0.isNumber })))
            return false
        }
        // A line right after a list item continues it.
        if !items.isEmpty, indent > 0 {
            items[items.count - 1].text += " " + line
            return false
        }
        if !items.isEmpty { flush(into: &blocks) }
        paragraph.append(String(line))
        return false
    }

    private mutating func listItem(_ text: Substring, indent: Int, number: Int?) -> MarkdownBlock.Item {
        let box = text.prefix(3)
        guard ["[ ]", "[x]", "[X]"].contains(box), text.count == 3 || text.dropFirst(3).first?.isWhitespace == true else {
            return .init(text: String(text), indent: indent, number: number)
        }
        defer { checks += 1 }
        return .init(text: String(Self.trimmed(text.dropFirst(3))), indent: indent, number: number, check: .init(index: checks, done: box != "[ ]"))
    }

    /// The end of the text: whatever is still open becomes a block.
    mutating func finish(into blocks: inout [MarkdownBlock]) {
        switch mode {
        case .code(let code, let kind, _): blocks.append(Self.fenced(code, kind, complete: false))
        case .table(let header, let rows): blocks.append(.table(header, rows))
        case .text: flush(into: &blocks)
        }
        mode = .text
    }

    private static func fenced(_ lines: [String], _ kind: Artifact.Kind?, complete: Bool) -> MarkdownBlock {
        let source = lines.joined(separator: "\n")
        return kind.map { .artifact(Artifact(kind: $0, source: source, complete: complete)) } ?? .code(source)
    }

    private mutating func flush(into blocks: inout [MarkdownBlock]) {
        if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))); paragraph = [] }
        if !items.isEmpty { blocks.append(.list(items, ordered: ordered)); items = [] }
    }

    /// Spaces and tabs off both ends, without copying the line.
    static func trimmed(_ line: Substring) -> Substring {
        func blank(_ character: Character) -> Bool { character.isWhitespace && !character.isNewline }
        guard let first = line.firstIndex(where: { !blank($0) }), let last = line.lastIndex(where: { !blank($0) }) else {
            return line[line.endIndex...]
        }
        return line[first...last]
    }

    private static func headingLevel(_ line: Substring) -> Int? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        return hashes
    }

    private static func bullet(_ line: Substring) -> Substring? {
        for marker in ["- ", "* ", "• ", "+ "] where line.hasPrefix(marker) { return line.dropFirst(marker.count) }
        return nil
    }

    private static func numbered(_ line: Substring) -> Substring? {
        let digits = line.prefix(4).prefix { $0.isNumber }
        guard !digits.isEmpty, digits.count <= 3 else { return nil }
        let rest = line.dropFirst(digits.count)
        guard rest.hasPrefix(". ") || rest.hasPrefix(") ") else { return nil }
        return rest.dropFirst(2)
    }

    private static func isTableSeparator(_ line: Substring) -> Bool {
        let trimmed = Self.trimmed(line)
        return trimmed.hasPrefix("|") && trimmed.contains("-") && trimmed.allSatisfy { "|-: ".contains($0) }
    }

    private static func cells(_ line: Substring) -> [String] {
        // "\|" is a pipe inside a cell, not the end of it.
        let escaped = "\u{1A}"
        let text = line.contains("\\|") ? Substring(line.replacingOccurrences(of: "\\|", with: escaped)) : line
        var parts = text.split(separator: "|", omittingEmptySubsequences: false)
        if let first = parts.first, trimmed(first).isEmpty { parts.removeFirst() }
        if let last = parts.last, trimmed(last).isEmpty { parts.removeLast() }
        return parts.map { trimmed($0).replacingOccurrences(of: escaped, with: "|") }
    }
}
