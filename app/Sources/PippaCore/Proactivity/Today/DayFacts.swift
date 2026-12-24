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
    private var isReading = false

    /// `standIn`: checks only, instead of the person's calendars.
    public init(standIn: EKEventStore? = nil) { eventKit = EventKitBridge(standIn: standIn) }

    /// A store opened before Reminders was allowed stays blind to them, so a new permission gets a new store.
    private func open() {
        let allowed = Set([Integration.calendar, .reminders].filter(allows))
        lock.withLock {
            if !allowed.isSubset(of: known), !known.isEmpty { eventKit.renew() }
            known = allowed
        }
    }

    public func allows(_ integration: Integration) -> Bool {
        integration != .mail && eventKit.access(integration) == .granted
    }

    public func events(in interval: DateInterval) async throws -> [CalendarEvent] {
        open()
        // A store whose last read never came back may never answer again.
        lock.withLock { if isReading { eventKit.renew() }; isReading = true }
        // Waits for macOS on a thread of its own, so a calendar that hangs takes none from the rest of the app.
        return try await withCheckedThrowingContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                let found = Result { try eventKit.read(interval, limit: Self.limit, refreshing: false).events }
                lock.withLock { isReading = false }
                done.resume(with: found)
            }
        }
    }

    public func reminders(dueBefore: Date) async throws -> [ReminderItem] {
        open()
        return try await eventKit.openReminders(dueBefore: dueBefore, limit: Self.limit).items
    }
}

/// What one look at the day found. "Not allowed", "couldn't read" and "nothing there" stay apart: only a real read may
/// say that a day is free.
public struct DayFacts: Sendable, Equatable {
    public enum Read<Item: Sendable & Equatable>: Sendable, Equatable {
        case notAllowed
        case failed
        case items([Item])

        public var items: [Item] { if case .items(let found) = self { found } else { [] } }
    }

    public var events: Read<CalendarEvent>
    public var reminders: Read<ReminderItem>
    /// The day these facts are about; at midnight they are over.
    public var readAt: Date

    public init(events: Read<CalendarEvent> = .notAllowed, reminders: Read<ReminderItem> = .notAllowed, readAt: Date) {
        self.events = events; self.reminders = reminders; self.readAt = readAt
    }

    /// Today and tomorrow, both sources side by side.
    public static func read(from source: any DaySource, now: Date, calendar: Calendar) async -> DayFacts {
        let today = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? today.addingTimeInterval(86_400)
        let end = calendar.date(byAdding: .day, value: 2, to: today) ?? today.addingTimeInterval(2 * 86_400)
        async let events: Read<CalendarEvent> = {
            guard source.allows(.calendar) else { return .notAllowed }
            guard let found = try? await source.events(in: DateInterval(start: today, end: end)) else { return .failed }
            return .items(found)
        }()
        async let reminders: Read<ReminderItem> = {
            guard source.allows(.reminders) else { return .notAllowed }
            guard let found = try? await source.reminders(dueBefore: tomorrow) else { return .failed }
            return .items(found)
        }()
        return await DayFacts(events: events, reminders: reminders, readAt: now)
    }

    /// The read took too long: what is allowed counts as failed until it answers after all.
    static func overdue(_ source: any DaySource, now: Date) -> DayFacts {
        DayFacts(events: source.allows(.calendar) ? .failed : .notAllowed,
                 reminders: source.allows(.reminders) ? .failed : .notAllowed, readAt: now)
    }
}
