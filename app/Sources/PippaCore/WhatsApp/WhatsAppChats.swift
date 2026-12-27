import Foundation
import SQLite3

/// The person's WhatsApp chats on this Mac, read from the folder they chose themselves (Settings → Permissions). WhatsApp has
/// no interface for this: Pippa reads the database its Mac app keeps, and never writes there. When an update of WhatsApp
/// changes it, reading fails with `.changed` instead of finding nothing.
public struct WhatsAppChats: Sendable {
    public static let folderName = "group.net.whatsapp.WhatsApp.shared"
    /// Where WhatsApp for Mac keeps its chats. macOS guards the folder until the person chooses it in the open panel.
    public static func usualFolder(home: URL = ExistingModels.realHome) -> URL {
        home.appendingPathComponent("Library/Group Containers/" + folderName, isDirectory: true)
    }

    public enum Problem: Error, Equatable {
        /// The folder is gone or macOS no longer lets Pippa in.
        case noAccess
        /// Not the tables this version of Pippa knows.
        case changed
        case busy
    }

    public struct Message: Sendable, Equatable {
        public var id: Int64
        public var chat: String
        public var isGroup: Bool
        /// `nil`: the person themselves.
        public var sender: String?
        public var date: Date
        public var text: String
        public var kind: Kind
        /// How many of the searched words are in it.
        public var matched = 0
    }

    public enum Kind: String, Sendable { case text, photo, video, voice, link, document, other }

    public struct Found: Sendable, Equatable {
        public var messages: [Message]
        public var total: Int
        /// `false`: a person was asked for and no chat or member has that name.
        public var knowsPerson = true
    }

    private let folder: @Sendable () throws -> URL

    public init(folder: URL) { self.folder = { folder } }
    /// The folder as the open panel gave it, saved as a bookmark: it also opens after Pippa starts again.
    public init(bookmark: Data) {
        folder = {
            var stale = false
            do { return try URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale) } catch { throw Problem.noAccess }
        }
    }

    /// Whether the chosen folder has chats Pippa can read.
    public func check() throws { _ = try open() }

    // MARK: Search

    /// Messages with at least one of `words`; those with more of them first, then the newest. `person`: the chat or the
    /// sender. No words: the newest messages.
    public func search(words: [String], person: String?, from: Date?, to: Date?, limit: Int) throws -> Found {
        let db = try open()
        let wanted = words.map(Self.fold).filter { !$0.isEmpty }, who = person.map(PersonName.init)
        var known = who == nil, total = 0, best: [Message] = []
        if let who { known = try db.names().contains(where: who.matches) }
        guard known else { return Found(messages: [], total: 0, knowsPerson: false) }
        // Best first; at the same number of words the newer one.
        func before(_ a: Message, _ b: Message) -> Bool { (a.matched, a.date, a.id) > (b.matched, b.date, b.id) }
        try db.messages(from: from, to: to) { message in
            var message = message
            if let who, !who.matches(message.chat), !(message.sender.map(who.matches) ?? false) { return }
            if !wanted.isEmpty {
                let text = Self.fold(message.text)
                message.matched = wanted.count { text.contains($0) }
                guard message.matched > 0 else { return }
            }
            total += 1
            if best.count == limit, let last = best.last, !before(message, last) { return }
            best.insert(message, at: best.firstIndex { before(message, $0) } ?? best.count)
            if best.count > limit { best.removeLast() }
        }
        return Found(messages: best, total: total)
    }

    /// The message and its neighbors in the same chat, oldest first. Empty: it is no longer there.
    public func around(_ id: Int64, neighbors: Int) throws -> [Message] { try open().around(id, neighbors: neighbors) }

    static func fold(_ text: String) -> String { text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil) }

    // MARK: Database

    private func open() throws -> Database {
        let file = try folder().appendingPathComponent("ChatStorage.sqlite")
        guard FileManager.default.isReadableFile(atPath: file.path) else { throw Problem.noAccess }
        return try Database(file)
    }

    /// One read-only connection. Nothing in WhatsApp's folder is created or changed: with a write-ahead log its shared
    /// memory is opened read-only; without one the file is complete and opened as it is.
    private final class Database {
        private var db: OpaquePointer?

        init(_ file: URL) throws {
            let log = (try? FileManager.default.attributesOfItem(atPath: file.path + "-wal"))?[.size] as? Int
            guard let path = file.path.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "/._-"))) else { throw Problem.noAccess }
            let complete = log == nil || (log == 0 && !FileManager.default.fileExists(atPath: file.path + "-shm"))
            let uri = "file:" + path + (complete ? "?mode=ro&immutable=1" : "?mode=ro&readonly_shm=1")
            guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
                let code = sqlite3_errcode(db)
                sqlite3_close(db); db = nil
                throw Self.problem(code)
            }
            sqlite3_busy_timeout(db, 3000)
            do {
                for (table, needed) in Self.columns {
                    var there = Set<String>()
                    try rows("SELECT name FROM pragma_table_info('\(table)')") { there.insert(Self.text($0, 0) ?? "") }
                    guard there.isSuperset(of: needed) else { throw Problem.changed }
                }
            } catch { sqlite3_close(db); db = nil; throw error }
        }

        deinit { sqlite3_close(db) }

        private static let columns: [String: Set<String>] = [
            "ZWAMESSAGE": ["Z_PK", "ZISFROMME", "ZMESSAGETYPE", "ZCHATSESSION", "ZGROUPMEMBER", "ZMEDIAITEM", "ZMESSAGEDATE", "ZTEXT"],
            "ZWACHATSESSION": ["Z_PK", "ZSESSIONTYPE", "ZHIDDEN", "ZREMOVED", "ZPARTNERNAME"],
            "ZWAGROUPMEMBER": ["Z_PK", "ZCHATSESSION", "ZCONTACTNAME", "ZFIRSTNAME", "ZMEMBERJID"],
            "ZWAMEDIAITEM": ["Z_PK", "ZTITLE"],
            "ZWAPROFILEPUSHNAME": ["ZJID", "ZPUSHNAME"],
        ]

        private static func problem(_ code: Int32) -> Problem {
            switch code & 0xff {
            case SQLITE_BUSY, SQLITE_LOCKED, SQLITE_PROTOCOL: .busy
            case SQLITE_CANTOPEN, SQLITE_PERM, SQLITE_AUTH, SQLITE_IOERR, SQLITE_READONLY: .noAccess
            default: .changed
            }
        }

        private static func text(_ row: OpaquePointer?, _ column: Int32) -> String? { sqlite3_column_text(row, column).map { String(cString: $0) } }

        private func rows(_ sql: String, _ values: [Double] = [], _ body: (OpaquePointer?) throws -> Void) throws {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw Self.problem(sqlite3_errcode(db)) }
            defer { sqlite3_finalize(statement) }
            for (i, value) in values.enumerated() { sqlite3_bind_double(statement, Int32(i + 1), value) }
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_ROW: try autoreleasepool { try body(statement) }
                case SQLITE_DONE: return
                default: throw Self.problem(sqlite3_errcode(db))
                }
            }
        }

        /// People and groups only: no status posts, channels, or chats the person hid or removed.
        private static let open = "s.ZSESSIONTYPE IN (0, 1) AND ifnull(s.ZHIDDEN, 0) = 0 AND ifnull(s.ZREMOVED, 0) = 0"
        private static let select = """
        SELECT m.Z_PK, s.ZPARTNERNAME, s.ZSESSIONTYPE, m.ZISFROMME, m.ZMESSAGEDATE, m.ZMESSAGETYPE, m.ZTEXT, i.ZTITLE,
               coalesce(nullif(g.ZCONTACTNAME, ''), nullif(p.ZPUSHNAME, ''), nullif(g.ZFIRSTNAME, ''))
        FROM ZWAMESSAGE m JOIN ZWACHATSESSION s ON s.Z_PK = m.ZCHATSESSION
        LEFT JOIN ZWAMEDIAITEM i ON i.Z_PK = m.ZMEDIAITEM
        LEFT JOIN ZWAGROUPMEMBER g ON g.Z_PK = m.ZGROUPMEMBER
        LEFT JOIN (SELECT ZJID, max(ZPUSHNAME) AS ZPUSHNAME FROM ZWAPROFILEPUSHNAME GROUP BY ZJID) p ON p.ZJID = g.ZMEMBERJID
        WHERE \(open) AND m.ZMESSAGEDATE IS NOT NULL
        """
        /// WhatsApp's own notices ("… joined"), and what was deleted.
        private static let spoken = " AND m.ZMESSAGETYPE NOT IN (6, 10, 14)"

        private static func message(_ row: OpaquePointer?) -> Message {
            let group = sqlite3_column_int(row, 2) == 1, mine = sqlite3_column_int(row, 3) == 1
            let chat = text(row, 1).map { WhatsAppChats.line($0) }.flatMap { $0.isEmpty ? nil : $0 } ?? "?"
            // A photo's or link's own words stand with the picture, not in the message.
            let words = text(row, 6) ?? "", title = text(row, 7) ?? ""
            let kind: Kind = switch sqlite3_column_int(row, 5) { case 0: .text; case 1: .photo; case 2: .video; case 3: .voice; case 7: .link; case 8: .document; default: .other }
            return Message(id: sqlite3_column_int64(row, 0), chat: chat, isGroup: group,
                           sender: mine ? nil : group ? text(row, 8).map { WhatsAppChats.line($0) }.flatMap { $0.isEmpty ? nil : $0 } ?? "?" : chat,
                           date: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(row, 4)),
                           text: words.contains(title) ? words : words.isEmpty ? title : words + "\n" + title, kind: kind)
        }

        func messages(from: Date?, to: Date?, _ body: (Message) throws -> Void) throws {
            try rows(Self.select + Self.spoken + " AND m.ZMESSAGEDATE >= ?1 AND m.ZMESSAGEDATE < ?2",
                     [from?.timeIntervalSinceReferenceDate ?? -.greatestFiniteMagnitude, to?.timeIntervalSinceReferenceDate ?? .greatestFiniteMagnitude]) { try body(Self.message($0)) }
        }

        func names() throws -> Set<String> {
            var names = Set<String>()
            try rows("""
            SELECT s.ZPARTNERNAME FROM ZWACHATSESSION s WHERE \(Self.open)
            UNION SELECT coalesce(nullif(g.ZCONTACTNAME, ''), nullif(p.ZPUSHNAME, ''), nullif(g.ZFIRSTNAME, ''))
            FROM ZWAGROUPMEMBER g JOIN ZWACHATSESSION s ON s.Z_PK = g.ZCHATSESSION LEFT JOIN ZWAPROFILEPUSHNAME p ON p.ZJID = g.ZMEMBERJID
            WHERE \(Self.open)
            """) { row in if let name = Self.text(row, 0), !name.isEmpty { names.insert(name) } }
            return names
        }

        func around(_ id: Int64, neighbors: Int) throws -> [Message] {
            var found: [Message] = []
            try rows(Self.select + Self.spoken + " AND m.Z_PK = ?1", [Double(id)]) { found.append(Self.message($0)) }
            guard let one = found.first else { return [] }
            for (sign, order) in [("<", "DESC"), (">", "ASC")] {
                try rows(Self.select + Self.spoken + """
                 AND m.ZCHATSESSION = (SELECT ZCHATSESSION FROM ZWAMESSAGE WHERE Z_PK = ?1)
                 AND (m.ZMESSAGEDATE, m.Z_PK) \(sign) (?2, ?1) ORDER BY m.ZMESSAGEDATE \(order), m.Z_PK \(order) LIMIT ?3
                """, [Double(id), one.date.timeIntervalSinceReferenceDate, Double(neighbors)]) { found.append(Self.message($0)) }
            }
            return found.sorted { ($0.date, $0.id) < ($1.date, $1.id) }
        }
    }

    static func line(_ text: String) -> String {
        // WhatsApp puts invisible direction marks around names.
        String(text.unicodeScalars.filter { !(0x200B...0x200F).contains($0.value) && !(0x202A...0x202E).contains($0.value) && !(0x2066...0x2069).contains($0.value) })
            .split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }
}

/// A person as asked for against a name in WhatsApp: every word begins a word of the name. "My mum" is saved under any of
/// the words families use.
struct PersonName {
    private let words: [Set<String>]

    private static let families: [Set<String>] = [
        ["mum", "mom", "mama", "mami", "mam", "mutti", "mutter", "mother", "mummy", "mommy"],
        ["dad", "daddy", "papa", "papi", "vati", "vater", "father"],
        ["oma", "omi", "grandma", "granny", "grossmutter", "grandmother"],
        ["opa", "opi", "grandpa", "grossvater", "grandfather"],
    ]
    private static let fillers: Set<String> = ["my", "mein", "meine", "meiner", "meinem", "meinen", "von", "the", "der", "die"]

    init(_ asked: String) {
        let all = Self.split(asked), kept = all.filter { !Self.fillers.contains($0) }
        words = (kept.isEmpty ? all : kept).map { word in Self.families.first { $0.contains(word) } ?? [word] }
    }

    func matches(_ name: String) -> Bool {
        let parts = Self.split(name)
        return !words.isEmpty && words.allSatisfy { choices in
            // A family word is the whole word: "Mam" is not "Mamadou".
            parts.contains { part in choices.count > 1 ? choices.contains(part) : choices.contains { part.hasPrefix($0) } }
        }
    }

    private static func split(_ text: String) -> [String] {
        WhatsAppChats.fold(text).replacingOccurrences(of: "ß", with: "ss").split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}
