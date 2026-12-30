import Foundation

/// Properties of every mail in a folder, in Mail's order. What was not asked for is empty.
public struct MailColumns: Sendable, Equatable {
    public enum Name: String, Sendable { case id, sender, subject, date, read }
    public var ids: [Int] = [], senders: [String] = [], subjects: [String] = [], dates: [Date?] = [], read: [Bool] = []
    public init() {}
}

public protocol MailHeaderSource: Sendable {
    func columns(_ wanted: [MailColumns.Name], account: String, folder: [String]) async throws -> MailColumns
    func rows(account: String, ids: [Int], folder: [String], headerOnly: Bool) async throws -> [MailSearchRow]
}

/// Who wrote what when, for one folder.
public struct MailHeaders: Sendable, Equatable {
    public struct Row: Sendable, Equatable { public var sender: String, subject: String, date: Date? }
    public var ids: [Int]
    public var rows: [Int: Row]

    /// The newest first, at most `limit`. As Mail compares: case and accents don't count.
    public func matching(_ query: String, limit: Int, where fits: (Int) -> Bool = { _ in true }) -> [(id: Int, row: Row)] {
        func has(_ text: String) -> Bool { query.isEmpty || text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        return Array(ids.compactMap { id in rows[id].flatMap { (has($0.subject) || has($0.sender)) && fits(id) ? (id: id, row: $0) : nil } }
            .sorted { ($0.row.date ?? .distantPast) > ($1.row.date ?? .distantPast) }.prefix(limit))
    }
}

/// The headers of whole folders, for searches Mail itself is too slow for. Measured with 64,455 mails: Mail needs over a
/// minute for each search and answers nothing else meanwhile, but hands over a whole column (all senders, all subjects)
/// in 2 to 8 seconds. So the columns are read once and Swift searches them. Afterwards only the ids are asked again
/// (2 seconds) and what is new. In memory only, never on disk.
public actor MailHeaderCache {
    static let shared = MailHeaderCache()
    /// Up to this many new mails are read one by one; more, and the columns are read again.
    public static let fewNew = 60
    /// From this many mails on, each column is a call of its own, so that other questions to Mail get in between.
    public static let manyMails = 5_000

    private struct Reading { var id = UUID(), task: Task<MailHeaders, Error>, waiting = 0 }
    private struct Key: Hashable { var account: String, folder: [String] }
    private var known: [Key: MailHeaders] = [:]
    private var reading: [Key: Reading] = [:]

    public init() {}

    /// The folder as it is now. Whoever asks while it is being read waits for the same answer.
    public func headers(_ source: any MailHeaderSource, account: String, folder: [String]) async throws -> MailHeaders {
        let key = Key(account: account, folder: folder)
        try Task.checkCancellation()
        // Detached: it belongs to everyone who waits, so stopping one answer (`MailReadScope`) does not stop it for the rest.
        let before = known[key]
        var mine = reading[key] ?? Reading(task: Task.detached { try await Self.read(source, account, folder, before: before) })
        mine.waiting += 1
        reading[key] = mine
        let id = mine.id
        let task = mine.task, now: MailHeaders
        do { now = try await withTaskCancellationHandler { try await task.value } onCancel: { Task { await self.leave(key, id) } } } catch {
            if reading[key]?.id == id { reading[key] = nil }
            throw error
        }
        if reading[key]?.id == id { reading[key] = nil; known[key] = now }
        try Task.checkCancellation()
        return now
    }

    /// The last one to leave ends the read.
    private func leave(_ key: Key, _ id: UUID) {
        guard var it = reading[key], it.id == id else { return }
        it.waiting -= 1
        reading[key] = it.waiting > 0 ? it : nil
        if it.waiting <= 0 { it.task.cancel() }
    }

    /// The newest matches in the folder as it is now, at most `limit`.
    public func search(_ source: any MailHeaderSource, account: String, folder: [String], query: String, readStatus: MailReadStatus, limit: Int) async throws -> [(id: Int, row: MailHeaders.Row)] {
        for _ in 0..<2 {
            let headers = try await headers(source, account: account, folder: folder)
            guard readStatus == .read || readStatus == .unread else { return headers.matching(query, limit: limit) }
            // Read status changes all the time, so it is asked each time; the same ids before and after tell whose it is.
            let now = try await source.columns([.read, .id], account: account, folder: folder)
            guard now.ids == headers.ids, now.read.count == now.ids.count else { continue }
            let kept = Set(zip(now.ids, now.read).filter { $1 == (readStatus == .read) }.map(\.0))
            return headers.matching(query, limit: limit) { kept.contains($0) }
        }
        throw MailAccountProblem.failed
    }

    private static func read(_ source: any MailHeaderSource, _ account: String, _ folder: [String], before: MailHeaders?) async throws -> MailHeaders {
        var ids = try await source.columns([.id], account: account, folder: folder).ids
        let new = ids.filter { before?.rows[$0] == nil }
        if new.isEmpty || (before != nil && new.count <= fewNew) {
            var rows = before?.rows ?? [:]
            if ids.count < rows.count + new.count { let here = Set(ids); rows = rows.filter { here.contains($0.key) } }
            if !new.isEmpty {
                for row in try await source.rows(account: account, ids: new, folder: folder, headerOnly: true) {
                    rows[row.id] = .init(sender: row.header.sender, subject: row.header.subject, date: row.date)
                }
            }
            // A new mail Mail said nothing about: the columns tell.
            if rows.count == ids.count { return MailHeaders(ids: ids, rows: rows) }
        }
        // A mail that arrives or goes between two columns would shift them against each other: then once more.
        for _ in 0..<2 {
            let all: MailColumns
            if ids.count < manyMails {
                all = try await source.columns([.sender, .subject, .date, .id], account: account, folder: folder)
            } else {
                var parts = MailColumns()
                parts.senders = try await source.columns([.sender], account: account, folder: folder).senders
                parts.subjects = try await source.columns([.subject], account: account, folder: folder).subjects
                parts.dates = try await source.columns([.date], account: account, folder: folder).dates
                parts.ids = try await source.columns([.id], account: account, folder: folder).ids
                all = parts
            }
            if all.ids == ids, all.senders.count == ids.count, all.subjects.count == ids.count, all.dates.count == ids.count {
                var rows: [Int: MailHeaders.Row] = [:]
                rows.reserveCapacity(ids.count)
                for (i, id) in ids.enumerated() { rows[id] = .init(sender: all.senders[i], subject: all.subjects[i], date: all.dates[i]) }
                return MailHeaders(ids: ids, rows: rows)
            }
            ids = all.ids
        }
        throw MailAccountProblem.failed
    }
}
