import Foundation

/// Something in an answer that can be worked with on its own: a chart, a drawing, a page, a table or a draft.
public struct AnswerArtifact: Equatable, Sendable {
    public enum Content: Equatable, Sendable {
        case picture(Artifact)
        case draft(Artifact)
        /// As written, with inline Markdown.
        case table(header: [String], rows: [[String]])
    }

    /// The place of its block in the answer (`MarkdownBlock.parse`).
    public var block: Int
    public var content: Content
    /// What it calls itself: a chart's title, a drawing's `<title>`, a page's first heading, a draft's subject; for a
    /// table the heading right above it.
    public var name: String
    /// The nearest heading above, for something that has no name of its own.
    public var heading: String

    public var title: String { name.isEmpty ? heading : name }

    public static func all(in text: String) -> [AnswerArtifact] { all(in: MarkdownBlock.parse(text)) }

    public static func all(in blocks: [MarkdownBlock]) -> [AnswerArtifact] {
        var found: [AnswerArtifact] = [], heading = ""
        for (index, block) in blocks.enumerated() {
            switch block {
            case .heading(_, let text): heading = InlineText.plain(text).trimmingCharacters(in: CharacterSet(charactersIn: ": "))
            case .table(let header, let rows):
                let above = index > 0 ? caption(blocks[index - 1]) : nil
                found.append(AnswerArtifact(block: index, content: .table(header: header, rows: rows), name: above ?? "", heading: heading))
                heading = ""
            case .artifact(let artifact):
                found.append(AnswerArtifact(block: index, content: artifact.kind == .draft ? .draft(artifact) : .picture(artifact),
                                            name: ownName(artifact), heading: heading))
                heading = ""
            default: break
            }
        }
        return found
    }

    /// A heading, or a line in bold used as one.
    private static func caption(_ block: MarkdownBlock) -> String? {
        switch block {
        case .heading(_, let text): return InlineText.plain(text).trimmingCharacters(in: CharacterSet(charactersIn: ": "))
        case .paragraph(let text) where !text.contains("\n") && text.count <= 120:
            let runs = InlineText.runs(text).filter { !$0.text.trimmingCharacters(in: CharacterSet(charactersIn: ": ")).isEmpty }
            guard !runs.isEmpty, runs.allSatisfy(\.bold) else { return nil }
            return runs.map(\.text).joined().trimmingCharacters(in: CharacterSet(charactersIn: ": "))
        default: return nil
        }
    }

    private static func ownName(_ artifact: Artifact) -> String {
        func first(_ pattern: String) -> String? {
            guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
                  let match = expression.firstMatch(in: artifact.source, range: NSRange(artifact.source.startIndex..., in: artifact.source)),
                  let range = Range(match.range(at: 1), in: artifact.source) else { return nil }
            var text = artifact.source[range].replacingOccurrences(of: "<[^>]*>", with: " ", options: .regularExpression)
            for (entity, character) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&nbsp;", " "), ("&amp;", "&")] {
                text = text.replacingOccurrences(of: entity, with: character)
            }
            text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return text.isEmpty ? nil : String(text.prefix(120))
        }
        switch artifact.kind {
        case .chart: return ChartSpec(json: artifact.source)?.title ?? ""
        case .svg: return first(#"<svg[^>]*>\s*<title[^>]*>(.*?)</title>"#) ?? ""
        case .html: return first(#"<title[^>]*>(.*?)</title>"#) ?? first(#"<h[1-3][^>]*>(.*?)</h[1-3]>"#) ?? ""
        case .draft: return DraftText(artifact.source).subject
        }
    }

    // MARK: Versions

    /// This one is `earlier` made again: the same kind under the same name, or a table that clearly goes on. When that is
    /// not sure, they are two different things.
    /// `key`: how words are compared, each worked out once where many tables are compared (`versions`).
    func continues(_ earlier: AnswerArtifact, key: (String) -> String) -> Bool {
        let same = !name.isEmpty && key(name) == key(earlier.name)
        switch (content, earlier.content) {
        case (.picture(let new), .picture(let old)): return new.kind == old.kind && same
        case (.draft(let new), .draft(let old)):
            guard same else { return false }
            let to = DraftText(new.source), before = DraftText(old.source)
            let person = [to.address ?? to.recipient, before.address ?? before.recipient].compactMap { $0.map(key) }
            // The same subject to somebody else is another email.
            return person.count < 2 || person[0] == person[1]
        case (.table(let header, let rows), .table(let oldHeader, let oldRows)):
            let columns = header.map(key), old = oldHeader.map(key)
            // Columns may come or go at the end, or in between, but not change places.
            let common = columns.filter(old.contains)
            guard let first = columns.first, first == old.first, common.count == min(columns.count, old.count),
                  common == old.filter(columns.contains), Set(columns).count == columns.count, Set(old).count == old.count else { return false }
            if same { return true }
            // Two names that differ are two tables, whatever they hold.
            guard name.isEmpty || earlier.name.isEmpty, common.count > 1 else { return false }
            func cells(_ row: [String], _ names: [String]) -> [String] {
                common.map { column in names.firstIndex(of: column).flatMap { $0 < row.count ? key(row[$0]) : nil } ?? "" }
            }
            let now = Set(rows.map { cells($0, columns) }), kept = oldRows.filter { now.contains(cells($0, old)) }.count
            return kept >= 2 && kept * 3 >= oldRows.count * 2
        default: return false
        }
    }

    private static func key(_ text: String) -> String {
        InlineText.plain(text).lowercased().split { !$0.isLetter && !$0.isNumber && !"%€$£+-,.".contains($0) }.joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ".,- "))
    }

    /// Where an artifact stands: in which answer, and which of its artifacts.
    public struct Place: Hashable, Sendable {
        public var answer: Int, item: Int
        public init(answer: Int, item: Int) { self.answer = answer; self.item = item }
    }

    /// The artifacts of a conversation's answers, each with its versions, oldest first. A later answer adds a version only
    /// where exactly one earlier artifact and one of its own belong together; never two things of the same answer.
    public static func versions(_ answers: [[AnswerArtifact]]) -> [[Place]] {
        var groups: [[Place]] = [], known: [String: String] = [:]
        func key(_ text: String) -> String {
            if let key = known[text] { return key }
            let key = Self.key(text)
            known[text] = key
            return key
        }
        for (answer, items) in answers.enumerated() {
            let candidates = items.map { item in
                groups.indices.filter { group in
                    let last = groups[group].last!
                    return last.answer < answer && item.continues(answers[last.answer][last.item], key: key)
                }
            }
            for item in items.indices {
                let place = Place(answer: answer, item: item)
                if candidates[item].count == 1, candidates.filter({ $0.contains(candidates[item][0]) }).count == 1 {
                    groups[candidates[item][0]].append(place)
                } else {
                    groups.append([place])
                }
            }
        }
        return groups
    }
}
