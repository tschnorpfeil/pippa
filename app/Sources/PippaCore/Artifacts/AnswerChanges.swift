import Foundation

/// What the person changed in an answer after it was written, for the AI that wrote it: it still has its own words.
public struct AnswerChanges: Equatable, Sendable {
    public var ticked: [String] = [], cleared: [String] = []
    /// The lines of a draft that are different now, as they were and as they are.
    public var drafts: [(subject: String, before: String, after: String)] = []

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
            // From the first line that differs to the last one.
            var a = was.source.components(separatedBy: "\n")[...], b = now.source.components(separatedBy: "\n")[...]
            while let x = a.first, x == b.first { a = a.dropFirst(); b = b.dropFirst() }
            while let x = a.last, x == b.last { a = a.dropLast(); b = b.dropLast() }
            drafts.append((DraftText(now.source).subject, a.joined(separator: "\n"), b.joined(separator: "\n")))
        }
    }

    public static func == (a: AnswerChanges, b: AnswerChanges) -> Bool {
        a.ticked == b.ticked && a.cleared == b.cleared && a.drafts.elementsEqual(b.drafts) { $0 == $1 }
    }

    /// Short, and every word of the person's or the answer's in quotes: it is told, not asked.
    public var notes: [String] {
        func quoted(_ text: String, _ most: Int) -> String {
            let cut = text.count > most ? String(text.prefix(most)) + "…" : text
            return (try? JSONEncoder.plain.encode(cut)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
        }
        func items(_ titles: [String]) -> String {
            titles.prefix(10).map { quoted($0, 80) }.joined(separator: ", ") + (titles.count > 10 ? " and \(titles.count - 10) more" : "")
        }
        return (ticked.isEmpty ? [] : ["ticked " + items(ticked)]) + (cleared.isEmpty ? [] : ["cleared the tick of " + items(cleared)])
            + drafts.map { "in the draft" + ($0.subject.isEmpty ? "" : " " + quoted($0.subject, 80)) + " changed " + quoted($0.before, 400) + " to " + quoted($0.after, 400) }
    }
}

private extension JSONEncoder {
    static var plain: JSONEncoder { let encoder = JSONEncoder(); encoder.outputFormatting = .withoutEscapingSlashes; return encoder }
}
