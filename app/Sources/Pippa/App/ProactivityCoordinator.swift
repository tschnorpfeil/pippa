import AppKit
import Combine
import EventKit
import PippaCore

/// What Pippa prepared without an AI (`TaskPrepared`), the one quiet notice about it, and when notices may show. When and
/// why something is prepared is decided by the tasks (`TaskEngine`), not here.
///
/// - Never opens the island by itself and never takes focus: a notice is one quiet row on the closed island and a dot.
/// - Never asks for Calendar or Reminders access: reads only what the person already allowed.
@MainActor
final class ProactivityCoordinator: ObservableObject {
    static let shared = ProactivityCoordinator()

    @Published private(set) var settings: ProactivitySettings
    /// The one notice waiting in the island. Set only after `ProactivityGate` and `recordDelivery` allowed it.
    @Published private(set) var activeNudge: ProactiveMatter?
    /// Notices that do not come back by themselves: seen ones, and those that already waited when one was seen.
    private var seenNotices: Set<UUID> = []
    @Published private(set) var focusAuthorization = FocusAuthorizationState.notDetermined
    @Published private(set) var isFocusActiveNow = false

    /// What stands in For You, newest first.
    @Published private(set) var openMatters: [ProactiveMatter] = []
    /// Put off until later, soonest first.
    @Published private(set) var snoozedMatters: [ProactiveMatter] = []
    /// What Pippa prepared could not be read: the page says so instead of "all caught up".
    @Published private(set) var couldNotRead = false

    /// Set by `openDesk()`, consumed by `ChatView` to switch to For You.
    @Published var openDeskRequested = false
    /// Counts up with `openDesk()`, so that an open page shows the right part.
    @Published private(set) var openDeskToken: UInt64 = 0
    /// Counts up when anything opens the chat, so that `ChatView` leaves For You.
    @Published private(set) var openChatToken: UInt64 = 0

    /// What the menu bar's menu names: the notice, or the newest item that waits.
    var menuNotice: ProactiveMatter? { activeNudge ?? openMatters.first }

    private var matterStore: ProactiveMatterStore?
    private var clock: Task<Void, Never>?
    private var watching: Set<AnyCancellable> = []
    private var backgroundTasks: [UUID: Task<Void, Never>] = [:]
    private(set) var isSnapshotMode = false

    /// Checks bring their own: a locked screen holds every notice back.
    var focusReader: any FocusStatusReading = SystemFocusStatusReader()
    /// Checks look at what would open instead.
    var openURL: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    /// The task an item comes from, as it is now.
    var task: (UUID) -> PippaTask? = { id in TaskEngine.shared.overviews.first { $0.id == id }?.task }

    /// Settings and the store live here; checks bring a folder of their own.
    private let directory: URL

    init(directory: URL = PiSession.settingsDirectory) {
        self.directory = directory
        settings = PippaSettings.load(from: directory).effectiveProactivity
    }

    // MARK: Lifecycle

    func start() {
        guard !isSnapshotMode, watching.isEmpty else { return }
        refreshFocusAuthorization()
        // The moments in which a notice may have become welcome, or something put off is back.
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification).map { _ in () }
            .merge(with: NotificationCenter.default.publisher(for: .NSCalendarDayChanged).map { _ in () },
                   NotificationCenter.default.publisher(for: .NSSystemClockDidChange).map { _ in () },
                   ChatModel.shared.$isAnswering.removeDuplicates().filter { !$0 }.map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in MainActor.assumeIsolated { self?.readAgain() } }.store(in: &watching)
        readAgain()
    }

    func shutdown() async {
        clock?.cancel()
        watching = []
        let tasks = Array(backgroundTasks.values)
        backgroundTasks.removeAll()
        for task in tasks { task.cancel() }
        for task in tasks { await task.value }
    }

    /// Made-up state for the sample windows: no store, no clock.
    func configureForSnapshot(activeNudge: ProactiveMatter? = nil, openMatters: [ProactiveMatter] = [], snoozedMatters: [ProactiveMatter] = [], couldNotRead: Bool = false) {
        isSnapshotMode = true
        clock?.cancel()
        self.activeNudge = activeNudge; self.openMatters = openMatters; self.snoozedMatters = snoozedMatters; self.couldNotRead = couldNotRead
    }

    // MARK: Navigation

    /// Closes the island, shows the chat window and asks `ChatView` for For You.
    func openDesk() {
        Island.shared.close()
        ChatWindow.shared.show()
        openDeskRequested = true
        openDeskToken &+= 1
    }

    /// Something opens the chat (⌘N, Open in Chat, the island, a dropped file): `ChatView` leaves For You.
    func dismissDesk() {
        openDeskRequested = false
        openChatToken &+= 1
    }

    // MARK: Settings

    func setQuietHours(enabled: Bool) { update { $0.quietHoursEnabled = enabled } }
    func setQuietHours(enabled: Bool, startHour: Int, endHour: Int) {
        update { $0.quietHoursEnabled = enabled; $0.quietStartHour = startHour; $0.quietEndHour = endHour }
    }
    func resetMuted() { update { $0.mutedKinds = [] } }

    func update(_ change: (inout ProactivitySettings) -> Void) {
        var next = settings
        change(&next)
        guard next != settings else { return }
        settings = next
        if let nudge = activeNudge, next.isMuted(nudge.kind) { activeNudge = nil }
        guard !isSnapshotMode else { return }
        var file = PippaSettings.load(from: directory)
        file.proactivity = next
        do { try file.save(to: directory) } catch { DiagnosticsLog.shared.event("proaktiv-speichern-fehler", [:]) }
        readAgain()
    }

    func refreshFocusAuthorization() {
        focusAuthorization = SystemFocusStatusReader.currentAuthorizationState()
        isFocusActiveNow = focusReader.currentStatus().isFocusActive
    }

    /// Asked once, when the person sets up the first thing Pippa does by herself: then a Focus can hold notices back.
    func askForFocus() {
        guard !isSnapshotMode, SystemFocusStatusReader.currentAuthorizationState() == .notDetermined else { return }
        Task { [weak self] in
            _ = await SystemFocusStatusReader.requestAuthorizationIfNeeded()
            self?.refreshFocusAuthorization()
        }
    }

    // MARK: Preparing

    /// Does what `task` prepares and puts it into For You. The names of what there is now, or `nil`: nothing worth a word.
    func prepare(_ task: PippaTask, _ run: TaskRun, now: Date = Date()) async throws -> String? {
        guard let kind = task.prepares, let store = await ensureMatterStore(creating: true) else { return nil }
        let calendar = Calendar.autoupdatingCurrent, today = calendar.startOfDay(for: now)
        func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: today) ?? today.addingTimeInterval(Double(offset) * 86_400) }
        func digest(_ from: Int, _ to: Int) async throws -> RoutineDigestInput {
            RoutineDigestInput(now: now, events: await events(from: day(from), to: day(to)), reminders: await reminders(dueBefore: day(to), limit: 40),
                               openMatters: try await store.matters(states: [.open, .offered]).filter { $0.kind != .morningBrief }, calendar: calendar, language: DeskWords.language)
        }
        var titles: [String] = []
        let draft: ProactiveMatterDraft?
        switch kind {
        case .morning:
            draft = MorningBriefBuilder.draft(MorningBriefInput(day: now, events: await events(from: today, to: day(1)), reminders: await reminders(dueBefore: day(1), limit: 20),
                                                                openMatters: try await store.matters(states: [.open, .offered, .snoozed]).filter { $0.kind != .morningBrief },
                                                                calendar: calendar, language: DeskWords.language))
        case .evening: draft = EveningPreviewBuilder.draft(try await digest(1, 2))
        case .week: draft = WeeklyReviewBuilder.draft(try await digest(0, 7))
        case .news: draft = TaskNews.draft(task, run)
        case .question:
            draft = ProactiveMatterDraft(kind: .routine, matterKey: "question:" + run.id.uuidString, sourceRef: "", sourceVersion: run.id.uuidString, title: task.title,
                                         summary: task.goal == task.title ? "" : task.goal, preparedPrompt: task.goal)
        case .letters:
            guard case .path(let path)? = task.trigger?.source else { return nil }
            let url = try ProtectedPaths.app().authorizedURL(URL(fileURLWithPath: path)), scanner = WatchedFolderScanner(store: store, language: DeskWords.language, task: task.id)
            // Only what is new: what lay there before is not what the person asked to hear about.
            let entries = (run.entries ?? []).compactMap { ((try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any])?["path"] as? String }
            let new: Set<String>? = entries.isEmpty || entries.count < run.entryCount ?? 0 ? nil : Set(entries.map { ($0 as NSString).lastPathComponent })
            titles = try await Task.detached(priority: .utility) { try await scanner.scan(folderURL: url, only: new, now: now).actionableMatters.map(\.title) }.value
            draft = nil
        }
        if let draft, case let kept = try await store.upsertPrepared(draft.ordered(by: task), now: now), let matter = kept.matter {
            if case .keptClosed = kept {} else { titles.append(matter.title) }
        }
        await refreshPublishedState()
        await deliverNext(now: now)
        return titles.isEmpty ? nil : titles.joined(separator: "\n")
    }

    private func events(from start: Date, to end: Date) async -> [CalendarEvent] {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return [] }
        return (try? await SystemIntegrations().events(in: DateInterval(start: start, end: end), limit: CalendarReader.limit).events) ?? []
    }
    private func reminders(dueBefore: Date, limit: Int) async -> [ReminderItem] {
        guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess else { return [] }
        return (try? await SystemIntegrations().openReminders(dueBefore: dueBefore, limit: limit).items) ?? []
    }

    // MARK: Notices

    /// Offers the oldest item that may show now. Only one at a time.
    func deliverNext(now: Date = Date()) async {
        guard !Task.isCancelled, activeNudge == nil, let store = matterStore else { return }
        let today = ProactiveMatterStore.dayKey(for: now), brief = MorningBriefBuilder.matterKey(for: today)
        let all = ((try? await store.matters(states: [.open, .offered, .snoozed])) ?? []).filter { !settings.isMuted($0.kind) && ($0.kind != .morningBrief || $0.matterKey == brief) }
        // Offered before a restart and not answered: back without counting again.
        if let offered = all.filter({ $0.state == .offered && !seenNotices.contains($0.id) && !isSilent($0) }).max(by: { $0.updatedAt < $1.updatedAt }) {
            activeNudge = offered
            return
        }
        for matter in all.filter({ $0.state == .open || $0.state == .snoozed && ($0.snoozedUntil ?? .distantFuture) <= now }).sorted(by: { $0.createdAt < $1.createdAt }) {
            guard ProactivityGate.evaluate(matter: matter, settings: settings, deliveredToday: (try? await store.deliveredCount(forDayKey: today)) ?? .max, focusReader: focusReader,
                                           isAnswering: ChatModel.shared.isAnswering, now: now, isSilent: isSilent(matter),
                                           atChosenTime: matter.task.flatMap(task)?.startsAtChosenTime ?? false) == .deliver,
                  case .recorded? = try? await store.recordDelivery(matterID: matter.id, kind: matter.kind, dayKey: today, cap: settings.dailyCap, expectedSourceVersion: matter.sourceVersion, shownAt: now)
            else { continue }
            DiagnosticsLog.shared.event("proaktiv-hinweis", ["art": matter.kind.rawValue])
            activeNudge = (try? await store.matter(id: matter.id)) ?? matter
            seenNotices.remove(matter.id)
            await refreshPublishedState()
            return
        }
    }
    private func isSilent(_ matter: ProactiveMatter) -> Bool { matter.task.flatMap(task)?.isSilent ?? false }

    func clearNudge(_ matter: ProactiveMatter) {
        if activeNudge?.id == matter.id { activeNudge = nil }
    }

    /// The open island showed its card and closed: the notice makes room for the next one and stays open in For You.
    func noticeSeen(_ id: UUID) {
        seenNotices.formUnion(openMatters.filter { $0.state == .offered && $0.id != activeNudge?.id }.map(\.id))
        seenNotices.insert(id)
        if activeNudge?.id == id { activeNudge = nil }
    }

    // MARK: What is there

    /// Puts these on the page: what is open, and what sleeps until its time.
    func show(_ matters: [ProactiveMatter], now: Date = Date()) {
        (openMatters, snoozedMatters) = MorningPage.sort(matters, muted: settings.mutedKinds, now: now)
    }

    func readAgain() {
        trackTask { [weak self] in
            await self?.refreshPublishedState()
            await self?.deliverNext()
        }
    }

    func refreshPublishedState() async {
        guard !isSnapshotMode, let store = await ensureMatterStore() else { return }
        let matters = try? await store.matters(states: [.open, .offered, .snoozed])
        if let matters { show(matters) }
        couldNotRead = matters == nil
        isFocusActiveNow = focusReader.currentStatus().isFocusActive
        setClock()
    }

    /// The next time something put off comes back; while a notice is held back, a look every quarter of an hour.
    private func setClock() {
        clock?.cancel()
        let back = snoozedMatters.first?.snoozedUntil, waits = openMatters.contains { $0.state == .open || $0.state == .snoozed }
        guard let next = [back, waits ? Date().addingTimeInterval(900) : nil].compactMap({ $0 }).min() else { return }
        clock = Task { [weak self] in
            while next > Date() { do { try await Task.sleep(for: .seconds(min(60, max(0.2, next.timeIntervalSinceNow)))) } catch { return } }
            self?.readAgain()
        }
    }

    /// Opened off the main actor on first use. `creating`: someone who never had Pippa prepare anything has no such file.
    func ensureMatterStore(creating: Bool = false) async -> ProactiveMatterStore? {
        guard !isSnapshotMode else { return nil }
        if let matterStore { return matterStore }
        guard creating || FileManager.default.fileExists(atPath: directory.appendingPathComponent("Proactivity").path) else { return nil }
        let base = directory
        let opened = await Task.detached(priority: .utility) { try? ProactiveMatterStore(baseDirectory: base) }.value
        if matterStore == nil { matterStore = opened }
        if matterStore == nil {
            DiagnosticsLog.shared.event("proaktiv-speicher-fehler", [:])
            couldNotRead = true
        }
        return matterStore
    }

    func trackTask(_ operation: @escaping @MainActor () async -> Void) {
        let id = UUID()
        backgroundTasks[id] = Task { [weak self] in
            defer { self?.backgroundTasks.removeValue(forKey: id) }
            await operation()
        }
    }
}

private extension ProactiveMatterDraft {
    func ordered(by task: PippaTask) -> ProactiveMatterDraft {
        ProactiveMatterDraft(kind: kind, matterKey: matterKey, sourceRef: "task:" + task.id.uuidString, sourceVersion: sourceVersion, title: title, summary: summary,
                             preparedPrompt: preparedPrompt, preparedFiles: preparedFiles)
    }
}
