import Foundation
import PDFKit

/// The files `search_files` found, as a card: built from the tool's own result, with the matching passage Pippa reads
/// from the file herself (never from the model's text, and nothing more for the model to read).
public struct FileSearchCard: Codable, Sendable, Equatable {
    public struct Item: Codable, Sendable, Equatable {
        public var path: String
        public var folder: String
        public var modified: Date?
        public var passage: String?
        public init(path: String, folder: String, modified: Date? = nil, passage: String? = nil) {
            self.path = path; self.folder = folder; self.modified = modified; self.passage = passage
        }
        public var url: URL { URL(fileURLWithPath: path) }
    }
    /// The word stems to mark, from the tool's query.
    public var words: [String]
    public var items: [Item]
    public var total: Int
    /// How many of the first items the answer names (they are shown first); 0: none or all.
    public var named: Int
    public init(words: [String], items: [Item], total: Int, named: Int = 0) {
        self.words = words; self.items = items; self.total = total; self.named = named
    }

    public static let maxItems = 20
    /// Found but not in the card: the tool lists only so many (and only as many as fit its result).
    public var unlisted: Int { max(0, total - items.count) }
    /// Passages are read for the first of these only.
    static let maxPassages = 12

    /// From the tool's JSON; `nil` when nothing was found (no card).
    public init?(result: String, home: URL = ExistingModels.realHome) {
        guard let json = (try? JSONSerialization.jsonObject(with: Data(result.utf8))) as? [String: Any],
              let files = json["files"] as? [[String: Any]] else { return nil }
        let words = Self.wordStems(json["query"] as? String ?? "")
        var items: [Item] = []
        let dates = ISO8601DateFormatter()
        for file in files.prefix(Self.maxItems) {
            guard let path = file["path"] as? String, path.hasPrefix("/") else { continue }
            items.append(Item(path: path, folder: FolderWords.folder(of: URL(fileURLWithPath: path), home: home),
                              modified: (file["modified"] as? String).flatMap(dates.date(from:))))
        }
        guard !items.isEmpty else { return nil }
        self.init(words: words, items: items, total: max(json["total"] as? Int ?? items.count, items.count))
    }

    /// Several searches of one answer become one card, each file once.
    public func merged(with other: FileSearchCard) -> FileSearchCard {
        var card = self
        var seen = Set(items.map(\.path))
        card.items += other.items.filter { seen.insert($0.path).inserted }
        card.words = Array(Set(words).union(other.words)).sorted()
        card.total = max(total, other.total, card.items.count)
        return card
    }

    /// When the answer names only some files, those come first (`named` of them); the rest stays behind them.
    public func focused(on answer: String) -> FileSearchCard {
        let text = answer.precomposedStringWithCanonicalMapping.lowercased()
        func isNamed(_ item: Item) -> Bool {
            let name = item.url.lastPathComponent.precomposedStringWithCanonicalMapping.lowercased()
            let base = (name as NSString).deletingPathExtension
            return text.contains(name) || (base.count >= 6 && text.contains(base))
        }
        let first = items.filter(isNamed), rest = items.filter { !isNamed($0) }
        var card = self
        card.items = first + rest
        card.named = rest.isEmpty ? 0 : first.count
        return card
    }

    /// The same stems search.mjs looks for, so what matched is what gets marked.
    public static func wordStems(_ query: String) -> [String] {
        query.split { !$0.isLetter && !$0.isNumber }.map { raw in
            let word = raw.lowercased()
            if word.contains(where: \.isNumber) { return word }
            if word.count >= 7, ["en", "es", "er"].contains(where: word.hasSuffix) { return String(word.dropLast(2)) }
            if word.count >= 6, word.hasSuffix("e") || word.hasSuffix("s") { return String(word.dropLast()) }
            return word
        }.filter { $0.count >= 2 }
    }

    // MARK: Passages

    /// Reads the passage around the first match of each of the first files. Off the main actor.
    public func withPassages() -> FileSearchCard {
        var card = self
        for index in card.items.indices.prefix(Self.maxPassages) where card.items[index].passage == nil {
            guard let text = Self.text(of: card.items[index].url) else { continue }
            card.items[index].passage = Self.passage(in: text, words: words)
        }
        return card
    }

    private static let textTypes: Set<String> = ["txt", "md", "markdown", "csv", "tsv", "log", "json", "xml", "html", "htm", "eml", "swift", "py", "js", "ts", "yml", "yaml", "tex", "ics", "vcf"]

    /// The start of a file's text; `nil` for what has none Pippa can read cheaply.
    static func text(of url: URL) -> String? {
        let ext = url.pathExtension.lowercased()
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .ubiquitousItemDownloadingStatusKey, .isRegularFileKey]),
              values.isRegularFile == true, let size = values.fileSize, size <= 20_000_000,
              // A file that is only in the cloud stays there.
              values.ubiquitousItemDownloadingStatus != .notDownloaded else { return nil }
        if ext == "pdf" {
            guard let document = PDFDocument(url: url), !document.isLocked else { return nil }
            var text = ""
            for index in 0..<min(document.pageCount, 10) where text.count < 100_000 { text += (document.page(at: index)?.string ?? "") + "\n" }
            return text
        }
        if ["docx", "doc", "rtf", "odt"].contains(ext) {
            return (try? NSAttributedStringReader.string(url)).map { String($0.prefix(100_000)) }
        }
        guard textTypes.contains(ext), let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 200_000), !data.contains(0) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// About 160 characters around the first word found, as one line.
    public static func passage(in text: String, words: [String]) -> String? {
        let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let hits = words.compactMap { flat.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) }
        guard let first = hits.min(by: { $0.lowerBound < $1.lowerBound }) else { return nil }
        var start = flat.index(first.lowerBound, offsetBy: -50, limitedBy: flat.startIndex) ?? flat.startIndex
        if start > flat.startIndex, let space = flat[start..<first.lowerBound].firstIndex(of: " ") { start = flat.index(after: space) }
        var end = flat.index(start, offsetBy: 160, limitedBy: flat.endIndex) ?? flat.endIndex
        if end < flat.endIndex, let space = flat[first.upperBound..<max(end, first.upperBound)].lastIndex(of: " ") { end = space }
        return (start > flat.startIndex ? "…" : "") + String(flat[start..<max(end, first.upperBound)]) + (end < flat.endIndex ? "…" : "")
    }
}
