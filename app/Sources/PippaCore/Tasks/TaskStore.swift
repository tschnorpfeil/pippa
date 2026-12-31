import Foundation

public enum TaskStoreError: Error, Sendable, Equatable {
    case unreadable, unsupportedVersion, invalidRequest, unknown, stale, persistenceFailed
}

/// The one truth about tasks: Pippa's tool, the page and the engine all read and change this file. Every change is one
/// transaction, on disk before anything it stands for happens.
public actor TaskStore {
    /// Turns without any progress before a run asks the person instead of trying again.
    public static let maxStalls = 3
    /// Turns after which it asks even though each one got somewhere: nothing runs on forever unseen.
    public static let maxTurns = 40
    private static let process = UUID()

    public nonisolated let databaseURL: URL
    private let db: SQLiteDB
    private let process: UUID

    /// `process`: a stand-in for a restart, for checks; the app leaves it out.
    public init(baseDirectory: URL = Pippa.supportDirectory, process: UUID? = nil) throws {
        let base = baseDirectory.standardizedFileURL.resolvingSymlinksInPath()
        let directory = base.appendingPathComponent("Tasks", isDirectory: true)
        databaseURL = directory.appendingPathComponent("tasks.sqlite")
        self.process = process ?? Self.process
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard directory.path == directory.resolvingSymlinksInPath().path,
                  !((try? databaseURL.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink ?? false) else { throw TaskStoreError.unreadable }
            db = try SQLiteDB(path: databaseURL.path)
            try db.exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL;")
            guard try db.query("PRAGMA user_version").first?.first?.int ?? 0 <= 1 else { throw TaskStoreError.unsupportedVersion }
            try db.exec("""
                CREATE TABLE IF NOT EXISTS tasks(id TEXT PRIMARY KEY, request TEXT UNIQUE NOT NULL, record TEXT NOT NULL);
                CREATE TABLE IF NOT EXISTS runs(id TEXT PRIMARY KEY, task TEXT NOT NULL, event TEXT NOT NULL, state TEXT NOT NULL,
                    created REAL NOT NULL, record TEXT NOT NULL, UNIQUE(task, event));
                CREATE TABLE IF NOT EXISTS steps(run TEXT NOT NULL, key TEXT NOT NULL, record TEXT NOT NULL, PRIMARY KEY(run, key));
                CREATE TABLE IF NOT EXISTS watches(task TEXT PRIMARY KEY, record TEXT NOT NULL);
                PRAGMA user_version=1;
                """)
        } catch let error as TaskStoreError { throw error } catch { throw TaskStoreError.persistenceFailed }
    }

    // MARK: Reading

    public func overviews() throws -> [TaskOverview] {
        let runs = Dictionary(grouping: try runs("ORDER BY created DESC, rowid DESC"), by: \.taskID)
        return try tasks("ORDER BY rowid DESC").map { TaskOverview(task: $0, runs: runs[$0.id] ?? [], watch: try watch($0.id)) }
    }
    public func task(_ id: UUID) throws -> PippaTask {
        guard let task = try tasks("WHERE id=?", [.text(id.uuidString)]).first else { throw TaskStoreError.unknown }
        return task
    }
    public func run(_ id: UUID) throws -> TaskRun {
        guard let run = try runs("WHERE id=?", [.text(id.uuidString)]).first else { throw TaskStoreError.unknown }
        return run
    }
    /// Runs that are not over.
    public func openRuns() throws -> [TaskRun] { try runs("WHERE state NOT IN ('done','stopped') ORDER BY created, rowid") }
    public func steps(_ run: UUID) throws -> [TaskStep] { try steps("WHERE run=? ORDER BY rowid", [.text(run.uuidString)]) }

    // MARK: The person

    /// Makes the task with its first run. `request` names the call that asked for it, so asking twice makes one task.
    /// `there`: what the source holds now, which is not news.
    @discardableResult
    public func add(_ task: PippaTask, request: String, event: String = "start", there: TaskReading? = nil, now: Date = Date()) throws -> TaskOverview {
        var task = task
        task.title = Self.line(task.title, limit: 80)
        task.goal = task.goal.trimmingCharacters(in: .whitespacesAndNewlines)
        if !task.browses { task.sites = nil }
        guard task.isComplete, (task.doneWhen?.utf8.count ?? 0) <= 4096, !request.isEmpty else {
            throw TaskStoreError.invalidRequest
        }
        return try transaction {
            if let id = try db.query("SELECT id FROM tasks WHERE request=?", [.text(request)]).first?.first?.string.flatMap(UUID.init) {
                return TaskOverview(task: try self.task(id), runs: try runs("WHERE task=? ORDER BY created DESC, rowid DESC", [.text(id.uuidString)]), watch: try watch(id))
            }
            try db.run("INSERT INTO tasks(id,request,record) VALUES(?,?,?)", [.text(task.id.uuidString), .text(request), .text(try Self.encode(task))])
            guard let trigger = task.trigger else {
                let run = TaskRun(task: task.id, event: event, now: now)
                try insert(run)
                return TaskOverview(task: task, runs: [run])
            }
            let watch = try begin(trigger, there: there, now: now)
            try save(watch, task: task.id)
            return TaskOverview(task: task, runs: [], watch: watch)
        }
    }

    /// Final: a stopped run never starts again, and whatever still comes from it is refused.
    @discardableResult
    public func stop(_ id: UUID, now: Date = Date()) throws -> TaskRun {
        try change(id) { run in
            guard !run.state.isFinal else { return }
            run.state = .stopped; run.ended = now; run.question = nil; run.answer = nil
        }
    }

    /// Takes the task off the list with its runs. The engine stops what is running first.
    public func delete(_ id: UUID) throws {
        try transaction {
            try db.run("DELETE FROM steps WHERE run IN (SELECT id FROM runs WHERE task=?)", [.text(id.uuidString)])
            try db.run("DELETE FROM runs WHERE task=?", [.text(id.uuidString)])
            try db.run("DELETE FROM watches WHERE task=?", [.text(id.uuidString)])
            try db.run("DELETE FROM tasks WHERE id=?", [.text(id.uuidString)])
        }
    }

    /// Only for the question that is open now: a late press on an old card changes nothing.
    @discardableResult
    public func answer(_ id: UUID, question: UUID, _ reply: TaskAnswer.Reply, now: Date = Date()) throws -> TaskRun {
        try change(id) { run in
            guard run.state == .needsYou, let asked = run.question, asked.id == question else { throw TaskStoreError.stale }
            if case .call(let key) = asked.kind, var step = try self.step(id, key) {
                if step.isRepeat {
                    // The person has looked: the calls that were unclear are settled by their answer.
                    for var other in try self.steps(id) where other.tool == step.tool && other.state == .unclear {
                        other.state = .finished; other.result = TaskStep.settledByPerson
                        try self.save(other, run: id)
                    }
                }
                if reply == .yes { step.state = .allowed } else { step.state = .finished; step.result = step.isRepeat ? TaskStep.settledByPerson : TaskStep.declined }
                try self.save(step, run: id)
            }
            if asked.kind == .page(.signIn), reply == .yes, let site = asked.page.flatMap(URL.init).flatMap(PippaMCPBrowserTool.normalizedHost) { run.signedIn = Set(run.signedIn ?? []).union([site]).sorted() }
            run.answer = TaskAnswer(question: asked, reply: reply)
            run.question = nil; run.state = .queued; run.stalls = 0; run.turns = 0; run.failures = 0
        }
    }

    /// The person looked at the questions and results of these runs.
    public func saw(_ runs: [UUID]) throws { for id in runs { try change(id) { $0.seen = true } } }

    // MARK: The engine

    /// Runs whose Pippa is gone go back to the queue; what they were doing is unclear. Call once before the first `claim`.
    /// Only one Pippa runs at a time (`SingleInstance`), so every other one is gone.
    @discardableResult
    public func recover(now: Date = Date()) throws -> [TaskRun] {
        var recovered: [TaskRun] = []
        for run in try runs("WHERE state='working'") where run.process != process {
            recovered.append(try change(run.id) { run in
                run.interrupted = true
                self.stall(&run, now: now)
                try self.breakOff(run.id)
            })
        }
        return recovered
    }

    /// Calls that were being made when Pippa ended may or may not have happened.
    private func breakOff(_ run: UUID) throws {
        for var step in try steps(run) where step.state == .started { step.state = .unclear; try save(step, run: run) }
    }

    /// The oldest run that may go on now and whose AI is free (`allows`). `nil`: none.
    public func claimNext(now: Date = Date(), except busy: Set<UUID> = [], allows: @Sendable (PippaTask) -> Bool = { _ in true }) throws -> (task: PippaTask, run: TaskRun, claim: TaskClaim)? {
        var found: (PippaTask, TaskRun)?
        for run in try openRuns() where !busy.contains(run.id) && (run.state == .queued || run.state == .waiting && run.wait != .event && (run.wake ?? .distantFuture) <= now) {
            let task = try task(run.taskID)
            if allows(task) { found = (task, run); break }
        }
        guard let (task, next) = found else { return nil }
        let token = UUID()
        let run = try change(next.id) { run in
            guard run.state == next.state else { throw TaskStoreError.stale }
            run.state = .working; run.wait = nil; run.wake = nil
            run.token = token; run.process = self.process
        }
        return (task, run, TaskClaim(run: run.id, token: token))
    }

    /// When the next waiting run is due. One that is due already and only lacks a free AI needs no clock, like one in the
    /// queue: the end of an answer or a turn takes it.
    public func nextWake(now: Date = Date()) throws -> Date? {
        var dates = try openRuns().filter { $0.state == .waiting && ($0.wait == .event || ($0.wake ?? .distantPast) > now) }.compactMap(\.wake)
        for task in try tasks("") {
            guard let trigger = task.trigger, let watch = try watch(task.id) else { continue }
            if let until = trigger.until { dates.append(until) }
            if !watch.paused, let next = watch.next, try !isBusy(task) { dates.append(next) }
        }
        return dates.min()
    }

    /// Kept beside the tables, as the file's own number.
    func hasTakenOverRoutines() throws -> Bool { try db.query("PRAGMA application_id").first?.first?.int ?? 0 != 0 }
    func noteTakenOverRoutines() throws { try db.exec("PRAGMA application_id=1") }

    // MARK: Triggers

    /// While its run works, the source is left alone: what the run is changing there is not news.
    private func isBusy(_ task: PippaTask) throws -> Bool {
        try task.trigger?.isWatch == true && !runs("WHERE task=? AND state='working'", [.text(task.id.uuidString)]).isEmpty
    }

    /// The tasks whose source is to be read, or whose time has come, now.
    public func due(now: Date = Date()) throws -> [PippaTask] {
        try tasks("ORDER BY rowid").filter { task in
            guard let watch = try watch(task.id), !watch.paused, let next = watch.next else { return false }
            return try next <= now && (task.trigger?.until ?? .distantFuture) > now && !isBusy(task)
        }
    }

    public func mark(_ id: UUID) throws -> UUID? { try watch(id)?.mark }

    /// A reading of the source. What is new in it, where the trigger stands now and the run it starts are one transaction:
    /// killed before it, the same news are found again; after it, they are not new any more. `nil`: it could not be read.
    /// `mark`: where the trigger stood when the source was asked. The person may have changed or paused the task meanwhile, or
    /// something newer was read: then this reading counts for nothing.
    /// `own`: what each run of the task made or changed; that does not start it again, what others change there later does.
    @discardableResult
    public func observe(_ id: UUID, _ reading: TaskReading?, mark: UUID? = nil, own: [UUID: Set<String>] = [:], now: Date = Date()) throws -> Bool {
        try transaction {
            let task = try task(id)
            guard let trigger = task.trigger, var watch = try watch(id), !watch.paused, mark == nil || mark == watch.mark else { return false }
            watch.mark = UUID()
            guard let reading else {
                watch.failures += 1
                watch.next = now.addingTimeInterval(Double(min(trigger.every * (1 << min(watch.failures, 6)), 24 * 60)) * 60)
                try save(watch, task: id)
                return false
            }
            watch.failures = 0
            watch.next = now.addingTimeInterval(Double(trigger.every) * 60)
            let known = watch.seen ?? [:], last = watch.read ?? .distantPast
            let since = try runs("WHERE task=?", [.text(id.uuidString)]).filter { ($0.ended ?? now) >= last }.map(\.id)
            let made = own.values.reduce(into: Set()) { $0.formUnion($1) }, changed = since.reduce(into: Set()) { $0.formUnion(own[$1] ?? []) }
            watch.read = now
            let news = watch.take(reading, changes: trigger.changes).compactMap { entry -> TaskEntry? in
                guard known[entry.id] == nil ? !made.contains(entry.id) : !changed.contains(entry.id) else { return nil }
                return known[entry.id] == nil || entry.alone || watch.seen?[entry.id] == nil ? entry : entry.marked("changed")
            }
            guard !news.isEmpty else { try save(watch, task: id); return false }
            try start(task, &watch, event: "new:" + TaskStep.digest(news.map { $0.id + " " + $0.digest }.joined(separator: "\n") + " \(now.timeIntervalSince1970)"),
                      entries: news.map(\.content), now: now)
            return true
        }
    }

    /// The time has come. After sleep or a closed Pippa only the newest missed time counts, and none older than half a day,
    /// except for the one time of a task that has only one.
    @discardableResult
    public func ring(_ id: UUID, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent) throws -> Bool {
        try transaction {
            let task = try task(id)
            guard case .time(let schedule)? = task.trigger?.source, var watch = try watch(id), !watch.paused, let slot = watch.next, slot <= now else { return false }
            if case .once = schedule {
                try start(task, &watch, event: "time", entries: nil, now: now)
                return true
            }
            watch.next = ProactiveScheduleCalculator.nextFireDate(for: schedule, after: now, calendar: calendar)
            let due = ProactiveScheduleCalculator.evaluateDue(schedule: schedule, lastSlotKey: nil, lastRunAt: slot.addingTimeInterval(-1), createdAt: slot, now: now, calendar: calendar)
            var key = due?.slotKey
            if case .interval = schedule { key = ProactiveScheduleCalculator.intervalSlotKey(for: slot) }
            guard let key else { try save(watch, task: id); return false }
            try start(task, &watch, event: "time:" + key, entries: nil, now: now)
            return true
        }
    }

    /// Triggers whose end has come. One that never started anything says so, once: the person was waiting for it.
    public func expire(now: Date = Date()) throws {
        try transaction {
            for task in try tasks("") {
                guard let until = task.trigger?.until, until <= now, try watch(task.id) != nil else { continue }
                try end(task.id)
                guard try runs("WHERE task=?", [.text(task.id.uuidString)]).isEmpty else { continue }
                var run = TaskRun(task: task.id, event: "end", state: .done, result: L("Nothing new came up in this time.", table: "Core"), now: now)
                run.seen = false
                try insert(run)
            }
        }
    }

    public func pause(_ id: UUID, _ paused: Bool, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent) throws {
        try transaction {
            guard var watch = try watch(id), watch.paused != paused, let trigger = try task(id).trigger else { return }
            // What came up meanwhile is not made up for: a source is looked at afresh, a time is the next one.
            if !paused { watch = TaskWatch(); watch.next = try Self.first(trigger, now: now, calendar: calendar) }
            watch.paused = paused; watch.mark = UUID()
            try save(watch, task: id)
        }
    }

    /// The person does not want to wait: the source is read now, or the task starts now besides its times.
    public func now(_ id: UUID, now: Date = Date()) throws {
        try transaction {
            guard let trigger = try task(id).trigger, var watch = try watch(id) else { throw TaskStoreError.stale }
            if trigger.isWatch, !watch.paused { watch.next = now; watch.failures = 0; try save(watch, task: id); return }
            guard try runs("WHERE task=? AND state NOT IN ('done','stopped')", [.text(id.uuidString)]).isEmpty else { return }
            try insert(TaskRun(task: id, event: "now:" + UUID().uuidString, now: now))
        }
    }

    /// Changes what a task is to do or what starts it. A run that has begun goes on as it was asked for.
    public func change(_ id: UUID, there: TaskReading? = nil, now: Date = Date(), _ body: @Sendable (inout PippaTask) throws -> Void) throws -> PippaTask {
        try transaction {
            var task = try task(id)
            let before = task
            try body(&task)
            if !task.browses { task.sites = nil }
            guard task != before else { return task }
            guard task.isComplete else { throw TaskStoreError.invalidRequest }
            task.updated = now
            try db.run("UPDATE tasks SET record=? WHERE id=?", [.text(try Self.encode(task)), .text(id.uuidString)])
            if task.trigger != before.trigger {
                try end(id)
                if let trigger = task.trigger {
                    try save(try begin(trigger, there: there, now: now), task: id)
                }
            }
            return task
        }
    }

    private func begin(_ trigger: TaskTrigger, there: TaskReading?, now: Date) throws -> TaskWatch {
        var watch = TaskWatch()
        watch.next = try Self.first(trigger, now: now)
        if trigger.isWatch, let there {
            _ = watch.take(there, changes: trigger.changes)
            watch.read = now; watch.next = now.addingTimeInterval(Double(trigger.every) * 60)
        }
        return watch
    }

    /// The trigger is over; what it started goes on.
    public func end(_ id: UUID) throws { try db.run("DELETE FROM watches WHERE task=?", [.text(id.uuidString)]) }

    /// Runs of a repeating task that are over and seen, beyond the newest ones: their ids, for what else belongs to them.
    public func prune(keep: Int = 20) throws -> [UUID] {
        try transaction {
            var gone: [UUID] = []
            for (_, runs) in Dictionary(grouping: try runs("ORDER BY created DESC, rowid DESC"), by: \.taskID) {
                gone += runs.dropFirst(keep).filter { $0.state.isFinal && $0.seen }.map(\.id)
            }
            for id in gone {
                try db.run("DELETE FROM steps WHERE run=?", [.text(id.uuidString)])
                try db.run("DELETE FROM runs WHERE id=?", [.text(id.uuidString)])
            }
            return gone
        }
    }

    /// One event starts one run (`UNIQUE(task, event)`). News that come while an earlier run still waits for its turn join it.
    private func start(_ task: PippaTask, _ watch: inout TaskWatch, event: String, entries: [String]?, chats: Bool = false, now: Date) throws {
        if let entries, var waiting = try runs("WHERE task=? AND state='queued'", [.text(task.id.uuidString)]).first(where: { !$0.begun && $0.entries != nil }) {
            waiting.entryCount = (waiting.entryCount ?? 0) + entries.count
            if chats || task.restsOnChats { waiting.chats = true }
            waiting.entries = task.prepares == .letters ? (waiting.entries ?? []) + entries : Self.fitting((waiting.entries ?? []) + entries)
            try db.run("UPDATE runs SET record=? WHERE id=?", [.text(try Self.encode(waiting)), .text(waiting.id.uuidString)])
        } else if try db.query("SELECT 1 FROM runs WHERE task=? AND event=?", [.text(task.id.uuidString), .text(event)]).isEmpty {
            var run = TaskRun(task: task.id, event: event, now: now)
            // Letters are looked through by Swift, every one of them.
            run.entries = task.prepares == .letters ? entries : entries.map { Self.fitting($0) }; run.entryCount = entries?.count
            if chats { run.chats = true }
            try insert(run)
        }
        if task.trigger?.repeats == true { try save(watch, task: task.id) } else { try end(task.id) }
    }
    static func fitting(_ entries: [String], room: Int = 24_000) -> [String] {
        var room = room
        return Array(entries.prefix(40).prefix { room -= $0.utf8.count; return room >= 0 })
    }
    private static func first(_ trigger: TaskTrigger, now: Date, calendar: Calendar = .autoupdatingCurrent) throws -> Date? {
        guard (trigger.until ?? .distantFuture) > now else { throw TaskStoreError.invalidRequest }
        switch trigger.source {
        case .time(let schedule):
            guard let next = ProactiveScheduleCalculator.nextFireDate(for: schedule, after: now, calendar: calendar) else { throw TaskStoreError.invalidRequest }
            return next
        case .task: return nil
        case .tool, .path, .page: return now
        }
    }
    private func insert(_ new: TaskRun) throws {
        var run = new
        if try task(run.taskID).restsOnChats { run.chats = true }
        try db.run("INSERT INTO runs(id,task,event,state,created,record) VALUES(?,?,?,?,?,?)",
                   [.text(run.id.uuidString), .text(run.taskID.uuidString), .text(run.event), .text(run.state.rawValue), .real(run.created.timeIntervalSince1970), .text(try Self.encode(run))])
    }
    private func watch(_ task: UUID) throws -> TaskWatch? {
        let found: [TaskWatch] = try records("SELECT record FROM watches WHERE task=?", [.text(task.uuidString)])
        return found.first
    }
    private func save(_ watch: TaskWatch, task: UUID) throws {
        try db.run("INSERT INTO watches(task,record) VALUES(?,?) ON CONFLICT(task) DO UPDATE SET record=excluded.record", [.text(task.uuidString), .text(try Self.encode(watch))])
    }

    /// Pi has the message of this turn: the answer and the note about the interruption are told.
    public func told(_ claim: TaskClaim) throws { try owned(claim) { $0.begun = true; $0.answer = nil; $0.arrival = nil; $0.interrupted = false; $0.failures = 0 } }

    func readsChats(_ claim: TaskClaim) throws { try owned(claim) { $0.chats = true } }

    public func ask(_ claim: TaskClaim, _ question: TaskQuestion) throws {
        try owned(claim) { run in run.question = question; run.state = .needsYou; run.stalls = 0; run.page = question.page ?? run.page }
    }
    public func wait(_ claim: TaskClaim, _ wait: TaskRun.Wait, until wake: Date?) throws {
        try owned(claim) { run in run.wait = wait; run.wake = wake; run.state = .waiting; if wait == .ai { run.failures += 1 } }
    }
    /// There is room again: whoever waits for the browser tries again. Nothing else wakes such a run.
    public func browserIsFree() throws { for run in try openRuns() where run.wait == .browser { try hurry(run.id) } }
    /// The person's yes to a website holds for this run.
    func allow(_ site: String, _ claim: TaskClaim) throws { try owned(claim) { $0.sites = Set($0.sites ?? []).union([site]).sorted() } }
    /// The run goes on when `trigger` brings something that was not `there`, or when its end has come.
    func wait(_ claim: TaskClaim, for trigger: TaskTrigger, there: TaskReading?, now: Date = Date()) throws {
        try owned(claim) { run in
            run.turns += 1
            guard run.turns < Self.maxTurns else { run.stalls = Self.maxStalls; self.stall(&run, now: now); return }
            var watch = TaskWatch()
            if let there { _ = watch.take(there, changes: trigger.changes) }
            run.awaits = trigger; run.awaited = watch; run.wait = .event; run.state = .waiting; run.stalls = 0
            run.wake = try Self.look(trigger, now: now, first: true)
        }
    }
    private static func look(_ trigger: TaskTrigger, now: Date, failures: Int = 0, first: Bool = false) throws -> Date? {
        let next = trigger.isWatch ? now.addingTimeInterval(Double(min(trigger.every * (1 << min(failures, 6)), 24 * 60)) * 60) : try self.first(trigger, now: now)
        return [next, trigger.until].compactMap { $0 }.min()
    }
    /// The runs that wait for something and are to be looked after now.
    public func awaiting(now: Date = Date()) throws -> [TaskRun] {
        try openRuns().filter { $0.state == .waiting && $0.wait == .event && ($0.wake ?? .distantPast) <= now }
    }
    /// What is there now of what the run waits for. `nil`: it could not be read. `true`: the run goes on.
    @discardableResult
    public func observe(run id: UUID, _ reading: TaskReading?, now: Date = Date()) throws -> Bool {
        try change(id) { run in
            guard run.state == .waiting, run.wait == .event, let trigger = run.awaits, var watch = run.awaited else { return }
            var arrival: TaskRun.Arrival?
            if !trigger.isWatch { arrival = .time } else if let reading {
                watch.failures = 0
                let news = watch.take(reading, changes: trigger.changes)
                if !news.isEmpty { arrival = .news; run.entries = Self.fitting(news.map(\.content)); run.entryCount = news.count }
            } else { watch.failures += 1 }
            if arrival == nil, let until = trigger.until, until <= now { arrival = .nothing }
            guard let arrival else { run.awaited = watch; run.wake = try Self.look(trigger, now: now, failures: watch.failures); return }
            run.arrival = arrival; run.awaits = nil; run.awaited = nil; run.wait = nil; run.wake = nil; run.state = .queued
        }.state == .queued
    }
    /// There was nothing to do: the run leaves no trace.
    public func drop(_ claim: TaskClaim) throws {
        try transaction {
            try check(claim)
            try db.run("DELETE FROM steps WHERE run=?", [.text(claim.run.uuidString)])
            try db.run("DELETE FROM runs WHERE id=?", [.text(claim.run.uuidString)])
        }
    }
    /// The person does not want to wait: the run tries again or looks now.
    public func hurry(_ id: UUID) throws { try change(id) { run in if run.state == .waiting { run.wake = .distantPast } } }
    /// `quietly`: nothing the person has to hear about. It counts as seen and sets off nothing else.
    public func finish(_ claim: TaskClaim, result: String, quietly: Bool = false, now: Date = Date()) throws {
        let text = result.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 262_144 else { throw TaskStoreError.invalidRequest }
        try transaction {
            let run = try owned(claim) { run in run.result = text; run.state = .done; run.ended = now }
            if quietly { try change(run.id) { $0.seen = true }; return }
            let from = try self.task(run.taskID)
            for task in try tasks("") where task.trigger?.source == .task(run.taskID) && !((from.resultStaysHere || run.chats == true || from.restsOnChats) && task.isOnline) {
                guard var watch = try watch(task.id), !watch.paused, (task.trigger?.until ?? .distantFuture) >= now else { continue }
                try start(task, &watch, event: "task:" + run.id.uuidString, entries: [TaskStep.canonical(["task": from.title, "result": String(text.prefix(20_000))])], chats: run.chats == true || from.restsOnChats, now: now)
            }
        }
    }
    /// The turn ended without a result. It goes on by itself unless that has happened too often without progress.
    /// `said`: Pippa's last words, for the person if they are asked.
    @discardableResult
    public func pause(_ claim: TaskClaim, progressed: Bool, said: String = "", now: Date = Date()) throws -> TaskRun {
        try owned(claim) { run in
            run.turns += 1
            if progressed { run.stalls = -1 }
            if run.turns >= Self.maxTurns { run.stalls = Self.maxStalls }
            self.stall(&run, said: said, now: now)
        }
    }
    /// Pippa quits: the run goes on when she is back, and that is no failure of its own.
    public func release(_ claim: TaskClaim) throws {
        try owned(claim) { run in run.state = .queued; run.interrupted = true; try self.breakOff(run.id) }
    }

    private func stall(_ run: inout TaskRun, said: String = "", now: Date) {
        run.stalls += 1
        if run.stalls < Self.maxStalls { run.state = .queued; return }
        run.state = .needsYou
        run.question = TaskQuestion(kind: .stuck, title: L("Pippa isn’t getting any further with this.", table: "Core"),
                                    message: [String(said.trimmingCharacters(in: .whitespacesAndNewlines).suffix(1200)),
                                              L("Tell her what to do differently, or stop the task.", table: "Core")].filter { !$0.isEmpty }.joined(separator: "\n\n"),
                                    takesText: true, asked: now)
    }

    // MARK: Steps

    public enum StepStart: Sendable, Equatable {
        /// Make the call. `card`: the content the person allowed; any other needs a new yes.
        case go(card: String?)
        /// It was made before; this is what came of it.
        case already(String)
        /// It may have been made before Pippa was interrupted.
        case unclear
    }

    /// Before a call that changes something. `.go` is on disk before the caller goes on.
    public func beginStep(_ claim: TaskClaim, tool: String, arguments: String, now: Date = Date()) throws -> StepStart {
        let key = TaskStep.key(tool, arguments)
        return try transaction {
            try check(claim)
            let known = try step(claim.run, key)
            if let known {
                switch known.state {
                case .finished: return .already(known.result ?? "{}")
                case .unclear: return .unclear
                case .started, .asking: throw TaskStoreError.stale
                case .allowed: break
                }
            } else if try steps(claim.run).contains(where: { $0.tool == tool && $0.state == .unclear }) {
                // Other words for the same thing: as long as one of its calls is unclear, none of this tool goes by unasked.
                return .unclear
            }
            let card = known?.card
            try save(TaskStep(key: key, tool: tool, arguments: arguments, state: .started, card: card, result: nil, note: known?.note, started: now), run: claim.run)
            return .go(card: card)
        }
    }
    /// The call waits for the person's yes to `card`; the run asks and ends its turn.
    public func holdStep(_ claim: TaskClaim, tool: String, arguments: String, card: String, question: TaskQuestion, note: String? = nil, now: Date = Date()) throws {
        let key = TaskStep.key(tool, arguments)
        try transaction {
            try check(claim)
            try save(TaskStep(key: key, tool: tool, arguments: arguments, state: .asking, card: card, result: nil, note: note, started: now), run: claim.run)
            try ask(claim, question)
        }
    }
    /// The yes to one of Pi's questions counts once; asked again, it needs another. `true`: it counts now.
    public func useYes(_ claim: TaskClaim, tool: String, key: String, question: UUID, now: Date = Date()) throws -> Bool {
        let arguments = key + " " + question.uuidString, id = TaskStep.key(tool, arguments)
        return try transaction {
            try check(claim)
            guard try step(claim.run, id) == nil else { return false }
            try save(TaskStep(key: id, tool: tool, arguments: arguments, state: .finished, card: nil, result: "{}", started: now), run: claim.run)
            return true
        }
    }
    /// What came of a started call. Also after Stop: the truth about an action does not depend on who still wants it.
    /// `nil`: nothing happened, so it may be tried again.
    public func endStep(_ run: UUID, key: String, result: String?, unclear: Bool = false) throws {
        try transaction {
            guard var known = try step(run, key), known.state == .started else { return }
            guard unclear || result != nil else { try dropStep(run, key); return }
            known.state = unclear ? .unclear : .finished; known.result = result
            try save(known, run: run)
        }
    }
    /// After a restart, from the run journal: whether an unclear call happened (`true`), did not (`false`) or stays unclear.
    public func settleStep(_ run: UUID, key: String, happened: Bool, result: String? = nil) throws {
        try transaction {
            guard var known = try step(run, key), known.state == .unclear else { return }
            guard happened else { try dropStep(run, key); return }
            known.state = .finished; known.result = result ?? known.result
            try save(known, run: run)
        }
    }
    /// A saved mail draft that is no longer there may be saved again: its call is forgotten.
    public func forget(_ run: UUID, tool: String, resultNaming text: String) throws {
        try transaction { for step in try steps(run) where step.tool == tool && step.result?.contains(text) == true { try dropStep(run, step.key) } }
    }
    /// The yes no longer fits what is there: it is worth nothing from now on.
    func lapse(_ run: UUID, key: String) throws { try transaction { if try step(run, key)?.state == .allowed { try dropStep(run, key) } } }
    /// The call the person said yes to and that was not made yet.
    public func allowedStep(_ run: UUID) throws -> TaskStep? { try steps(run).first { $0.state == .allowed } }

    // MARK: Storage

    public func owns(_ claim: TaskClaim) throws -> Bool {
        do { try check(claim); return true } catch TaskStoreError.stale { return false }
    }
    private func check(_ claim: TaskClaim) throws {
        let run = try run(claim.run)
        guard run.state == .working, run.token == claim.token else { throw TaskStoreError.stale }
    }
    @discardableResult
    private func owned(_ claim: TaskClaim, _ body: (inout TaskRun) throws -> Void) throws -> TaskRun {
        try change(claim.run) { run in
            guard run.state == .working, run.token == claim.token else { throw TaskStoreError.stale }
            try body(&run)
        }
    }
    @discardableResult
    private func change(_ id: UUID, _ body: (inout TaskRun) throws -> Void) throws -> TaskRun {
        try transaction {
            var run = try self.run(id)
            let before = run
            try body(&run)
            guard run != before else { return run }
            if run.state != before.state { run.seen = run.state != .needsYou && run.state != .done }
            if run.state != .working { run.token = nil; run.process = nil }
            run.updated = Date()
            try db.run("UPDATE runs SET state=?,record=? WHERE id=?", [.text(run.state.rawValue), .text(try Self.encode(run)), .text(id.uuidString)])
            return run
        }
    }
    private var inTransaction = false
    func transaction<T>(_ body: () throws -> T) throws -> T {
        if inTransaction { return try body() }
        do {
            try db.exec("BEGIN IMMEDIATE")
            inTransaction = true
            defer { inTransaction = false }
            do {
                let value = try body()
                try db.exec("COMMIT")
                return value
            } catch { try? db.exec("ROLLBACK"); throw error }
        } catch let error as TaskStoreError { throw error } catch { throw TaskStoreError.persistenceFailed }
    }
    private func tasks(_ condition: String, _ arguments: [SQLiteDB.Value] = []) throws -> [PippaTask] { try records("SELECT record FROM tasks " + condition, arguments) }
    private func runs(_ condition: String, _ arguments: [SQLiteDB.Value] = []) throws -> [TaskRun] { try records("SELECT record FROM runs " + condition, arguments) }
    private func steps(_ condition: String, _ arguments: [SQLiteDB.Value]) throws -> [TaskStep] { try records("SELECT record FROM steps " + condition, arguments) }
    private func step(_ run: UUID, _ key: String) throws -> TaskStep? { try steps("WHERE run=? AND key=?", [.text(run.uuidString), .text(key)]).first }
    private func save(_ step: TaskStep, run: UUID) throws {
        try db.run("INSERT INTO steps(run,key,record) VALUES(?,?,?) ON CONFLICT(run,key) DO UPDATE SET record=excluded.record",
                   [.text(run.uuidString), .text(step.key), .text(try Self.encode(step))])
    }
    private func dropStep(_ run: UUID, _ key: String) throws { try db.run("DELETE FROM steps WHERE run=? AND key=?", [.text(run.uuidString), .text(key)]) }
    private func records<T: Decodable>(_ sql: String, _ arguments: [SQLiteDB.Value]) throws -> [T] {
        do {
            return try db.query(sql, arguments).map { row in
                guard let text = row.first?.string, let record = try? JSONDecoder().decode(T.self, from: Data(text.utf8)) else { throw TaskStoreError.unreadable }
                return record
            }
        } catch let error as TaskStoreError { throw error } catch { throw TaskStoreError.persistenceFailed }
    }
    private static func encode(_ value: some Encodable) throws -> String { String(decoding: try JSONEncoder().encode(value), as: UTF8.self) }
    static func line(_ text: String, limit: Int) -> String {
        String(text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(limit))
    }
}
