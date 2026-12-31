import Foundation

/// What starts a task instead of the person: a time, or something new in a source. Waiting costs no model call: Swift
/// reads the source now and then and compares (docs/tasks.md).
public struct TaskTrigger: Codable, Sendable, Equatable {
    public enum Source: Codable, Sendable, Equatable {
        case time(ProactiveSchedule)
        /// Any tool that only reads, with fixed arguments (`TaskStep.canonical`). A reader added later is a source
        /// without further code, because every reader lists its entries under `data`.
        case tool(String, arguments: String)
        /// A folder, or one file.
        case path(String)
        /// Another task came to its end.
        case task(UUID)
    }
    public var source: Source
    /// Also entries that were there before and now say something else, not only new ones.
    public var changes: Bool
    /// `false`: over after the first event.
    public var repeats: Bool
    /// Nothing starts after this moment.
    public var until: Date?
    /// Minutes between two looks at the source.
    public var every: Int
    public static let everyRange = 5...1440

    public init(source: Source, changes: Bool = false, repeats: Bool, until: Date? = nil, every: Int = 15) {
        self.source = source; self.changes = changes; self.until = until
        self.every = min(max(every, Self.everyRange.lowerBound), Self.everyRange.upperBound)
        if case .time(.once) = source { self.repeats = false } else { self.repeats = repeats }
    }
}

/// One entry of a source: what names it, and what it says.
public struct TaskEntry: Codable, Sendable, Equatable {
    public var id: String
    public var digest: String
    /// JSON of the entry, for the run it sets off. Words of others: Pi gets them as the answer of a tool, never as a message.
    public var content: String

    public init(id: String, digest: String, content: String) { self.id = id; self.digest = digest; self.content = content }

    private static let names = ["id", "message_id", "path"]

    /// The entries of a reader's answer: every object in a list under `data`. `nil`: it did not read, so nothing can be said
    /// about what is new. An entry without a name of its own is named by what it says.
    public static func list(_ answer: String) -> [TaskEntry]? {
        guard let value = (try? JSONSerialization.jsonObject(with: Data(answer.utf8))) as? [String: Any], value["error"] == nil,
              let data = value["data"] as? [String: Any] else { return nil }
        let lists = data.keys.sorted().compactMap { data[$0] as? [[String: Any]] }
        // A reader of one thing, such as a document, is one entry.
        return (lists.isEmpty ? [data] : lists.flatMap { $0 }).map { entry in
            let content = TaskStep.canonical(entry), digest = TaskStep.digest(content)
            return TaskEntry(id: names.lazy.compactMap { entry[$0] as? String }.first { !$0.isEmpty } ?? digest, digest: digest, content: content)
        }
    }

    /// The files of a folder, or one file, by path, size and time. Hidden ones and ones still being written stay out.
    public static func files(at path: String, now: Date = Date()) -> [TaskEntry]? {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath), keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        guard let own = try? url.resourceValues(forKeys: keys) else { return nil }
        let urls = own.isDirectory == true ? try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles) : [url]
        return urls?.sorted { $0.path < $1.path }.compactMap { file in
            guard let values = try? file.resourceValues(forKeys: keys), let modified = values.contentModificationDate, now.timeIntervalSince(modified) >= 5,
                  !["download", "crdownload", "part", "tmp"].contains(file.pathExtension.lowercased()) else { return nil }
            let content = TaskStep.canonical(["path": file.path, "bytes": values.fileSize ?? 0])
            return TaskEntry(id: file.path, digest: TaskStep.digest("\(values.fileSize ?? 0) \(modified.timeIntervalSince1970)"), content: content)
        }
    }
}

/// Where a trigger stands. Saved together with the run it starts, so that no event is lost between the two or counted twice.
public struct TaskWatch: Codable, Sendable, Equatable {
    /// What each entry said when it was last seen. `nil`: the source was not read yet; its first reading starts nothing.
    public internal(set) var seen: [String: String]?
    /// The order entries came in, so that the oldest are forgotten first.
    var order: [String] = []
    /// The next look, or the next time.
    public internal(set) var next: Date?
    /// Readings in a row that failed.
    public internal(set) var failures = 0
    /// The person holds it.
    public internal(set) var paused = false
    static let kept = 5000

    /// Takes in a reading and says what is new in it.
    mutating func take(_ entries: [TaskEntry], changes: Bool) -> [TaskEntry] {
        let first = seen == nil
        var known = seen ?? [:]
        let news = entries.filter { entry in known[entry.id] == nil || changes && known[entry.id] != entry.digest }
        for entry in entries {
            if known.updateValue(entry.digest, forKey: entry.id) == nil { order.append(entry.id) }
        }
        if order.count > Self.kept {
            // Never one that is there right now: it would be new again next time.
            let present = Set(entries.map(\.id)), drop = Set(order.filter { !present.contains($0) }.prefix(order.count - Self.kept))
            order.removeAll { drop.contains($0) }
            for id in drop { known[id] = nil }
        }
        seen = known
        return first ? [] : news
    }
}
