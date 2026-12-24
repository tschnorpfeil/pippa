import Foundation

/// What the person changed in an answer after it was written, for the AI that wrote it: it still has its own words.
public struct AnswerChanges: Equatable, Sendable {
    public struct Place: Equatable, Sendable { public var before: String, after: String }
    public struct Draft: Equatable, Sendable {
        public var subject: String
        /// Each on its own, with a few words of its line around it. `nil`: hardly a word is as it was.
        public var places: [Place]?
        public var now: String
    }

    public var ticked: [String] = [], cleared: [String] = []
    public var drafts: [Draft] = []

    public init(from old: String, to new: String) {
        guard old != new else { return }
        let before = MarkdownBlock.parse(old), after = MarkdownBlock.parse(new)
        func boxes(_ blocks: [MarkdownBlock]) -> [MarkdownBlock.Item] {
            blocks.flatMap { if case .list(let items, _) = $0 { items.filter { $0.check != nil } } else { [MarkdownBlock.Item]() } }
        }
        for (was, item) in zip(boxes(before), boxes(after)) where was.check?.done != item.check?.done {
            if item.check?.done == true { ticked.append(Checklist.title(item.text)) } else { cleared.append(Checklist.title(item.text)) }
        }
        for case (.artifact(let was), .artifact(let now)) in zip(before, after) where was.kind == .draft && now.kind == .draft && was.source != now.source {
            drafts.append(Draft(subject: DraftText(now.source).subject, places: Self.places(was.source, now.source), now: now.source))
        }
    }

    /// Word by word: what differs between the two.
    private static func places(_ old: String, _ new: String) -> [Place]? {
        /// Each word with the space behind it.
        func words(_ text: String) -> [Substring] {
            var words: [Substring] = [], start = text.startIndex
            for index in text.indices.dropFirst() where !text[index].isWhitespace && text[text.index(before: index)].isWhitespace {
                words.append(text[start..<index])
                start = index
            }
            return start < text.endIndex ? words + [text[start...]] : words
        }
        let a = words(old), b = words(new)
        let head = zip(a, b).prefix { $0 == $1 }.count
        let tail = zip(a.dropFirst(head).reversed(), b.dropFirst(head).reversed()).prefix { $0 == $1 }.count
        let was = a[head..<(a.count - tail)], now = b[head..<(b.count - tail)]
        // Comparing gets dear where nothing is alike, and then says nothing.
        guard was.count <= 600, now.count <= 600 else { return nil }
        var gone: Set<Int> = [], come: Set<Int> = []
        for change in Array(now).difference(from: Array(was)) {
            switch change {
            case .remove(let offset, _, _): gone.insert(head + offset)
            case .insert(let offset, _, _): come.insert(head + offset)
            }
        }
        var found: [(before: Range<Int>, after: Range<Int>)] = [], x = head, y = head
        while x < was.endIndex || y < now.endIndex {
            let from = (x, y)
            while x < was.endIndex, gone.contains(x) { x += 1 }
            while y < now.endIndex, come.contains(y) { y += 1 }
            if (x, y) == from { (x, y) = (x + 1, y + 1); continue }
            // Two that are only a word or two apart are one.
            if let last = found.last, from.0 - last.before.upperBound < 3 { found[found.count - 1] = (last.before.lowerBound..<x, last.after.lowerBound..<y) }
            else { found.append((from.0..<x, from.1..<y)) }
        }
        func shown(_ words: [Substring], _ range: Range<Int>) -> String {
            var start = range.lowerBound, end = range.upperBound
            while start > 0, range.lowerBound - start < 3, !words[start - 1].contains(where: \.isNewline) { start -= 1 }
            while end < words.count, end - range.upperBound < 3, end == 0 || !words[end - 1].contains(where: \.isNewline) { end += 1 }
            return words[start..<end].joined()
        }
        return found.map { place in
            let before = shown(a, place.before), after = shown(b, place.after)
            let bare = Place(before: before.trimmingCharacters(in: .whitespacesAndNewlines), after: after.trimmingCharacters(in: .whitespacesAndNewlines))
            return bare.before == bare.after ? Place(before: before, after: after) : bare
        }
    }

    /// Short, and every word of the person's or the answer's in quotes: it is told, not asked. What does not fit is counted,
    /// and the draft as it is now stands in for it.
    public var notes: [String] {
        func quoted(_ text: String, _ most: Int = .max) -> String {
            let cut = text.count > most ? String(text.prefix(most)) + "…" : text
            return (try? JSONEncoder.plain.encode(cut)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
        }
        func items(_ titles: [String]) -> String {
            titles.prefix(10).map { quoted($0, 80) }.joined(separator: ", ") + (titles.count > 10 ? " and \(titles.count - 10) more" : "")
        }
        func told(_ draft: Draft) -> String {
            var room = 1_200, fits: [String] = []
            for place in draft.places ?? [] {
                let change = "\(quoted(place.before)) to \(quoted(place.after))"
                guard change.count <= room else { break }
                room -= change.count
                fits.append(change)
            }
            let name = "in the draft" + (draft.subject.isEmpty ? "" : " " + quoted(draft.subject, 80))
            let more = draft.places.map { $0.count - fits.count }
            guard more != 0 else { return name + " changed " + fits.joined(separator: ", and ") }
            let rest = more.map { fits.isEmpty ? "\($0) places, more than fits here" : ", and \($0) more" } ?? "more than fits here"
            return name + " changed " + fits.joined(separator: ", and ") + rest + "; it now reads" + (draft.now.count > 8_000 ? " (its first 8000 characters) " : " ") + quoted(draft.now, 8_000)
        }
        return (ticked.isEmpty ? [] : ["ticked " + items(ticked)]) + (cleared.isEmpty ? [] : ["cleared the tick of " + items(cleared)]) + drafts.map(told)
    }
}

private extension JSONEncoder {
    static var plain: JSONEncoder { let encoder = JSONEncoder(); encoder.outputFormatting = .withoutEscapingSlashes; return encoder }
}
