import Foundation

/// What Pippa changed in a text file, as a card under the answer. Built from the file before (the kept copy) and after,
/// never from the model's arguments.
public struct FileChangeCard: Codable, Sendable, Equatable {
    /// The answer's run: Undo goes through its journal rows.
    public var run: UUID
    public var path: String
    public var folder: String
    public var diff: LineDiff
    /// The outcome of Undo ("removed", "changed", "failed"); `nil`: not tried.
    public var undo: String?
    public init(run: UUID, path: String, folder: String, diff: LineDiff, undo: String? = nil) {
        self.run = run; self.path = path; self.folder = folder; self.diff = diff; self.undo = undo
    }

    public var url: URL { URL(fileURLWithPath: path) }

    /// Larger files have no diff card (the run receipt still offers Undo).
    static let maxBytes = 1_500_000

    /// Cards for the changed text files of one answer's journal rows, one per file.
    public static func cards(run: UUID, rows: [RunAction]) -> [FileChangeCard] {
        var seen = Set<String>()
        // The newest row of a file: what Undo takes back first.
        return rows.reversed().compactMap { row -> FileChangeCard? in
            guard row.object.kind == "file.restore", row.state == .done, let path = row.object.fields["path"], let copy = row.object.fields["copy"],
                  seen.insert(path).inserted,
                  let before = text(copy), let after = text(path) else { return nil }
            let diff = LineDiff(before: before, after: after)
            guard diff.added + diff.removed > 0 else { return nil }
            return FileChangeCard(run: run, path: path, folder: FolderWords.folder(of: URL(fileURLWithPath: path)), diff: diff)
        }.reversed()
    }

    private static func text(_ path: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxBytes + 1), data.count <= maxBytes, !data.contains(0) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

/// Removed and added lines with their numbers, unchanged stretches folded, a long diff cut with a count.
public struct LineDiff: Codable, Sendable, Equatable {
    public struct Row: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable { case same, removed, added, folded }
        public var kind: Kind
        /// Line number before (removed, same) or after (added, same).
        public var before: Int?
        public var after: Int?
        public var text: String
        /// `folded`: how many unchanged lines it stands for.
        public var count: Int?
        public init(kind: Kind, before: Int? = nil, after: Int? = nil, text: String = "", count: Int? = nil) {
            self.kind = kind; self.before = before; self.after = after; self.text = text; self.count = count
        }
    }
    public var rows: [Row]
    public var added: Int
    public var removed: Int
    /// Changed lines not shown.
    public var cut: Int

    public static let context = 2
    public static let maxRows = 40
    static let maxLineLength = 400

    public init(before: String, after: String) {
        let old = Self.lines(before), new = Self.lines(after)
        var removedAt = Set<Int>(), addedAt = Set<Int>()
        // A very large file compares only between its common head and tail.
        var head = 0
        while head < old.count, head < new.count, old[head] == new[head] { head += 1 }
        var tail = 0
        while tail < old.count - head, tail < new.count - head, old[old.count - 1 - tail] == new[new.count - 1 - tail] { tail += 1 }
        let oldMiddle = Array(old[head..<(old.count - tail)]), newMiddle = Array(new[head..<(new.count - tail)])
        if oldMiddle.count + newMiddle.count <= 6_000 {
            for change in newMiddle.difference(from: oldMiddle) {
                switch change {
                case .remove(let offset, _, _): removedAt.insert(head + offset)
                case .insert(let offset, _, _): addedAt.insert(head + offset)
                }
            }
        } else {
            removedAt = Set(head..<(old.count - tail)); addedAt = Set(head..<(new.count - tail))
        }
        added = addedAt.count; removed = removedAt.count

        var all: [Row] = []
        var i = 0, j = 0
        while i < old.count || j < new.count {
            if i < old.count, removedAt.contains(i) { all.append(Row(kind: .removed, before: i + 1, text: Self.clip(old[i]))); i += 1 }
            else if j < new.count, addedAt.contains(j) { all.append(Row(kind: .added, after: j + 1, text: Self.clip(new[j]))); j += 1 }
            else if i < old.count, j < new.count { all.append(Row(kind: .same, before: i + 1, after: j + 1, text: Self.clip(new[j]))); i += 1; j += 1 }
            else { break }
        }
        // Fold what is further than `context` lines from a change.
        var near = [Bool](repeating: false, count: all.count)
        for (index, row) in all.enumerated() where row.kind != .same {
            for k in max(0, index - Self.context)...min(all.count - 1, index + Self.context) { near[k] = true }
        }
        var folded: [Row] = [], index = 0
        while index < all.count {
            if near[index] { folded.append(all[index]); index += 1; continue }
            var end = index
            while end < all.count, !near[end] { end += 1 }
            // One line alone is shown rather than folded away.
            if end - index == 1 { folded.append(all[index]) }
            else { folded.append(Row(kind: .folded, count: end - index)) }
            index = end
        }
        rows = Array(folded.prefix(Self.maxRows))
        cut = folded.dropFirst(Self.maxRows).filter { $0.kind == .added || $0.kind == .removed }.count
    }

    /// What is new and what is gone, as a person reads it: without empty lines and, in a list or a heading, without its
    /// marks. Where only the marks changed they stay, or nothing would seem to have changed.
    public var words: (new: [String], gone: [String]) {
        func texts(_ kind: Row.Kind, marks: Bool) -> [String] {
            rows.filter { $0.kind == kind }.map {
                (marks ? $0.text : $0.text.replacingOccurrences(of: #"^\s*(#{1,6}|[-*•])\s+"#, with: "", options: .regularExpression)).trimmingCharacters(in: .whitespaces)
            }.filter { !$0.isEmpty }
        }
        let new = texts(.added, marks: false), gone = texts(.removed, marks: false)
        return Set(new).isDisjoint(with: gone) ? (new, gone) : (texts(.added, marks: true), texts(.removed, marks: true))
    }

    private static func lines(_ text: String) -> [String] {
        var parts = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        if parts.last == "" { parts.removeLast() }
        return parts
    }

    private static func clip(_ line: String) -> String { line.count > maxLineLength ? String(line.prefix(maxLineLength)) + "…" : line }
}

/// A document `save_document` wrote, as a card under the answer.
public struct SavedDocumentCard: Codable, Sendable, Equatable {
    public var run: UUID
    public var path: String
    public var folder: String
    public var bytes: Int64
    public var pages: Int?
    public var rows: Int?
    public var undo: String?
    public init(run: UUID, path: String, folder: String, bytes: Int64, pages: Int? = nil, rows: Int? = nil, undo: String? = nil) {
        self.run = run; self.path = path; self.folder = folder; self.bytes = bytes; self.pages = pages; self.rows = rows; self.undo = undo
    }
    public var url: URL { URL(fileURLWithPath: path) }
}

/// A folder in plain words: "Downloads", "Documents › Tax", "iCloud Drive › Steuer".
public enum FolderWords {
    public static func folder(of file: URL, home: URL = ExistingModels.realHome) -> String {
        words(file.deletingLastPathComponent(), home: home)
    }

    public static func words(_ folder: URL, home: URL = ExistingModels.realHome) -> String {
        let path = folder.standardizedFileURL.path, root = home.standardizedFileURL.path
        guard path == root || path.hasPrefix(root + "/") else {
            return path.split(separator: "/").suffix(2).joined(separator: " › ")
        }
        var parts = path.dropFirst(root.count).split(separator: "/").map(String.init)
        var shown: [String] = []
        var at = home
        if parts.starts(with: ["Library", "Mobile Documents"]), parts.count >= 3 {
            let container = parts[2]
            at = home.appendingPathComponent("Library/Mobile Documents/\(container)")
            parts.removeFirst(3)
            shown = container == "com~apple~CloudDocs" ? ["iCloud Drive"] : ["iCloud Drive", container.split(separator: "~").last.map(String.init) ?? container]
            if container != "com~apple~CloudDocs", parts.first == "Documents" { parts.removeFirst(); at.appendPathComponent("Documents") }
        } else if parts.starts(with: ["Library", "CloudStorage"]), parts.count >= 3 {
            at = home.appendingPathComponent("Library/CloudStorage/\(parts[2])")
            shown = [String(parts[2].prefix { $0 != "-" })]
            parts.removeFirst(3)
        }
        for part in parts {
            at.appendPathComponent(part)
            // The system's own name ("Dokumente" for Documents) where the folder is there.
            let name = FileManager.default.displayName(atPath: at.path)
            shown.append(name.isEmpty ? part : name)
        }
        return shown.isEmpty ? L("Home folder", table: "Files") : shown.joined(separator: " › ")
    }
}
