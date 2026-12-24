import CryptoKit
import Foundation

/// The random key of the digests. It never leaves this Mac and does not lie beside the counts.
public protocol LearnedQuestionKey: Sendable {
    /// `nil`: there is none yet. Throws when there is one that can't be read now.
    func read() throws -> Data?
    func save(_ key: Data) throws
    func delete() throws
}

/// In the Keychain, for this Mac only; never shows a dialog.
public struct KeychainQuestionKey: LearnedQuestionKey {
    static let service = "de.pippa.learned-questions"
    static let id = UUID(uuidString: "6B1F7B0E-3C55-4B0A-9D67-0F7B52D1A9C4")!

    public init() {}

    public func read() throws -> Data? {
        guard try ModelCredentialStore.contains(Self.id, service: Self.service) else { return nil }
        guard let text = try ModelCredentialStore.readWithoutPrompt(Self.id, service: Self.service), let key = Data(base64Encoded: text)
        else { throw InferenceError.missingCredential }
        return key
    }

    public func save(_ key: Data) throws {
        try ModelCredentialStore.save(key.base64EncodedString(), for: Self.id, label: "Pippa", service: Self.service)
    }

    public func delete() throws { try ModelCredentialStore.delete(Self.id, service: Self.service) }
}

/// Lives only as long as this process: for checks and pictures.
public final class MemoryQuestionKey: LearnedQuestionKey, @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: Data?

    public init() {}
    public func read() throws -> Data? { lock.withLock { bytes } }
    public func save(_ key: Data) throws { lock.withLock { bytes = key } }
    public func delete() throws { lock.withLock { bytes = nil } }
}

/// Notices that the person asks the same thing on three separate days and offers once to make a routine of it. The file
/// holds keyed digests with days and times, never a word: `Proactivity/questions.json`. Not an actor, so that switching it
/// off has deleted the counts before it returns, whatever happens to Pippa next.
public final class LearnedQuestions: @unchecked Sendable {
    /// A routine to offer. The question lives only in memory, from the moment it was asked.
    public struct Offer: Sendable, Equatable {
        public let question: String
        public let schedule: ProactiveSchedule
        let digest: String
    }

    public static let daysNeeded = 3
    /// Four weeks: three Mondays count, three times in half a year don't.
    static let window = 28

    struct Ask: Codable, Equatable {
        /// `YYYY-MM-DD` and minutes since midnight, as the person's clock showed them.
        var day: String
        var minute: Int
    }

    private struct Book: Codable {
        var version = 1
        var questions: [String: [Ask]] = [:]
        /// Offered before, whatever the answer was: digests only, without a date.
        var settled: Set<String> = []
    }

    /// Guards everything below, the file included.
    private let lock = NSLock()
    public let file: URL
    private let keyStore: any LearnedQuestionKey
    public var usesKeychain: Bool { keyStore is KeychainQuestionKey }
    private var isOn: Bool
    private var book: Book?
    private var key: SymmetricKey?

    /// A run of checks or pictures never gets the person's Keychain or folder, whoever makes this and whatever else fails.
    public init(baseDirectory: URL, key: any LearnedQuestionKey, isOn: Bool) {
        let isPretend = CheckHome.isActive && key is KeychainQuestionKey
        let base = isPretend ? FileManager.default.temporaryDirectory.appendingPathComponent("pippa-check-questions-\(getpid())", isDirectory: true) : baseDirectory
        file = base.appendingPathComponent("Proactivity", isDirectory: true).appendingPathComponent("questions.json")
        keyStore = isPretend ? MemoryQuestionKey() : key
        self.isOn = isOn
    }

    /// Counts a question that opened a conversation. Returns an offer from the third day on, until one was shown.
    public func asked(_ question: String, at now: Date, calendar: Calendar) async -> Offer? {
        lock.withLock { count(question, at: now, calendar: calendar) }
    }

    private func count(_ question: String, at now: Date, calendar: Calendar) -> Offer? {
        guard isOn, let text = QuestionDigest.countable(question), load(), let key, var book else { return nil }
        let digest = QuestionDigest.digest(text, key: key)
        guard !book.settled.contains(digest) else { return nil }
        book.questions = Self.recent(book.questions, now: now, calendar: calendar)
        let parts = calendar.dateComponents([.hour, .minute], from: now)
        let today = Ask(day: ProactiveMatterStore.dayKey(for: now, calendar: calendar), minute: (parts.hour ?? 0) * 60 + (parts.minute ?? 0))
        var asks = book.questions[digest] ?? []
        // Asked again on the same day: once is enough, and the first time is the one that says when it comes.
        if !asks.contains(where: { $0.day == today.day }) { asks.append(today) }
        book.questions[digest] = asks
        guard save(book), asks.count >= Self.daysNeeded else { return nil }
        return Offer(question: question.trimmingCharacters(in: .whitespacesAndNewlines), schedule: Self.schedule(asks, calendar: calendar), digest: digest)
    }

    /// Call before an offer is shown: from now on this question is never offered again. `false`: that could not be
    /// written down, so don't show it.
    public func settle(_ offer: Offer) async -> Bool {
        lock.withLock {
            guard isOn, load(), var book else { return false }
            book.questions[offer.digest] = nil
            book.settled.insert(offer.digest)
            return save(book)
        }
    }

    /// At launch and at midnight: what is older than four weeks goes, also when nothing is asked any more.
    public func tidy(now: Date, calendar: Calendar) async {
        lock.withLock {
            guard FileManager.default.fileExists(atPath: file.path) else { return }
            if !isOn { return clear() }
            guard load(), var book else { return }
            book.questions = Self.recent(book.questions, now: now, calendar: calendar)
            if book.questions != self.book?.questions { _ = save(book) }
        }
    }

    /// Off deletes every count, day and time. What was already offered stays as bare digests, because a no stays a no;
    /// without any, the file and its key go too.
    public func setOn(_ on: Bool) {
        lock.withLock {
            isOn = on
            if !on { clear() }
        }
    }

    /// Without the key: a locked Keychain must not keep the counts alive. A file that can't be read now, or that this Pippa
    /// doesn't understand, is left alone: `tidy` tries again.
    private func clear() {
        book = nil
        guard case .book(var kept) = stored() else { return }
        if kept.settled.isEmpty {
            try? FileManager.default.removeItem(at: file)
            try? keyStore.delete()
            key = nil
        } else if !kept.questions.isEmpty {
            kept.questions = [:]
            _ = save(kept)
        }
    }

    // MARK: The usual time

    /// When the question usually comes: the middle of its times, to the quarter hour, on the days it came.
    static func schedule(_ asks: [Ask], calendar: Calendar) -> ProactiveSchedule {
        let minutes = asks.map(\.minute).sorted()
        // The clock is a circle: 23:50 and 0:10 are close. Start after the widest gap, so the middle isn't noon.
        let gaps = minutes.indices.map { index in
            index == 0 ? minutes[0] + 1440 - minutes[minutes.count - 1] : minutes[index] - minutes[index - 1]
        }
        let start = gaps.indices.max { gaps[$0] < gaps[$1] } ?? 0
        let turned = minutes[start...].map { $0 } + minutes[..<start].map { $0 + 1440 }
        let quarter = (turned[turned.count / 2] + 7) / 15 * 15 % 1440
        let weekdays = Set(asks.compactMap { weekday($0.day, calendar) })
        if weekdays.count == 1, let only = weekdays.first { return .weekly(weekdays: [only], hour: quarter / 60, minute: quarter % 60) }
        if weekdays.isSubset(of: Set(ProactiveSchedule.workWeek)) { return .weekdays(hour: quarter / 60, minute: quarter % 60) }
        return .daily(hour: quarter / 60, minute: quarter % 60)
    }

    // MARK: The file

    private static func date(_ day: String, _ calendar: Calendar) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }

    private static func weekday(_ day: String, _ calendar: Calendar) -> Int? {
        date(day, calendar).map { calendar.component(.weekday, from: $0) }
    }

    /// Drops what is older than the window, and days still to come (the clock was wrong).
    private static func recent(_ questions: [String: [Ask]], now: Date, calendar: Calendar) -> [String: [Ask]] {
        let oldest = calendar.date(byAdding: .day, value: -window, to: now) ?? now
        let first = ProactiveMatterStore.dayKey(for: oldest, calendar: calendar), last = ProactiveMatterStore.dayKey(for: now, calendar: calendar)
        return questions.mapValues { $0.filter { $0.day > first && $0.day <= last } }.filter { !$0.value.isEmpty }
    }

    private enum Stored {
        case nothing, book(Book)
        /// No book at all: starts over with the next question.
        case broken
        /// Can't be read now, or a newer Pippa wrote it: nobody overwrites or deletes it.
        case handsOff
    }

    private func stored() -> Stored {
        struct Header: Decodable { let version: Int }
        guard FileManager.default.fileExists(atPath: file.path) else { return .nothing }
        guard let bytes = try? Data(contentsOf: file) else { return .handsOff }
        guard let header = try? JSONDecoder().decode(Header.self, from: bytes) else { return .broken }
        guard header.version == Book().version else { return .handsOff }
        return (try? JSONDecoder().decode(Book.self, from: bytes)).map(Stored.book) ?? .broken
    }

    /// The counts and their key. A key that can't be read now stops the counting, so nothing overwrites a no.
    private func load() -> Bool {
        if book != nil, key != nil { return true }
        let stored = stored()
        if case .handsOff = stored { return false }
        do {
            if let bytes = try keyStore.read(), bytes.count == 32 {
                key = SymmetricKey(data: bytes)
                if case .book(let read) = stored { book = read } else { book = Book() }
                return true
            }
            let fresh = SymmetricKey(size: .bits256)
            try keyStore.save(fresh.withUnsafeBytes { Data($0) })
            key = fresh
            // Without the old key the old codes mean nothing: they go now, not with the next question.
            return save(Book())
        } catch {
            DiagnosticsLog.shared.event("gewohnheiten-fehler", [:])
            return false
        }
    }

    private func save(_ next: Book) -> Bool {
        do {
            let folder = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(next).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            book = next
            return true
        } catch {
            DiagnosticsLog.shared.event("gewohnheiten-fehler", [:])
            return false
        }
    }
}
