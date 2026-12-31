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
        /// A public web page (`TaskPage`).
        case page(String)
        /// Another task came to its end.
        case task(UUID)

        /// So many minutes before each appointment: then it enters the period that is read.
        public static func before(minutes: Int) -> Source {
            .tool("calendar_read", arguments: TaskStep.canonical(["period": CalendarRange.soon, "minutes": min(max(minutes, CalendarRange.soonMinutes.lowerBound), CalendarRange.soonMinutes.upperBound)]))
        }
        public var minutesBefore: Int? {
            guard case .tool("calendar_read", let arguments) = self, let values = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? [String: Any],
                  values["period"] as? String == CalendarRange.soon else { return nil }
            return values["minutes"] as? Int
        }
    }
    public var source: Source
    /// Also entries that were there before and now say something else, not only new ones.
    public var changes: Bool
    /// `false`: over after the first event.
    public var repeats: Bool
    /// Nothing starts after this moment.
    public var until: Date?
    /// Minutes between two looks at the source.
    public var every: Int { switch source { case .path: 1; case .page: 30; case .tool(let tool, _): tool.hasPrefix("mail") ? 15 : 5; case .time, .task: 15 } }

    public init(source: Source, changes: Bool = false, repeats: Bool, until: Date? = nil) {
        self.source = source; self.changes = changes; self.until = until
        if case .time(.once) = source { self.repeats = false } else { self.repeats = repeats }
    }
}

/// One entry of a source: what names it, and what it says.
public struct TaskEntry: Codable, Sendable, Equatable {
    public var id: String
    public var digest: String
    /// JSON of the entry, for the run it sets off. Words of others: Pi gets them as the answer of a tool, never as a message.
    public var content: String
    /// The answer was about this one thing, so only what it says can be new.
    var alone = false
    /// The day it is on, if it has one.
    var day: String?
    /// When it is over, if that is on the day the reading begins in the middle of.
    var ends: String?

    public init(id: String, digest: String, content: String) { self.id = id; self.digest = digest; self.content = content }

    private static let names = ["occurrence", "id", "message_id", "path"]
    /// Differ between two readings although nothing happened: a day's name ("Today") and names that hold for one answer only.
    private static let passing: Set<String> = ["label", "mail_ref"]
    /// What a person does with an entry does not make it another one.
    private static let handled: Set<String> = ["unread", "replied", "forwarded", "flagged"]

    static func reading(_ answer: String) -> TaskReading? {
        guard let value = (try? JSONSerialization.jsonObject(with: Data(answer.utf8))) as? [String: Any], value["error"] == nil,
              let data = value["data"] as? [String: Any], data["dataOmitted"] == nil else { return nil }
        guard name(data) == nil, let lists = lists(data) else {
            var entry = entry(data)
            entry.alone = true
            return TaskReading([entry])
        }
        func day(_ key: String) -> String? { ((data["range"] as? [String: Any])?[key] as? String).map { String($0.prefix(10)) } }
        let cut = value["truncated"] as? Bool == true || data["truncated"] as? Bool == true
        // A range that begins in the middle of a day tells only about what begins later that day.
        let start = ((data["range"] as? [String: Any])?["start"] as? String).map { String($0.prefix(16)) }
        let begins = start?.hasSuffix("T00:00") == true ? day("start") : start
        var entries = lists.flatMap(entries)
        // Of a series only the nearest days are there, and they move on: then it is one entry, however often it is listed.
        if data["series"] as? String == "nearest" { entries = entries.map(\.asSeries) }
        var listed = Set<String>()
        entries = entries.filter { listed.insert($0.id).inserted }
        return TaskReading(entries, cut: cut, horizon: day("end"), start: begins)
    }

    private var asSeries: TaskEntry {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(content.utf8))) as? [String: Any], object["recurring"] as? Bool == true else { return self }
        return Self.entry(object, series: true)
    }

    func marked(_ what: String, _ with: Any = true) -> TaskEntry {
        guard var value = (try? JSONSerialization.jsonObject(with: Data(content.utf8))) as? [String: Any] else { return self }
        value[what] = with
        var entry = self
        entry.content = TaskStep.canonical(value)
        return entry
    }

    /// An object without a name that holds a list of objects, such as a day with its appointments, is not an entry; they are.
    private static func entries(_ object: [String: Any]) -> [TaskEntry] {
        guard name(object) == nil, let lists = lists(object) else { return [entry(object)] }
        let shared = object.filter { !($0.value is [Any]) }
        return lists.flatMap { entries($0.merging(shared) { own, _ in own }) }
    }
    private static func lists(_ object: [String: Any]) -> [[String: Any]]? {
        let lists = object.keys.sorted().compactMap { object[$0] as? [[String: Any]] }
        return lists.isEmpty ? nil : lists.flatMap { $0 }
    }
    private static func name(_ object: [String: Any]) -> String? { names.lazy.compactMap { object[$0] as? String }.first { !$0.isEmpty } }
    /// Without a name of its own an entry is named by what it says.
    private static func entry(_ object: [String: Any], series: Bool = false) -> TaskEntry {
        var said = object.filter { !passing.contains($0.key) }
        // A longer appointment is listed on the first day that is asked for, in other words once it has begun.
        let day = object["date"] as? String, starts = object["starts"] as? String
        if starts != nil { for key in ["date", "time", "span"] { said[key] = nil } } else { said["ends"] = nil }
        if series { for key in ["date", "starts", "ends"] { said[key] = nil } }
        said = said.filter { !handled.contains($0.key) }
        var id = name(object) ?? TaskStep.digest(TaskStep.canonical(said))
        // Each day of a series is an appointment of its own.
        if object["recurring"] as? Bool == true, object["occurrence"] == nil, !series, let first = starts.map({ String($0.prefix(10)) }) ?? day { id += " " + first }
        var entry = TaskEntry(id: id, digest: TaskStep.digest(TaskStep.canonical(said)), content: TaskStep.canonical(object))
        entry.day = series ? nil : day
        entry.ends = object["ends"] as? String ?? (object["allDay"] as? Bool == true ? day.map { $0 + "T24:00" } : nil)
        return entry
    }

    /// The files of a folder, or one file, by path, size and time. Hidden ones and ones still being written stay out.
    static func files(at path: String, now: Date = Date()) -> [TaskEntry]? {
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

/// One look at a source.
public struct TaskReading: Sendable, Equatable, ExpressibleByArrayLiteral {
    public var entries: [TaskEntry]
    /// The list was cut: behind entries seen before, an unknown one is old and only moved up.
    var cut = false
    /// The first day the answer no longer covers. A day that only now came into view brings nothing new with it.
    var horizon: String?
    /// The first day it covers from its beginning.
    var start: String?

    init(_ entries: [TaskEntry], cut: Bool = false, horizon: String? = nil, start: String? = nil) { self.entries = entries; self.cut = cut; self.horizon = horizon; self.start = start }
    public init(arrayLiteral elements: TaskEntry...) { self.init(elements) }
    /// A reader's answer: the objects in the lists under `data`, or `data` itself if it is one thing. `nil`: it did not
    /// read, so nothing can be said about what is new.
    public init?(answer: String) { guard let reading = TaskEntry.reading(answer) else { return nil }; self = reading }
    public init?(path: String, now: Date = Date()) { guard let files = TaskEntry.files(at: path, now: now) else { return nil }; self.init(files) }
}

/// Where a trigger stands. Saved together with the run it starts, so that no event is lost between the two or counted twice.
public struct TaskWatch: Codable, Sendable, Equatable {
    /// What each entry said when it was last seen. `nil`: the source was not read yet; its first reading starts nothing.
    public internal(set) var seen: [String: String]?
    /// The order entries came in, so that the oldest are forgotten first.
    var order: [String] = []
    /// How far the last reading looked (`TaskReading.horizon`).
    var horizon: String?
    /// What the last reading of a calendar held, by day: an appointment that is gone from a day still in view was called off.
    var dated: [TaskEntry]?
    /// The last reading that worked.
    public internal(set) var read: Date?
    /// The next look, or the next time.
    public internal(set) var next: Date?
    /// Readings in a row that failed.
    public internal(set) var failures = 0
    /// The person holds it.
    public internal(set) var paused = false
    /// Another one after every change: a reading that was asked before it counts for nothing.
    var mark = UUID()
    static let kept = 5000
    public init() {}
    /// For sample windows.
    public static func sample(next: Date? = nil, failures: Int = 0, paused: Bool = false) -> TaskWatch {
        var watch = TaskWatch()
        watch.next = next; watch.failures = failures; watch.paused = paused; watch.seen = [:]
        return watch
    }

    /// Takes in a reading and says what is new in it.
    public mutating func take(_ reading: TaskReading, changes: Bool) -> [TaskEntry] {
        let entries = reading.entries, before = horizon
        let first = seen == nil
        var known = seen ?? [:]
        let lastKnown = entries.lastIndex { known[$0.id] != nil } ?? entries.count
        let news = entries.enumerated().filter { index, entry in
            let cameIntoView = if let before, let day = entry.day { day >= before } else { false }
            guard let said = known[entry.id] else { return (!reading.cut || index < lastKnown) && !cameIntoView }
            return (changes || entry.alone) && said != entry.digest
        }.map { _, entry in
            // An appointment that was moved also says where it stood.
            guard known[entry.id] != nil, let was = dated?.first(where: { $0.id == entry.id }), let old = try? JSONSerialization.jsonObject(with: Data(was.content.utf8)) else { return entry }
            return entry.marked("was", old)
        }
        for entry in entries {
            if known.updateValue(entry.digest, forKey: entry.id) == nil { order.append(entry.id) }
        }
        if order.count > Self.kept {
            // Never one that is there right now: it would be new again next time.
            let present = Set(entries.map(\.id)), drop = Set(order.filter { !present.contains($0) }.prefix(order.count - Self.kept))
            order.removeAll { drop.contains($0) }
            for id in drop { known[id] = nil }
        }
        var gone: [TaskEntry] = []
        if let start = reading.start, let end = reading.horizon {
            let present = Set(entries.map(\.id))
            if changes, !reading.cut { gone = (dated ?? []).filter { !present.contains($0.id) && ($0.ends ?? $0.day ?? "") >= start && ($0.day ?? "") < end } }
            for entry in gone { known[entry.id] = nil }
            order.removeAll { known[$0] == nil }
            dated = entries.filter { $0.day != nil }
        }
        seen = known
        if let end = reading.horizon { horizon = end }
        return first ? [] : news + gone.map { $0.marked("no_longer_there") }
    }
}
