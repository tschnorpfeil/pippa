import Foundation
import PippaCore

/// A folder whose mails can change while its columns are read.
private actor StubFolder: MailHeaderSource {
    var mails: [Int], asked: [String] = [], arrivesDuringRead: Int?, unread: Set<Int> = [], silent = false, held = false
    init(_ mails: [Int]) { self.mails = mails }
    func set(_ mails: [Int]) { self.mails = mails; asked = [] }
    func keepUnread(_ id: Int, arriving new: Int) { unread = [id]; arrivesDuringRead = new }
    func goSilent() { silent = true }
    func hold(_ on: Bool) { held = on }
    func arrive(_ id: Int) { arrivesDuringRead = id }
    func columns(_ wanted: [MailColumns.Name], account: String, folder: [String]) async throws -> MailColumns {
        while held { try await Task.sleep(for: .milliseconds(2)) }
        var all = MailColumns()
        for name in wanted {
            asked.append(name.rawValue)
            switch name {
            case .id: all.ids = mails
            case .sender:
                all.senders = mails.map { "Person \($0) <p\($0)@example.test>" }
                if let id = arrivesDuringRead { mails = [id] + mails.dropLast(); arrivesDuringRead = nil }
            case .subject: all.subjects = mails.map { "Größe \($0)" }
            case .date: all.dates = mails.map { Date(timeIntervalSince1970: Double($0)) }
            case .read:
                all.read = mails.map { !unread.contains($0) }
                if let id = arrivesDuringRead { mails = [id] + mails.dropLast(); arrivesDuringRead = nil }
            }
        }
        return all
    }
    func rows(account: String, ids: [Int], folder: [String], headerOnly: Bool) -> [MailSearchRow] {
        asked.append("rows \(ids.count)")
        return silent ? [] : ids.map { MailSearchRow(id: $0, date: Date(timeIntervalSince1970: Double($0)), header: MailHeader(subject: "Größe \($0)", sender: "Person \($0) <p\($0)@example.test>", date: nil, mailbox: "", preview: "")) }
    }
}

func runMailHeaderChecks() async {
    func fits(_ headers: MailHeaders, _ ids: [Int]) -> Bool {
        headers.ids == ids && headers.rows.count == ids.count && ids.allSatisfy { headers.rows[$0]?.subject == "Größe \($0)" && headers.rows[$0]?.sender.hasPrefix("Person \($0) ") == true }
    }
    await checkAsync("Mail headers: read once, then only what is new; what is gone goes, and the newest match comes first") {
        for size in [30, MailHeaderCache.manyMails] {
            let folder = StubFolder(Array(1...size)), cache = MailHeaderCache()
            guard let first = try? await cache.headers(folder, account: "a", folder: ["Archive"]), fits(first, Array(1...size)),
                  first.matching("GROßE", limit: 2).map(\.id) == [size, size - 1] else { return false }
            let now = [size + 1] + Array(2...size)
            await folder.set(now)
            guard let next = try? await cache.headers(folder, account: "a", folder: ["Archive"]), fits(next, now), await folder.asked == ["id", "rows 1"] else { return false }
        }
        return true
    }
    await checkAsync("Mail headers: a new mail Mail does not describe is read with the columns, never left out") {
        let folder = StubFolder([1, 2]), cache = MailHeaderCache()
        _ = try? await cache.headers(folder, account: "a", folder: ["Archive"])
        await folder.set([3, 1, 2]); await folder.goSilent()
        guard let now = try? await cache.headers(folder, account: "a", folder: ["Archive"]) else { return false }
        return fits(now, [3, 1, 2])
    }
    await checkAsync("Mail headers: a mail arriving while read status is asked gives no mail another's status") {
        let folder = StubFolder([1, 2, 3]), cache = MailHeaderCache()
        _ = try? await cache.headers(folder, account: "a", folder: ["Archive"])
        await folder.keepUnread(2, arriving: 4)
        return (try? await cache.search(folder, account: "a", folder: ["Archive"], query: "", readStatus: .unread, limit: 9))?.map(\.id) == [2]
    }
    await checkAsync("Mail headers: one who stops waiting ends the read only when nobody else waits") {
        let folder = StubFolder([1, 2]), cache = MailHeaderCache()
        func ask() -> Task<MailHeaders, Error> { Task { try await cache.headers(folder, account: "a", folder: ["Archive"]) } }
        await folder.hold(true)
        let first = ask(), second = ask()
        try? await Task.sleep(for: .milliseconds(30))
        first.cancel()
        try? await Task.sleep(for: .milliseconds(30))
        await folder.hold(false)
        guard let kept = try? await second.value, fits(kept, [1, 2]) else { return false }
        await folder.hold(true)
        let alone = ask()
        try? await Task.sleep(for: .milliseconds(30))
        alone.cancel()
        guard case .failure = await alone.result else { return false }
        await folder.hold(false)
        return true
    }
    await checkAsync("Mail headers: a mail that arrives between two columns gives no mail another's sender") {
        for size in [30, MailHeaderCache.manyMails] {
            let folder = StubFolder(Array(1...size))
            await folder.arrive(size + 1)
            guard let headers = try? await MailHeaderCache().headers(folder, account: "a", folder: ["Archive"]), fits(headers, [size + 1] + Array(1..<size)) else { return false }
        }
        return true
    }
}
