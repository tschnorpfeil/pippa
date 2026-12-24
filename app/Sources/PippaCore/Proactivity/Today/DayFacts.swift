import EventKit
import Foundation

/// Where the day comes from. It can say what macOS has already allowed and read that; it has no way to ask for more.
public protocol DaySource: Sendable {
    func allows(_ integration: Integration) -> Bool
    /// Every occurrence that touches `interval`, from what this Mac holds; no account is asked for news.
    func events(in interval: DateInterval) async throws -> [CalendarEvent]
    /// Reminders not done and due before `dueBefore`.
    func reminders(dueBefore: Date) async throws -> [ReminderItem]
}

/// Calendar and Reminders through EventKit, on this Mac and off the main thread.
public final class SystemDaySource: DaySource, @unchecked Sendable {
    /// Far above a busy day, so nothing is cut before the lines are chosen.
    static let limit = 1000
    private let eventKit: EventKitBridge
    private let lock = NSLock()
    /// What macOS allowed at the last read.
    private var known: Set<Integration> = []
    /// Reads that have not come back.
    private var reading: Set<Integration> = []

    /// `standIn`: checks only, makes stores instead of the person's calendars.
    public init(standIn: (() -> EKEventStore)? = nil) { eventKit = EventKitBridge(standIn: standIn) }

    /// A store opened before Reminders was allowed stays blind to them, and one whose last read never came back may never
    /// answer again: both make room for a new one.
    private func begin(_ integration: Integration) {
        let allowed = Set([Integration.calendar, .reminders].filter(allows))
        lock.withLock {
            if !allowed.isSubset(of: known) && !known.isEmpty || reading.contains(integration) { eventKit.renew() }
            known = allowed
            reading.insert(integration)
        }
    }

    private func end(_ integration: Integration) { lock.withLock { _ = reading.remove(integration) } }

    public func allows(_ integration: Integration) -> Bool {
        integration != .mail && eventKit.access(integration) == .granted
    }

    public func events(in interval: DateInterval) async throws -> [CalendarEvent] {
        begin(.calendar)
        defer { end(.calendar) }
        // Waits for macOS on a thread of its own, so a calendar that hangs takes none from the rest of the app.
        return try await withCheckedThrowingContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { [eventKit] in
                done.resume(with: Result { try eventKit.read(interval, limit: Self.limit, refreshing: false).events })
            }
        }
    }

    public func reminders(dueBefore: Date) async throws -> [ReminderItem] {
        begin(.reminders)
        defer { end(.reminders) }
        return try await eventKit.openReminders(dueBefore: dueBefore, limit: Self.limit).items
    }
}

/// What is known of the day. "Not answered yet", "not allowed", "couldn't read" and "nothing there" stay apart: only a real
/// read may say that a day is free.
public struct DayFacts: Sendable, Equatable {
    public enum Read<Item: Sendable & Equatable>: Sendable, Equatable {
        case waiting
        case notAllowed
        case failed
        case items([Item])

        public var items: [Item] { if case .items(let found) = self { found } else { [] } }
    }

    /// What one source said, or that it said nothing.
    enum Answer: Sendable {
        case events(Read<CalendarEvent>), reminders(Read<ReminderItem>)
        static func waiting(_ kind: Integration) -> Answer { kind == .calendar ? .events(.waiting) : .reminders(.waiting) }
        static func failed(_ kind: Integration) -> Answer { kind == .calendar ? .events(.failed) : .reminders(.failed) }
    }

    public var events: Read<CalendarEvent>
    public var reminders: Read<ReminderItem>
    /// The day these facts are about; at midnight they are over.
    public var readAt: Date

    var isWaiting: Bool { events == .waiting || reminders == .waiting }
    /// The sources Try Again asks once more.
    var failed: [Integration] { (events == .failed ? [.calendar] : []) + (reminders == .failed ? [.reminders] : []) }

    public init(events: Read<CalendarEvent> = .notAllowed, reminders: Read<ReminderItem> = .notAllowed, readAt: Date) {
        self.events = events; self.reminders = reminders; self.readAt = readAt
    }

    mutating func put(_ answer: Answer) {
        switch answer {
        case .events(let read): events = read
        case .reminders(let read): reminders = read
        }
    }

    /// Asks one source about today and tomorrow.
    static func ask(_ kind: Integration, of source: any DaySource, now: Date, calendar: Calendar) async -> Answer {
        let today = calendar.startOfDay(for: now)
        func start(_ days: Int) -> Date { calendar.date(byAdding: .day, value: days, to: today) ?? today.addingTimeInterval(Double(days) * 86_400) }
        if kind == .calendar {
            guard source.allows(kind) else { return .events(.notAllowed) }
            return .events((try? await source.events(in: DateInterval(start: today, end: start(2)))).map(Read.items) ?? .failed)
        }
        guard source.allows(kind) else { return .reminders(.notAllowed) }
        return .reminders((try? await source.reminders(dueBefore: start(1))).map(Read.items) ?? .failed)
    }
}
