import AppKit
import Combine
import EventKit
import Foundation

/// The time the day runs on. Checks put their own in, so midnight takes no waiting.
public struct DayClock: Sendable {
    public var now: @Sendable () -> Date
    /// Returns at `date`, or early when the task is cancelled.
    public var sleep: @Sendable (_ until: Date) async -> Void

    public init(now: @escaping @Sendable () -> Date, sleep: @escaping @Sendable (Date) async -> Void) {
        self.now = now; self.sleep = sleep
    }

    public static let system = DayClock(now: { Date() }, sleep: { date in
        try? await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow)), tolerance: .seconds(1), clock: .continuous)
    })
}

/// The day on the start page, kept current while the page is on screen: it looks once when the page appears, again when
/// Calendar or Reminders change, at midnight, after sleep or a changed clock, and it moves on by itself at the next
/// moment a line changes. Between those moments nothing runs. Reads happen off the main thread, never ask for a
/// permission and never reach the network.
@MainActor
public final class DayModel: ObservableObject {
    public enum Presence: Sendable, Equatable {
        /// Nothing Pippa may show, or the person said no.
        case off
        /// There is something to show and the person has not said yet whether it may stand there.
        case asks
        case on
    }

    @Published public private(set) var presence = Presence.off
    /// `nil` until the first look is done, and whenever the day is not shown.
    @Published public private(set) var day: Day?
    /// The page may show what it has: the first look is done, or took longer than a page should wait for it.
    @Published public private(set) var isSettled = false

    /// How long the page waits for the first look before it goes on without it.
    public static let patience: TimeInterval = 0.2
    /// After this the page says that a source didn't answer.
    static let deadline: TimeInterval = 10

    private let source: any DaySource
    private let clock: DayClock
    private let calendar: () -> Calendar
    private let language: String?
    /// EventKit reports a sync as a burst of changes.
    private let settling: Duration

    private var choice: Bool?
    private var calmNotices = false
    private var matters: [ProactiveMatter] = []
    private var suggests = true
    private var facts: DayFacts?
    private var viewers = 0
    private var isStarted = false

    private var reading: Task<Void, Never>?
    private var readAgain = false
    private var generation = 0
    private var next: Task<Void, Never>?
    private var watches: [AnyCancellable] = []

    public init(source: any DaySource, clock: DayClock = .system, calendar: @escaping () -> Calendar = { .autoupdatingCurrent },
                language: String? = nil, settling: Duration = .milliseconds(400)) {
        self.source = source; self.clock = clock; self.calendar = calendar; self.language = language; self.settling = settling
    }

    /// Before this the model shows nothing and reads nothing: snapshots and checks draw the start page too.
    public func start(notifications: NotificationCenter = .default, workspace: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        guard !isStarted else { return }
        isStarted = true
        func watch(_ center: NotificationCenter, _ name: Notification.Name, _ action: @escaping @MainActor (DayModel) -> Void) {
            center.publisher(for: name).receive(on: DispatchQueue.main).sink { [weak self] _ in
                MainActor.assumeIsolated { if let self { action(self) } }
            }.store(in: &watches)
        }
        watch(notifications, .EKEventStoreChanged) { $0.look(after: $0.settling) }
        watch(notifications, .NSCalendarDayChanged) { $0.look() }
        watch(notifications, .NSSystemClockDidChange) { $0.look() }
        watch(notifications, .NSSystemTimeZoneDidChange) { $0.look() }
        watch(workspace, NSWorkspace.didWakeNotification) { $0.look() }
        // Back from System Settings, where a source may have been allowed or taken away.
        watch(notifications, NSApplication.didBecomeActiveNotification) { $0.look() }
        settlePresence()
    }

    // MARK: What the app tells it

    /// `choice`: the person's switch, `nil` while undecided. `matters`: what is open in For You.
    public func update(choice: Bool?, calmNotices: Bool, matters: [ProactiveMatter]) {
        let changed = matters != self.matters
        self.choice = choice; self.calmNotices = calmNotices; self.matters = matters
        settlePresence()
        if changed { rebuild() }
    }

    /// Whether a question about the day can be answered: not by an online AI that may not read this Mac.
    public func update(suggests: Bool) {
        guard suggests != self.suggests else { return }
        self.suggests = suggests
        rebuild()
    }

    /// The start page is on screen. What was known shows at once, moved to this moment, then a new look follows.
    public func appear() {
        viewers += 1
        guard viewers == 1 else { return }
        rebuild()
        look()
    }

    public func disappear() {
        viewers = max(0, viewers - 1)
        if viewers == 0 { next?.cancel(); next = nil }
    }

    public func retry() { look() }

    // MARK: Presence

    private func settlePresence() {
        guard isStarted else { return }
        let something = calmNotices || source.allows(.calendar) || source.allows(.reminders)
        let shows = TodaySettings(showsDay: choice).showsDay(calmNotices: calmNotices)
        let now: Presence = !something ? .off : shows ? .on : choice == nil ? .asks : .off
        guard now != presence else { return }
        presence = now
        if now == .on { look() } else { forget() }
    }

    /// Hidden means gone: no title stays in memory for a page that must not show it.
    private func forget() {
        generation += 1
        reading?.cancel(); reading = nil; readAgain = false
        next?.cancel(); next = nil
        facts = nil
        if day != nil { day = nil }
        if isSettled { isSettled = false }
    }

    // MARK: Looking

    /// Reads the day once more. Changes during a read lead to exactly one more read after it.
    private func look(after delay: Duration = .zero) {
        guard isStarted else { return }
        settlePresence()
        guard presence == .on, viewers > 0 else { return }
        guard reading == nil else { readAgain = true; return }
        generation += 1
        let turn = generation
        let source = source, clock = clock, calendar = calendar(), started = clock.now()
        reading = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            let found = await DayFacts.read(from: source, now: clock.now(), calendar: calendar)
            self?.take(found, turn: turn)
        }
        if facts == nil {
            Task { [weak self] in
                await clock.sleep(started.addingTimeInterval(Self.patience))
                guard let self, self.generation == turn, self.presence == .on, !self.isSettled else { return }
                self.isSettled = true
            }
        }
        Task { [weak self] in
            await clock.sleep(started.addingTimeInterval(Self.deadline))
            guard let self, self.generation == turn, self.reading != nil else { return }
            // The read may still come back; until then the page says what is missing instead of showing old times.
            self.facts = .overdue(source, now: clock.now())
            self.rebuild()
        }
    }

    private func take(_ found: DayFacts, turn: Int) {
        guard turn == generation else { return }
        reading = nil
        facts = found
        rebuild()
        if readAgain { readAgain = false; look(after: settling) }
    }

    /// The lines for this moment from what is known, and the one wake-up for the next.
    private func rebuild() {
        next?.cancel(); next = nil
        guard presence == .on, viewers > 0, let facts else { return }
        let now = clock.now(), calendar = calendar()
        guard calendar.isDate(facts.readAt, inSameDayAs: now) else {
            // Yesterday's facts never show as today's.
            self.facts = nil
            if day != nil { day = nil }
            return
        }
        let made = Day.make(facts, matters: matters, suggests: suggests, now: now, calendar: calendar, language: language)
        if made != day { day = made }
        if !isSettled { isSettled = true }
        let clock = clock
        next = Task { [weak self] in
            await clock.sleep(made.nextChange)
            guard !Task.isCancelled, let self else { return }
            if calendar.isDate(clock.now(), inSameDayAs: now) { self.rebuild() } else { self.look() }
        }
    }

    /// Snapshots and checks: this day, without any source.
    public func show(_ presence: Presence, day: Day? = nil, isSettled: Bool = true) {
        forget()
        self.presence = presence
        self.day = day
        self.isSettled = isSettled
    }
}
