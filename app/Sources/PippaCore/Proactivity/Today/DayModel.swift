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
    private var facts: DayFacts?
    private var viewers = 0
    private var isStarted = false

    /// One source being asked. Each has its own, so one that hangs holds up only itself.
    private struct Look { var turn = 0, task: Task<Void, Never>?, again = false }
    private var looks: [Integration: Look] = [.calendar: Look(), .reminders: Look()]
    /// Goes up whenever everything is forgotten.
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

    /// The start page is on screen. What was known shows at once, moved to this moment, then a new look follows.
    public func appear() {
        viewers += 1
        guard viewers == 1 else { return }
        if isFromToday { rebuild() }
        look()
    }

    public func disappear() {
        viewers = max(0, viewers - 1)
        if viewers == 0 { next?.cancel(); next = nil }
    }

    /// Gives up the sources that failed or hang and asks them again; what the other one said stays where it is.
    public func retry() {
        for kind in facts?.failed ?? [] {
            giveUp(kind)
            facts?.put(.waiting(kind))
            look(at: kind)
        }
        rebuild()
    }

    // MARK: Presence

    private func settlePresence() {
        guard isStarted else { return }
        let something = calmNotices || source.allows(.calendar) || source.allows(.reminders)
        let now: Presence = !something || choice == false ? .off : choice == true ? .on : .asks
        guard now != presence else { return }
        presence = now
        if now == .on { look() } else { forget() }
    }

    /// Back to the start: no title stays in memory for a page that must not show it, and a look under way counts no more.
    private func forget() {
        generation += 1
        for kind in looks.keys { giveUp(kind) }
        next?.cancel(); next = nil
        facts = nil
        if day != nil { day = nil }
        if isSettled { isSettled = false }
    }

    // MARK: Looking

    private var isFromToday: Bool { facts.map { calendar().isDate($0.readAt, inSameDayAs: clock.now()) } == true }

    /// Asks both sources once more.
    private func look(after delay: Duration = .zero) {
        guard isStarted else { return }
        let before = presence
        settlePresence()
        // Just switched on or off: that has looked, or forgotten, already.
        guard presence == before, presence == .on, viewers > 0 else { return }
        // Yesterday's lines never wait for today's.
        if !isFromToday { forget() }
        if facts == nil {
            facts = DayFacts(events: .waiting, reminders: .waiting, readAt: clock.now())
            wait(Self.patience, while: { [generation] in $0.generation == generation && !$0.isSettled }) { $0.isSettled = true }
        }
        for kind in looks.keys { look(at: kind, after: delay) }
    }

    /// Changes while a source is being asked lead to exactly one more look at it afterwards.
    private func look(at kind: Integration, after delay: Duration = .zero) {
        guard presence == .on, viewers > 0, var look = looks[kind] else { return }
        guard look.task == nil else { looks[kind]?.again = true; return }
        look.turn += 1
        let turn = look.turn
        look.task = Task { [weak self, source, clock, calendar = calendar()] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            let answer = await DayFacts.ask(kind, of: source, now: clock.now(), calendar: calendar)
            self?.take(answer, from: kind, turn)
        }
        looks[kind] = look
        // It may still answer; until then the page says what is missing instead of showing old times.
        wait(Self.deadline, while: { $0.looks[kind]?.turn == turn && $0.looks[kind]?.task != nil }) { $0.facts?.put(.failed(kind)) }
    }

    private func take(_ answer: DayFacts.Answer, from kind: Integration, _ turn: Int) {
        guard let look = looks[kind], look.turn == turn else { return }
        looks[kind] = Look(turn: turn)
        facts?.put(answer)
        rebuild()
        if look.again { self.look(at: kind, after: settling) }
    }

    private func giveUp(_ kind: Integration) {
        looks[kind]?.task?.cancel()
        looks[kind] = Look(turn: (looks[kind]?.turn ?? 0) + 1)
    }

    /// After `time`, if it still matters then.
    private func wait(_ time: TimeInterval, while matters: @escaping @MainActor (DayModel) -> Bool, then: @escaping @MainActor (DayModel) -> Void) {
        let end = clock.now().addingTimeInterval(time)
        Task { [weak self, clock] in
            await clock.sleep(end)
            guard let self, matters(self) else { return }
            then(self)
            self.rebuild()
        }
    }

    /// The lines for this moment from what is known, and the one wake-up for the next.
    private func rebuild() {
        next?.cancel(); next = nil
        guard presence == .on, viewers > 0, let facts else { return }
        let now = clock.now(), calendar = calendar()
        guard isFromToday else { return look() }
        // For a moment the page waits for both, so that their lines come together.
        guard isSettled || !facts.isWaiting else { return }
        let made = Day.make(facts, matters: matters, now: now, calendar: calendar, language: language)
        // While one has not answered, no lines don't mean a free day.
        let shown = facts.isWaiting && made.lines.isEmpty ? nil : made
        if shown != day { day = shown }
        if !isSettled { isSettled = true }
        let clock = clock
        next = Task { [weak self] in
            await clock.sleep(made.nextChange)
            guard !Task.isCancelled, let self else { return }
            self.rebuild()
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
