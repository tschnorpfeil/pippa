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
                PRAGMA user_version=1;
                """)
        } catch let error as TaskStoreError { throw error } catch { throw TaskStoreError.persistenceFailed }
    }

    // MARK: Reading

    public func overviews() throws -> [TaskOverview] {
        let runs = Dictionary(grouping: try runs("ORDER BY created DESC, rowid DESC"), by: \.taskID)
        return try tasks("ORDER BY rowid DESC").map { TaskOverview(task: $0, runs: runs[$0.id] ?? []) }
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
    @discardableResult
    public func add(_ task: PippaTask, request: String, event: String = "start", now: Date = Date()) throws -> TaskOverview {
        var task = task
        task.title = Self.line(task.title, limit: 80)
        task.goal = task.goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !task.title.isEmpty, !task.goal.isEmpty, task.goal.utf8.count <= 16_384, (task.doneWhen?.utf8.count ?? 0) <= 4096, !request.isEmpty else {
            throw TaskStoreError.invalidRequest
        }
        return try transaction {
            if let id = try db.query("SELECT id FROM tasks WHERE request=?", [.text(request)]).first?.first?.string.flatMap(UUID.init) {
                return TaskOverview(task: try self.task(id), runs: try runs("WHERE task=? ORDER BY created DESC, rowid DESC", [.text(id.uuidString)]))
            }
            try db.run("INSERT INTO tasks(id,request,record) VALUES(?,?,?)", [.text(task.id.uuidString), .text(request), .text(try Self.encode(task))])
            let run = TaskRun(task: task.id, event: event, now: now)
            try db.run("INSERT INTO runs(id,task,event,state,created,record) VALUES(?,?,?,?,?,?)",
                       [.text(run.id.uuidString), .text(task.id.uuidString), .text(event), .text(run.state.rawValue), .real(now.timeIntervalSince1970), .text(try Self.encode(run))])
            return TaskOverview(task: task, runs: [run])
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
    public func claimNext(now: Date = Date(), except busy: Set<UUID> = [], allows: @Sendable (TaskAI) -> Bool = { _ in true }) throws -> (task: PippaTask, run: TaskRun, claim: TaskClaim)? {
        var found: (PippaTask, TaskRun)?
        for run in try openRuns() where !busy.contains(run.id) && (run.state == .queued || run.state == .waiting && (run.wake ?? .distantFuture) <= now) {
            let task = try task(run.taskID)
            if allows(task.ai) { found = (task, run); break }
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

    /// When the next waiting run is due.
    public func nextWake() throws -> Date? { try openRuns().filter { $0.state == .waiting }.compactMap(\.wake).min() }

    /// Pi has the message of this turn: the answer and the note about the interruption are told.
    public func told(_ claim: TaskClaim) throws { try owned(claim) { $0.begun = true; $0.answer = nil; $0.interrupted = false; $0.failures = 0 } }

    public func ask(_ claim: TaskClaim, _ question: TaskQuestion) throws {
        try owned(claim) { run in run.question = question; run.state = .needsYou; run.stalls = 0 }
    }
    public func wait(_ claim: TaskClaim, _ wait: TaskRun.Wait, until wake: Date) throws {
        try owned(claim) { run in run.wait = wait; run.wake = wake; run.state = .waiting; run.failures += 1 }
    }
    /// The person does not want to wait: the run tries again now.
    public func hurry(_ id: UUID) throws { try change(id) { run in if run.state == .waiting { run.wake = .distantPast } } }
    public func finish(_ claim: TaskClaim, result: String, now: Date = Date()) throws {
        let text = result.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 262_144 else { throw TaskStoreError.invalidRequest }
        try owned(claim) { run in run.result = text; run.state = .done; run.ended = now }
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
            try save(TaskStep(key: key, tool: tool, arguments: arguments, state: .started, card: card, result: nil, started: now), run: claim.run)
            return .go(card: card)
        }
    }
    /// The call waits for the person's yes to `card`; the run asks and ends its turn.
    public func holdStep(_ claim: TaskClaim, tool: String, arguments: String, card: String, question: TaskQuestion, now: Date = Date()) throws {
        let key = TaskStep.key(tool, arguments)
        try transaction {
            try check(claim)
            try save(TaskStep(key: key, tool: tool, arguments: arguments, state: .asking, card: card, result: nil, started: now), run: claim.run)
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
    private func transaction<T>(_ body: () throws -> T) throws -> T {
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
