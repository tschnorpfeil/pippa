import AppKit
import Combine
import PiRPC
import PippaCore

/// Carries out tasks (docs/tasks.md): takes the next run from the store, gives it a Pi of its own for one turn, and writes
/// down where it stands. It decides nothing about the work itself, that is Pi's, and holds nothing that a crash may lose,
/// that is the store's.
@MainActor
final class TaskEngine: ObservableObject {
    static let shared = TaskEngine()

    /// Newest first, as the page shows them.
    @Published private(set) var overviews: [TaskOverview] = []
    /// What a working run does right now, like the steps in the chat.
    @Published private(set) var doing: [UUID: String] = [:]

    /// Questions and results nobody has seen yet, once there is a good moment for them: never during Focus, behind the lock
    /// screen or in the quiet hours, unless the person chose the time. They do not count against the suggestions a day, because the person ordered them.
    @Published private(set) var news: [TaskOverview] = []
    /// The next time For You opens, it shows the tasks.
    @Published var opensTasks = false
    private var newsWatch: Task<Void, Never>?

    /// All news in one line for the closed island and the menu.
    var notice: String? {
        guard let first = news.first, let run = first.latest else { return nil }
        if news.count > 1 { return T("%lld tasks have news", table: "Tasks", news.count) }
        return run.state == .needsYou ? T("Needs your answer: %@", table: "Tasks", first.task.title) : T("Done: %@", table: "Tasks", first.task.title)
    }
    /// What the list counts beside For You: open questions, and results nobody has seen.
    var waitingForPerson: Int { overviews.count { $0.latest.map { $0.state == .needsYou || $0.state == .done && !$0.seen } ?? false } }

    /// The next time something starts by itself, in one line.
    var next: String? {
        overviews.compactMap { item in
            guard !(item.watch?.paused ?? true), case .time? = item.task.trigger?.source, let date = item.watch?.next else { return nil }
            return (date, item.task.title + " · " + DeskWords.dayAndTime(date))
        }.min { (a: (Date, String), b: (Date, String)) in a.0 < b.0 }?.1
    }

    func show() {
        opensTasks = true
        ProactivityCoordinator.shared.openDesk()
    }

    /// The questions and results on screen.
    func saw(_ runs: [UUID]) async {
        guard !runs.isEmpty else { return }
        try? await store?.saw(runs)
        await refresh()
    }

    /// `nil`: the file cannot be opened. Nothing runs and `tasks` says so.
    lazy var store: TaskStore? = {
        do { return try TaskStore() } catch { UserMessage.record(error, context: "tasks-open"); return nil }
    }()

    /// Online tasks do not wait for each other; the AI on this Mac does one thing at a time.
    private static let onlineAtOnce = 2
    /// Between two tries while the AI cannot be reached.
    private static let backoff: [TimeInterval] = [60, 120, 300, 900, 1800, 3600]
    /// A turn that made this many calls was cut by its budget (`LaunchRoute.budgetEnvironment`), not stuck.
    private static let longTurn = 70

    private final class Turn {
        let task: PippaTask
        let run: TaskRun
        let claim: TaskClaim
        let turns = PippaMCPTurns()
        var gate: TaskGate!
        var host: PippaMCPHost!
        var session: PiSession!
        var work: Task<Void, Never>?
        var calls = 0
        var said = ""
        var error: String?
        var told = false
        /// The run waits for the person or is over: Pi may not start another tool.
        var onHold = false
        init(task: PippaTask, run: TaskRun, claim: TaskClaim) { self.task = task; self.run = run; self.claim = claim }
    }
    private var active: [UUID: Turn] = [:]
    private var started = false
    private var quitting = false
    private var wake: Task<Void, Never>?
    private var claiming: Task<Void, Never>?
    private var again = false
    private var awake: NSObjectProtocol?
    private var watching: Set<AnyCancellable> = []

    /// Tasks are carried out here. Not in `Pippa --ask`, and not while the file cannot be opened.
    var runs: Bool { started }

    /// A run on the AI of this Mac is working: its server has to stay.
    var usesLocalServer: Bool { active.values.contains { $0.task.ai == .thisMac && $0.task.prepares == nil } }

    /// Once per app start, before anything else asks for a run.
    func start() {
        guard !started, let store else { return }
        started = true
        WKBrowserSession.shared.onTaskHandoffDone = { [weak self] key in
            guard let self, let run = overviews.lazy.compactMap(\.latest).first(where: { Self.conversation($0.id) == key }), let question = run.question, case .page = question.kind else { return }
            Task { await self.answer(run.id, question.id, .yes) }
        }
        WKBrowserSession.shared.onTaskTabClosed = { [weak self] in Task { try? await self?.store?.browserIsFree(); self?.look() } }
        // After an answer in the chat the AI on this Mac is free again.
        ChatModel.shared.$isAnswering.removeDuplicates().filter { !$0 }.sink { [weak self] _ in Task { self?.look() } }.store(in: &watching)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification).sink { [weak self] _ in Task { @MainActor in self?.look() } }.store(in: &watching)
        Task {
            do {
                let old = try await store.takeOverRoutines(from: PiSession.settingsDirectory, language: DeskWords.language)
                if old > 0 { DiagnosticsLog.shared.event("tasks-from-routines", ["count": String(old)]) }
            } catch { UserMessage.record(error, context: "tasks-routines") }
            do {
                let back = try await store.recover()
                if !back.isEmpty { DiagnosticsLog.shared.event("task-recovered", ["runs": String(back.count)]) }
            } catch { UserMessage.record(error, context: "tasks-recover") }
            // No page is open yet.
            try? await store.browserIsFree()
            look()
        }
    }

    /// Quit: every run keeps what it has and goes on at the next start.
    func shutdown() async {
        quitting = true
        wake?.cancel()
        await claiming?.value
        for turn in active.values { turn.turns.active?.cancelWrites() }
        for turn in active.values { await turn.session.stop(); await turn.session.shutdown() }
        for turn in active.values { await turn.work?.value }
    }

    /// Made-up tasks for the sample windows.
    func showSample(_ tasks: [TaskOverview], doing: [UUID: String] = [:], news: [TaskOverview] = []) { overviews = tasks; self.doing = doing; self.news = news }

    // MARK: The person

    /// `ai`: the one that answers here, fixed when its Pi was started. The settings may say another one by now.
    func desk(for ai: TaskAI?) -> TaskDesk? {
        guard let store else { return nil }
        return TaskDesk(store: store, ai: { ai },
                        hasReadOthers: { conversation in await ChatModel.shared.hasReadOthersBeforeTasks(conversation) },
                        origin: { conversation in await ChatModel.shared.taskOrigin(conversation) },
                        stop: { try await self.stop($0) }, delete: { try await self.delete($0) },
                        changed: { Task { @MainActor in self.look() } }, read: { await self.read($0) })
    }

    /// At once and for good: first nothing more is written, then the file says so, then its Pi ends. `thisRun`: what starts
    /// the task stays, for the next time.
    func stop(_ task: UUID, thisRun: Bool = false) async throws {
        guard let store else { throw TaskStoreError.unreadable }
        // Before anything is waited for: from here on its page neither loads nor clicks.
        for turn in active.values where turn.task.id == task { halt(turn.run.id) }
        for run in try await store.openRuns() where run.taskID == task {
            let turn = active[run.id]
            halt(run.id)
            try await store.stop(run.id)
            await turn?.session.stop()
        }
        // Nothing starts it again either.
        if !thisRun { try await store.end(task) }
        try? await store.browserIsFree()
        look()
        await refresh()
    }
    private func halt(_ run: UUID) {
        active[run]?.turns.active?.cancelWrites()
        WKBrowserSession.shared.stopTask(Self.conversation(run))
    }
    /// Stop on the line under the task's page.
    func stop(tab key: String) {
        guard let item = overviews.first(where: { $0.runs.contains { Self.conversation($0.id) == key } }), let run = item.runs.first(where: { Self.conversation($0.id) == key }) else { return }
        halt(run.id)
        Task { try? await stop(item.id) }
    }

    /// The page a waiting run asks about, in the browser panel. The person asked to see it, so the window opens.
    func showPage(_ run: TaskRun) async {
        let key = Self.conversation(run.id), browser = WKBrowserSession.shared
        guard let question = run.question else { return }
        if browser.taskTabs[key] == nil { browser.openTask(key, turns: PippaMCPTurns(), approvals: PippaMCPBrowserApprovals()) }
        await browser.showTask(key, page: (question.page ?? run.page).flatMap(URL.init), handoff: question.kind == .page(.signIn) ? Self.handoffText : nil)
    }
    private static var handoffText: String { T("Please sign in or finish the check here. Pippa never sees your password. Click Done, and the task goes on.", table: "Tasks") }

    func delete(_ task: UUID) async throws {
        guard let store else { throw TaskStoreError.unreadable }
        try await stop(task)
        let runs = try await store.overviews().first { $0.id == task }?.runs ?? []
        for run in runs { await active[run.id]?.work?.value }
        try await store.delete(task)
        for run in runs { await dropSession(run.id) }
        await refresh()
    }

    /// `false`: the question is no longer open, for example answered in another window.
    @discardableResult
    func answer(_ run: UUID, _ question: UUID, _ reply: TaskAnswer.Reply) async -> Bool {
        let taken = (try? await store?.answer(run, question: question, reply)) != nil
        look()
        return taken
    }

    /// Reads a task's source now, or starts it now besides its times.
    func now(_ task: UUID) async { try? await store?.now(task); look() }
    /// `false`: it cannot go on, because its time is over.
    @discardableResult
    func pause(_ task: UUID, _ paused: Bool) async -> Bool {
        let done = (try? await store?.pause(task, paused)) != nil
        look()
        return done
    }

    func hurry(_ run: UUID) async { try? await store?.hurry(run); look() }

    // MARK: Taking turns

    /// Starts what can start now and sets the clock for the next that waits.
    func look() {
        Task { await refresh() }
        guard started, !quitting, let store else { return }
        guard claiming == nil else { again = true; return }
        claiming = Task {
            await watch(store)
            var now = Date()
            repeat {
                again = false
                now = Date()
                let local = !usesLocalServer && !Self.chatUsesThisMac
                let online = active.values.filter { $0.task.ai != .thisMac }.count < Self.onlineAtOnce
                do {
                    if let next = try await store.claimNext(now: now, except: Set(active.keys), allows: { $0.prepares != nil || ($0.ai == .thisMac ? local : online) }) {
                        if quitting { try await store.release(next.claim) }
                        else if next.task.prepares != nil { await prepare(next.task, next.run, next.claim, store); again = true }
                        else { begin(next.task, next.run, next.claim); again = true }
                    }
                } catch { UserMessage.record(error, context: "tasks-claim") }
            } while again && !quitting
            claiming = nil
            await refresh()
            // As of the last look: what came due since then still gets its clock.
            setClock(try? await store.nextWake(now: now))
        }
    }

    /// What needs no AI. Nothing to say leaves no run behind; what there is stands in For You, which also tells about it.
    private func prepare(_ task: PippaTask, _ run: TaskRun, _ claim: TaskClaim, _ store: TaskStore) async {
        do {
            if let words = try await ProactivityCoordinator.shared.prepare(task, run) { try await store.finish(claim, result: words, quietly: true) }
            else if task.trigger?.repeats == true { try await store.drop(claim) }
            else { try await store.finish(claim, result: T("Nothing new came up.", table: "Tasks"), quietly: true) }
        } catch {
            UserMessage.record(error, context: "tasks-prepare")
            _ = try? await store.pause(claim, progressed: false)
        }
    }

    /// Reads the sources whose turn it is and notes what is new. No model is asked.
    private func watch(_ store: TaskStore) async {
        do {
            for task in try await store.due() where !quitting {
                guard let trigger = task.trigger else { continue }
                if case .time = trigger.source { try await store.ring(task.id); continue }
                let mark = try await store.mark(task.id)
                // Changed since the list was made: its new source has its turn in the next round.
                guard try await store.task(task.id).trigger == trigger else { continue }
                try await store.observe(task.id, await read(trigger.source), mark: mark, own: await ownWork(task.id, store))
            }
            // Runs that wait in the middle of their work.
            for run in try await store.awaiting() where !quitting { try await store.observe(run: run.id, await read(run.awaits?.source ?? .path(""))) }
            try await store.expire()
            for run in try await store.prune() { await dropSession(run) }
        } catch { UserMessage.record(error, context: "tasks-watch") }
    }

    /// The entries of a source, with the chat's readers and the permissions macOS has given. It never asks for one.
    func read(_ source: TaskTrigger.Source) async -> TaskReading? {
        switch source {
        case .tool(let tool, let arguments):
            var host = PippaMCPService.currentHost
            host.readOnly = tool != PippaMCPWhatsAppTool.name
            host.turns = PippaMCPTurns()
            host.askForAccess = false; host.explainAccess = nil; host.onRead = nil; host.askDocumentPassword = nil
            if tool == PippaMCPWhatsAppTool.name {
                guard let folder = InferenceSettings.load(from: PiSession.settingsDirectory).whatsAppFolder else { return nil }
                host.whatsApp = WhatsAppChats(bookmark: folder)
            }
            let answer = await PippaMCPTools(host: host).run(tool, json: arguments)
            return answer.isError ? nil : TaskReading(answer: answer.text)
        case .path(let path):
            guard let url = try? ProtectedPaths.app().authorizedURL(URL(fileURLWithPath: path)) else { return nil }
            return await Task.detached { TaskReading(path: url.path) }.value
        case .page(let page): return await TaskPage.read(page)
        case .time, .task: return []
        }
    }

    /// What the task's own runs made or changed.
    private func ownWork(_ task: UUID, _ store: TaskStore) async -> [UUID: Set<String>] {
        guard let journal = PippaMCPService.currentHost.reminderJournal,
              let runs = try? await store.overviews().first(where: { $0.id == task })?.runs.map(\.id), let rows = try? await journal.runActions(runs: runs) else { return [:] }
        return rows.mapValues { Set($0.flatMap { Array($0.object.fields.values) + Array(($0.after ?? [:]).values) }) }
    }

    private func dropSession(_ run: UUID) async {
        // It may be open in the chat (`ChatModel.open`).
        await PiSession.shared.release(Self.conversation(run))
        _ = PiSessionFiles.trash(conversation: PippaPiLaunch.piSessionID(Self.conversation(run)), in: PiSession.sessionDirectory) { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    }

    private func setClock(_ date: Date?) {
        wake?.cancel()
        guard let date, !quitting else { return }
        wake = Task {
            // In short steps by the wall clock: the Mac may have slept in between.
            while date > Date() { do { try await Task.sleep(for: .seconds(min(30, max(0.2, date.timeIntervalSinceNow)))) } catch { return } }
            look()
        }
    }

    private func refresh() async {
        if let now = try? await store?.overviews(), now != overviews { overviews = now }
        tell()
    }

    private func tell() {
        // A question always shows; what is done only if the person did not ask for silence.
        let unseen = overviews.filter { item in item.latest.map { !$0.seen && ($0.state == .needsYou || item.task.isSilent != true) } ?? false }
        let settings = ProactivityCoordinator.shared.settings, focus = SystemFocusStatusReader().currentStatus()
        let quiet = settings.quietHoursEnabled && ProactivityGate.isInQuietHours(now: Date(), startHour: settings.quietStartHour, endHour: settings.quietEndHour, calendar: .autoupdatingCurrent)
        let now = focus.isFocusActive || focus.isScreenLocked ? [] : unseen.filter { !quiet || $0.task.startsAtChosenTime }
        if now != news { news = now }
        newsWatch?.cancel()
        // Held back: looked at again until the moment is good.
        guard now.count < unseen.count, !quitting else { return }
        newsWatch = Task { if (try? await Task.sleep(for: .seconds(60))) != nil { tell() } }
    }

    /// Someone waits for the AI of this Mac in the chat.
    private static var chatUsesThisMac: Bool {
        ChatModel.shared.isAnswering && !InferenceSettings.load(from: PiSession.settingsDirectory).usesOnlineAI
    }

    static func conversation(_ run: UUID) -> String { run.uuidString.lowercased() }

    // MARK: One turn

    private func begin(_ task: PippaTask, _ run: TaskRun, _ claim: TaskClaim) {
        guard let store else { return }
        let turn = Turn(task: task, run: run, claim: claim)
        turn.gate = TaskGate(store: store, claim: claim, mayChange: task.mayChange, goal: task.goal, isLocal: task.ai == .thisMac, browses: task.browses, sites: task.sites ?? [], news: run.entries ?? [], newsCount: run.entryCount ?? 0,
                             read: { [weak self] in await self?.read($0) }) { [weak self] atOnce in
            Task { @MainActor in await self?.end(run.id, atOnce: atOnce) }
        }
        turn.host = Self.host(turn.gate, turns: turn.turns, local: task.ai == .thisMac, tab: task.browses ? Self.conversation(run.id) : nil)
        let host = turn.host!, gate = turn.gate!, answer = run.answer
        turn.session = PiSession(lane: PippaMCPLane { host }, job: .init(run: run.id, ai: task.ai, rights: task.mayChange ? .changes : .reads, browses: task.browses,
                                                                       turns: turn.turns, ask: { await Self.ask($0, gate, answer) }))
        active[run.id] = turn
        if awake == nil { awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated], reason: "Pippa is working on a task") }
        turn.work = Task {
            await carry(turn)
            active[run.id] = nil
            if task.browses { await rest(run.id) }
            doing[run.id] = nil
            if active.isEmpty, let awake { ProcessInfo.processInfo.endActivity(awake); self.awake = nil }
            look()
        }
    }

    /// After a turn: a run that is over gives its page back, one that waits keeps it.
    private func rest(_ run: UUID) async {
        let key = Self.conversation(run)
        guard let store else { return }
        if let now = try? await store.run(run), !now.state.isFinal {
            WKBrowserSession.shared.restTask(key)
            // The room may have come before it was written down that this run waits for it.
            if now.wait == .browser, WKBrowserSession.shared.hasRoom(for: key) { try? await store.browserIsFree() }
            return
        }
        WKBrowserSession.shared.leaveTask(key)
        try? await store.browserIsFree()
    }

    /// The chat's tools and classes, for nobody at the screen: no permission prompt, no card. What needs a yes becomes a
    /// question of the task (`TaskGate.confirm`, TaskGate+Browser.swift). `tab`: its own in the browser; without one it has none.
    private static func host(_ gate: TaskGate, turns: PippaMCPTurns, local: Bool, tab: String?) -> PippaMCPHost {
        var host = PippaMCPService.currentHost
        host.task = gate
        host.turns = turns
        host.askForAccess = false
        host.explainAccess = nil
        host.onRead = nil; host.onWrite = nil
        host.onBrowserHandoff = nil; host.confirmBrowser = nil; host.confirmBrowserClicks = nil
        host.browserApprovals = PippaMCPBrowserApprovals()
        if tab == nil { host.browser = nil }
        if let tab, let browser = host.browser as? WKBrowserSession {
            host.browser = browser.openTask(tab, turns: turns, approvals: host.browserApprovals)
            host.onBrowserHandoff = { _, _ in Task { @MainActor in if let open = browser.tabs[tab], browser.isTask(open) { browser.showHandoff(handoffText, conversation: tab) } } }
        }
        host.confirmAppUse = nil
        host.askDocumentPassword = nil
        host.shownFront = { nil }
        host.mailPages = MailPageStore()
        host.confirmAction = TaskGate.confirm
        if local {
            // Bounded: Pi gives a tool five minutes.
            host.beforeCall = { for _ in 0..<480 { guard !Task.isCancelled, await chatUsesThisMac else { return }; try? await Task.sleep(for: .milliseconds(500)) } }
        }
        return host
    }

    /// A question of one of Pi's extensions: answered if the person just did, otherwise theirs, and Pi ends here.
    private nonisolated static func ask(_ request: PiUIRequest, _ gate: TaskGate, _ answer: TaskAnswer?) async -> PiUIResponse {
        // The person can always answer in their own words, so the extension's extra choice is not needed.
        let options = request.options.filter { !["Etwas anderes …", "Something else…"].contains($0) }
        switch await gate.piQuestion(method: request.method, title: request.title, message: request.message, options: options, lasting: request.lasting?.rawValue, answered: answer) {
        case .yes?: return .confirmed(true)
        case .text(let words)?: return .value(words)
        case .no?: return PiSession.Interaction.decline(request)
        case nil:
            try? await Task.sleep(for: .seconds(120))
            return PiSession.Interaction.decline(request)
        }
    }

    /// The run waits for the person or is over.
    private func end(_ run: UUID, atOnce: Bool) async {
        guard let turn = active[run] else { return }
        // Pi keeps the tool's answer that says so before its turn is cut (`follow`); this is for one that never arrives.
        if !atOnce {
            turn.onHold = true
            try? await Task.sleep(for: .milliseconds(700))
            guard active[run] === turn else { return }
        }
        if atOnce { await turn.session.shutdown() } else { await turn.session.stop() }
    }

    private func carry(_ turn: Turn) async {
        guard let store else { return }
        let id = turn.run.id, conversation = Self.conversation(id)
        DiagnosticsLog.shared.event("task-turn", ["ai": turn.task.ai == .thisMac ? "local" : "online", "begun": String(turn.run.begun)])
        var failure: Error?
        let before = await finished(id)
        do {
            if turn.run.interrupted, let journal = turn.host.reminderJournal { try await store.settle(id, with: journal) }
            // What the person said yes to is made here, exactly as shown, not by asking the model to do it again.
            if let step = try await store.allowedStep(id) {
                let native = PippaMCPTurn(id: id, conversation: conversation)
                turn.turns.begin(native)
                await PippaMCPTools(host: turn.host).carryOut(step)
                turn.turns.end(native)
            }
            if await owns(turn), !quitting {
                let text = TaskMessages.next(turn.task, turn.run, try await store.steps(id))
                turn.gate.sending()
                try await turn.session.ask(.local(text), conversation: conversation, without: turn.task.without ?? [], onEvent: { event in self.follow(event, turn) })
            }
        } catch { failure = error }
        await turn.session.shutdown()
        await turn.gate.settled()
        if turn.told { await turn.gate.heard() }
        guard await owns(turn) else { return }
        do {
            if quitting { try await store.release(turn.claim) }
            else if let text = failure?.localizedDescription ?? turn.error { try await wait(turn, text, allowed: failure as? PiSession.Failure != .notAllowed) }
            else {
                let progressed = await finished(id) > before || turn.calls >= Self.longTurn
                try await store.pause(turn.claim, progressed: progressed, said: turn.said)
            }
        } catch { UserMessage.record(error, context: "tasks-turn") }
    }

    private func owns(_ turn: Turn) async -> Bool { (try? await store?.owns(turn.claim)) == true }
    private func finished(_ run: UUID) async -> Int { ((try? await store?.steps(run)) ?? []).filter { $0.state == .finished }.count }

    private func follow(_ event: PiRPCEvent, _ turn: Turn) {
        let id = turn.run.id
        switch event {
        case .toolStarted(_, let name, let arguments, let parent):
            turn.calls += 1; turn.said = ""
            if parent == nil { doing[id] = StepLabel.text(tool: name, arguments: arguments) }
        case .textDelta(let delta): turn.said += delta
        case .startsOver: turn.said = ""
        case .notice(let text, "pippa-change"): PippaMCPService.recordFileChanges(text, run: id)
        case .toolEnded where turn.onHold: Task { await turn.session.stop() }
        case .assistantEnded(_, let reason, let error): turn.error = reason == "error" ? error ?? "" : nil
        default: break
        }
        // Its AI answers: the message arrived, so what it said is not said again.
        switch event {
        case .toolStarted, .textDelta, .thinkingDelta:
            guard !turn.told else { return }
            turn.told = true
            Task { await turn.gate.heard() }
        default: break
        }
    }

    /// The AI did not answer. It is tried again by itself, later each time; never with another AI. What only the person can
    /// put right is theirs at once.
    private func wait(_ turn: Turn, _ failure: String, allowed: Bool) async throws {
        guard let store else { return }
        let online = turn.task.ai != .thisMac, kind = PiProviderClient.classify(errorText: failure).failureClass
        DiagnosticsLog.shared.event("task-ai-failed", ["class": kind.rawValue, "online": String(online)])
        let tries = turn.told ? 0 : turn.run.failures
        let comesBack = [.rateLimited, .quotaExhausted, .timeout, .unavailable, .offline].contains(kind)
        if !allowed || kind == .authentication || kind == .permission || !comesBack && tries >= 5 {
            let reason = allowed ? ChatModel.modelError(failure, online: online) : failure
            try await store.ask(turn.claim, TaskQuestion(kind: .stuck, title: T("Pippa can’t reach this task’s AI.", table: "Tasks"), message: reason,
                                                         options: [T("Try Again", table: "Tasks")]))
            return
        }
        let pause = max(Self.backoff[min(tries, Self.backoff.count - 1)], kind == .quotaExhausted ? 1800 : 0)
        try await store.wait(turn.claim, .ai, until: Date().addingTimeInterval(pause))
    }
}
