import Darwin
import Foundation

// The run journal (docs/pippa-1.0.md "Journal, verification and undo for whole runs"): one row per action of an
// `undoable`, `irreversible` or `external` tool in one answer (a run), in the same `journal.sqlite` as the reminder
// journal and the file jobs. A row is `dispatched` on disk before the native call starts, is checked against the
// source afterwards, and a whole run is undone backwards, one unchanged object at a time.

extension PippaActionClass: Codable {}

/// What an action touched, by an identity that survives restarts: `kind` names the recipe (`event`, `reminder`,
/// `file.create`, a later `mail.move`, …), `fields` hold the identity (EventKit identifier and fingerprint, a file's path
/// with its `DurableFileIdentity`, a mail's account, mailbox and Message-ID).
public struct RunObject: Codable, Sendable, Equatable {
    public var kind: String
    public var fields: [String: String]
    public init(kind: String, fields: [String: String]) { self.kind = kind; self.fields = fields }

    /// The one field that names the object (EventKit identifier, path, Message-ID), stored in its own column.
    public var key: String? { fields["identifier"] ?? fields["messageID"] ?? fields["path"] }

    /// An event or reminder Pippa created, with the fingerprint and modification time Undo compares against.
    public static func created(_ item: CreatedItem) -> RunObject {
        var fields = ["identifier": item.identifier]
        fields["fingerprint"] = item.fingerprint
        fields["modified"] = item.modified.map { String($0.timeIntervalSinceReferenceDate) }
        return RunObject(kind: item.integration == .calendar ? "event" : "reminder", fields: fields)
    }

    /// A mail message: `kind` is the tool's own (for example `mail.move`); the mailbox it is in goes in before/after.
    public static func mailMessage(kind: String, account: String, mailbox: String, messageID: String) -> RunObject {
        RunObject(kind: kind, fields: ["account": account, "mailbox": mailbox, "messageID": messageID])
    }

    /// A file at `path` with its content identity, if it could be read.
    public static func file(kind: String, path: String, identity: DurableFileIdentity?, extra: [String: String] = [:]) -> RunObject {
        var fields = extra
        fields["path"] = path
        if let identity {
            fields["size"] = String(identity.size); fields["modified"] = String(identity.modified.timeIntervalSinceReferenceDate)
            fields["device"] = String(identity.device); fields["inode"] = String(identity.inode); fields["sha256"] = identity.sha256
        }
        return RunObject(kind: kind, fields: fields)
    }

    /// A folder at `path`, identified by device and inode (its content may change without it moving).
    static func folder(kind: String, path: String, entry: (device: UInt64, inode: UInt64), extra: [String: String] = [:]) -> RunObject {
        var fields = extra
        fields["path"] = path; fields["folder"] = "1"
        fields["device"] = String(entry.device); fields["inode"] = String(entry.inode)
        return RunObject(kind: kind, fields: fields)
    }

    public var createdItem: CreatedItem? {
        guard let identifier = fields["identifier"], kind == "event" || kind == "reminder" else { return nil }
        return CreatedItem(integration: kind == "event" ? .calendar : .reminders, identifier: identifier,
                           modified: fields["modified"].flatMap(Double.init).map(Date.init(timeIntervalSinceReferenceDate:)),
                           fingerprint: fields["fingerprint"])
    }

    public var fileIdentity: DurableFileIdentity? {
        guard let size = fields["size"].flatMap(Int64.init), let modified = fields["modified"].flatMap(Double.init),
              let device = fields["device"].flatMap(UInt64.init), let inode = fields["inode"].flatMap(UInt64.init),
              let sha256 = fields["sha256"] else { return nil }
        return DurableFileIdentity(size: size, modified: Date(timeIntervalSinceReferenceDate: modified), device: device, inode: inode, sha256: sha256)
    }
}

/// One row of the run journal.
public struct RunAction: Sendable, Equatable, Identifiable {
    public enum State: String, Codable, Sendable { case planned, dispatched, done, unclear, undone, undoFailed = "undo_failed" }
    public let id: UUID
    /// The answer's turn id.
    public let run: UUID
    /// Order within the run, from 1.
    public let order: Int
    public let tool: String
    public let actionClass: PippaActionClass
    public var object: RunObject
    /// Where it was before and where it is after, e.g. `["mailbox": "INBOX"]` → `["mailbox": "Archive"]`.
    public var before: [String: String]?
    public var after: [String: String]?
    public var state: State
    /// The receipt's name for it ("Fri 14 Nov, 09:00 – Dentist"), for the note to the model after Undo.
    public var label: String
    /// `true`: read back and it matched; `false`: read back and it did not (the row is unclear); `nil`: not checkable.
    public var verified: Bool?
    /// unclear: mismatch, unconfirmed, interrupted. After Undo: changed (left as it is), gone, failed.
    public var note: String?
    public let created: Date
    public var updated: Date
}

/// A row to add: the tool names the object; the journal assigns run order and timestamps.
public struct RunActionDraft: Sendable {
    public var id: UUID
    public var tool: String
    public var actionClass: PippaActionClass
    public var object: RunObject
    public var before: [String: String]?
    public var after: [String: String]?
    public var label: String
    public init(id: UUID = UUID(), tool: String, actionClass: PippaActionClass? = nil, object: RunObject,
                before: [String: String]? = nil, after: [String: String]? = nil, label: String) {
        self.id = id; self.tool = tool; self.actionClass = actionClass ?? PippaActionClasses.of(tool) ?? .undoable
        self.object = object; self.before = before; self.after = after; self.label = label
    }
}

/// What Pippa found when she read the object back after the action.
public struct RunActionResult: Sendable {
    public var id: UUID
    /// `true` matched, `false` did not match (→ unclear), `nil` nothing to read back.
    public var verified: Bool?
    /// The identity as it is now (for example the new file's identity, or the created event's identifier).
    public var object: RunObject?
    public var after: [String: String]?
    public init(id: UUID, verified: Bool?, object: RunObject? = nil, after: [String: String]? = nil) {
        self.id = id; self.verified = verified; self.object = object; self.after = after
    }
}

/// What one undo step did. `changed`: the object was changed since Pippa touched it, so it stays. `nothing`: an unclear
/// row whose action provably did not happen (a mail move found back in its source): nothing to undo. `inBoth`: a mail
/// move whose mail is live in both folders (IMAP copied but did not delete); the row becomes unclear, nothing is deleted.
/// `unclear`: Mail did not answer in time, so whether it went back is not known (`MailMover.undoNoAnswerNote`); never
/// retried, looked at once more later (`resolveUnclearMailRows`). `unanswered`: Mail did not answer before anything was
/// put back, so nothing moved; the row keeps its state and note and Undo can be pressed again. `noIdentity`: an unclear
/// mail move found in the target, but without Mail's id there from the move's read-back or the later look; nothing
/// moved, the row stays unclear as it was.
public enum RunUndoOutcome: String, Sendable { case undone, gone, changed, failed, nothing, inBoth = "in_both", unclear, unanswered, noIdentity = "no_identity" }
/// Puts one row back, only if its object is unchanged since Pippa touched it. Supplied per kind by the tool.
public typealias RunUndoRecipe = @Sendable (RunAction) async -> RunUndoOutcome
/// Puts several rows of one kind back in one step (mail moves go back in batches), `rows` in undo order. It also gets
/// the kind's unclear rows, to look at them once more. A row without an outcome counts as failed.
public typealias RunUndoBatchRecipe = @Sendable ([RunAction]) async -> [UUID: RunUndoOutcome]

public struct RunUndoReport: Sendable, Equatable {
    public var undone: [RunAction] = []
    public var left: [RunAction] = []
    public var failed: [RunAction] = []
    /// Rows Undo left unclear (`RunUndoOutcome.inBoth`, `.unclear`, `.noIdentity`).
    public var unclear: [RunAction] = []
    /// Rows Undo did not touch because Mail did not answer in time (`RunUndoOutcome.unanswered`): as they were.
    public var unanswered: [RunAction] = []
}

/// Counts for the one receipt under an answer, from its rows.
public struct RunSummary: Codable, Sendable, Equatable {
    public var run: UUID
    /// Rows that did, or may have done, something.
    public var changes: Int
    public var checked: Int
    public var unclear: Int
    /// Done rows with an undo recipe that Undo has not tried yet.
    public var undoable: Int
    public var undone: Int
    /// Left by Undo because they changed since.
    public var left: Int
    public var failed: Int
    /// Rows that are mail moves (`mail.move`); `nil` when there are none (and in receipts saved before mail moves).
    public var mailMoves: Int?
    /// Steps in other apps (`app_use`), counted apart from `changes`: Pippa cannot tell what the app made of them and
    /// cannot undo them. `nil` when there are none.
    public var appSteps: Int?
    public var appUnclear: Int?
    public init(run: UUID, changes: Int = 0, checked: Int = 0, unclear: Int = 0, undoable: Int = 0, undone: Int = 0, left: Int = 0, failed: Int = 0,
                mailMoves: Int? = nil, appSteps: Int? = nil, appUnclear: Int? = nil) {
        self.run = run; self.changes = changes; self.checked = checked; self.unclear = unclear; self.undoable = undoable
        self.undone = undone; self.left = left; self.failed = failed; self.mailMoves = mailMoves
        self.appSteps = appSteps; self.appUnclear = appUnclear
    }

    public init(run: UUID, rows: [RunAction], canUndo: (String) -> Bool) {
        self.init(run: run)
        for row in rows where row.happened {
            if row.tool == PippaMCPAppUseTool.name {
                appSteps = (appSteps ?? 0) + 1
                if row.state != .done { appUnclear = (appUnclear ?? 0) + 1 }
                continue
            }
            changes += 1
            if row.object.kind == MailMover.kind { mailMoves = (mailMoves ?? 0) + 1 }
            if row.verified == true { checked += 1 }
            switch row.state {
            case .dispatched, .unclear: unclear += 1
            case .undone: undone += 1
            case .undoFailed: failed += 1
            case .done where row.note == "changed": left += 1
            case .done where canUndo(row.object.kind): undoable += 1
            default: break
            }
        }
    }

    /// Undo was pressed for this run, or for one of its receipts.
    public var undoTried: Bool { undone + left + failed > 0 }
    /// Nothing is left to undo after an Undo: only then the receipt reads as the outcome of Undo.
    public var undoFinished: Bool { undoTried && undoable == 0 }

    /// Whether the run receipt shows next to the answer's own receipts: when the answer changed more than one thing,
    /// something is unclear, nothing else names the change, or the run can undo more than the receipts offer. Rows Undo
    /// already tried count on both sides, so a receipt shown for its Undo stays to show the outcome.
    public func shows(beside receipts: [PippaMCPWriteReceipt]) -> Bool {
        if appSteps != nil { return true }
        let offered = receipts.filter { $0.outcome == "done" && $0.created != nil }.count
        return changes > 0 && (changes > 1 || unclear > 0 || receipts.isEmpty || undoable + undone + left + failed > offered)
    }
}

private extension RunAction {
    /// It did, or may have done, something. A row found never carried out (`not_moved`) changed nothing. A folder made for
    /// files that moved is part of their moves: 120 files in a new folder are 120 changes.
    var happened: Bool { state != .planned && note != "not_moved" && object.kind != RunFileRecipes.folderKind }
}

/// One change of an answer, for the list under its receipt: what it touched, how it stands and where to look at it.
public struct RunChange: Sendable, Equatable, Identifiable {
    /// In the order of the list: what the person should look at comes first.
    public enum Standing: Int, Sendable { case unclear, failed, left, done, undone }
    public enum Place: Sendable, Equatable { case calendar, reminders, mail(message: String?), file(path: String) }
    public var id: UUID
    public var name: String
    public var standing: Standing
    /// `nil`: nothing Pippa could open (a step on a website, in another app or in the shell).
    public var place: Place?
    /// Mails moved between the same two folders are one line.
    public var mails = 0

    public init(id: UUID = UUID(), name: String, standing: Standing, place: Place? = nil, mails: Int = 0) {
        self.id = id; self.name = name; self.standing = standing; self.place = place; self.mails = mails
    }

    init(_ row: RunAction) {
        let fields = row.object.fields
        let standing: Standing = switch row.state {
        case .undone: .undone
        case .undoFailed: .failed
        case .done: row.note == "changed" ? .left : .done
        case .planned, .dispatched, .unclear: .unclear
        }
        let place: Place? = switch row.object.kind.split(separator: ".").first {
        case "event": .calendar
        case "reminder": .reminders
        case "mail": .mail(message: fields["messageID"])
        case "file": fields["path"].map { .file(path: $0) }
        default: nil
        }
        self.init(id: row.id, name: row.label, standing: standing, place: place, mails: row.object.kind == MailMover.kind ? 1 : 0)
    }

    public static func list(_ rows: [RunAction]) -> [RunChange] { sorted(rows.filter(\.happened).map(RunChange.init)) }

    /// What needs the person first, else in the order it happened.
    public static func sorted(_ changes: [RunChange]) -> [RunChange] {
        var list: [RunChange] = []
        for change in changes {
            // Each unclear mail keeps its own line: it can be opened and looked at.
            if change.mails > 0, change.standing != .unclear, let same = list.firstIndex(where: { $0.mails > 0 && $0.name == change.name && $0.standing == change.standing }) {
                list[same].mails += 1
                list[same].place = .mail(message: nil)
            } else { list.append(change) }
        }
        return list.enumerated().sorted { ($0.element.standing.rawValue, $0.offset) < ($1.element.standing.rawValue, $1.offset) }.map(\.element)
    }
}

public enum RunJournalError: Error, Sendable { case invalidState, busy }

extension Executor {
    /// Rows older than this are pruned at open, like the backup copies (`BACKUP_DAYS` in pippa-assist.ts).
    public static let runRetentionDays = 30

    static let runActionSchema = """
        CREATE TABLE IF NOT EXISTS run_actions(
            id TEXT PRIMARY KEY, run TEXT NOT NULL, seq INTEGER NOT NULL, tool TEXT NOT NULL, class TEXT NOT NULL,
            kind TEXT NOT NULL, object_key TEXT, object TEXT NOT NULL, before TEXT, after TEXT, state TEXT NOT NULL,
            label TEXT NOT NULL, verified INTEGER, note TEXT, process_session TEXT NOT NULL, created REAL NOT NULL,
            updated REAL NOT NULL, step TEXT, UNIQUE(run, seq));
        CREATE INDEX IF NOT EXISTS run_actions_state ON run_actions(state);
        CREATE INDEX IF NOT EXISTS run_actions_key ON run_actions(object_key);
        """

    // MARK: Writing

    /// Adds rows at the end of `run` in one transaction. `dispatched: true` for a single native call that starts right
    /// after this returns: the row is on disk before it. A batch is planned first and dispatched per step.
    @discardableResult
    public func planRunActions(run: UUID, _ drafts: [RunActionDraft], dispatched: Bool = false) throws -> [RunAction] {
        try runTransaction {
            var seq = Int(try db.query("SELECT COALESCE(MAX(seq), 0) FROM run_actions WHERE run=?", [.text(run.uuidString)]).first?.first?.int ?? 0)
            let now = self.now()
            return try drafts.map { draft in
                seq += 1
                let row = RunAction(id: draft.id, run: run, order: seq, tool: draft.tool, actionClass: draft.actionClass, object: draft.object,
                                    before: draft.before, after: draft.after, state: dispatched ? .dispatched : .planned, label: draft.label,
                                    verified: nil, note: nil, created: now, updated: now)
                try db.run("""
                    INSERT INTO run_actions(id,run,seq,tool,class,kind,object_key,object,before,after,state,label,verified,note,process_session,created,updated,step)
                    VALUES(?,?,?,?,?,?,?,?,?,?,?,?,NULL,NULL,?,?,?,?)
                    """, [.text(row.id.uuidString), .text(run.uuidString), .int(Int64(seq)), .text(row.tool), .text(row.actionClass.rawValue),
                          .text(row.object.kind), row.object.key.map { .text($0) } ?? .null, .text(Self.encode(row.object.fields)),
                          Self.optional(row.before), Self.optional(row.after), .text(row.state.rawValue), .text(row.label),
                          .text(nativeSessionID.uuidString), .real(now.timeIntervalSince1970), .real(now.timeIntervalSince1970),
                          TaskStep.current.map { .text($0) } ?? .null])
                return row
            }
        }
    }

    /// planned → dispatched, committed before the native calls start. A row in another state is refused as a whole.
    public func dispatchRunActions(_ ids: [UUID]) throws {
        try runTransaction {
            for id in ids {
                guard try row(id)?.state == .planned else { throw RunJournalError.invalidState }
                try setState(id, .dispatched)
            }
        }
    }

    /// After the native calls: what the read-back found. Matched or not checkable → done; a mismatch → unclear.
    @discardableResult
    public func completeRunActions(_ results: [RunActionResult]) throws -> [RunAction] {
        try runTransaction {
            try results.map { result in
                guard var row = try row(result.id), [.dispatched, .unclear].contains(row.state) else { throw RunJournalError.invalidState }
                row.verified = result.verified
                if let object = result.object { row.object = object }
                if let after = result.after { row.after = after }
                row.state = result.verified == false ? .unclear : .done
                row.note = result.verified == false ? "mismatch" : nil
                try save(row)
                return row
            }
        }
    }

    /// The native call ended without proof of its outcome: unclear, never repeated.
    public func unclearRunActions(_ ids: [UUID], note: String = "unconfirmed") throws {
        try runTransaction {
            for id in ids {
                guard var row = try row(id), [.planned, .dispatched].contains(row.state) else { continue }
                row.state = .unclear; row.note = note
                try save(row)
            }
        }
    }

    /// The call provably changed nothing (refused before dispatch, stopped, invalid): the row goes.
    public func dropRunActions(_ ids: [UUID]) throws {
        try runTransaction {
            for id in ids {
                try db.run("DELETE FROM run_actions WHERE id=? AND state IN ('planned','dispatched') AND process_session=?",
                           [.text(id.uuidString), .text(nativeSessionID.uuidString)])
            }
        }
    }

    /// File changes Pi made (`pippa-change` from pippa-assist.ts: a write with a kept copy, a new file, a new folder, a
    /// move, the Trash). Pi changed them before Pippa heard of it, so each is recorded done or unclear after reading it back.
    @discardableResult
    public func recordFileChanges(run: UUID, entry json: String) throws -> [RunAction] {
        guard let record = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
              let changes = record["changes"] as? [[String: Any]] else { return [] }
        let tool = record["tool"] as? String ?? "write"
        var drafts: [RunActionDraft] = [], results: [Bool?] = [], failed: Set<UUID> = []
        for change in changes {
            func path(_ key: String) -> String? { (change[key] as? String).flatMap { $0.hasPrefix("/") ? $0 : nil } }
            var kind = change["kind"] as? String
            let file: String?, extra: [String: String], before: [String: String]?
            switch kind {
            case "external":
                // A shell command the person allowed online: it left the Mac, nothing to read back or undo.
                guard let label = change["label"] as? String, !label.isEmpty else { continue }
                let draft = RunActionDraft(tool: tool, actionClass: .external, object: RunObject(kind: "shell.online", fields: [:]),
                                           label: String(label.prefix(200)))
                // Failed or stopped after it started: it may have sent something, so its outcome is unclear.
                if change["unclear"] as? Bool == true { failed.insert(draft.id) }
                drafts.append(draft)
                results.append(nil)
                continue
            case "restore":
                guard let target = path("file"), let copy = path("copy") else { continue }
                file = target; extra = ["copy": copy]; before = ["copy": copy]
            case "create", "folder":
                file = path("file"); extra = [:]; before = nil
            case "move", "trash":
                guard let from = path("from") else { continue }
                file = path("to"); extra = ["from": from]; before = ["path": from]
            default: continue
            }
            guard let file, let current = kind else { continue }
            let url = URL(fileURLWithPath: file)
            let identity = try? DurableFileIdentity.capture(url)
            let folder = identity == nil ? RunFileRecipes.folderEntry(file) : nil
            // Read back: the file or folder is where Pi says, and for a move the old place is empty (a case-only rename
            // keeps the same entry under the new name).
            var matched = identity != nil || folder != nil
            if current == "restore", let copy = extra["copy"] { matched = matched && FileManager.default.fileExists(atPath: copy) }
            if current == "move" || current == "trash", let from = extra["from"] {
                matched = matched && RunFileRecipes.vacated(from, by: file)
                // Moved to another volume (copied, then the original removed): it cannot be renamed back safely.
                if current == "move", RunFileRecipes.volume(of: file) != RunFileRecipes.volume(of: (from as NSString).deletingLastPathComponent) {
                    kind = "move.otherVolume"
                }
            }
            // Changed again in the same answer (two edits, a new file then edited): the row that is there already says how
            // to take it all back, to the version before the answer. Only the identity Undo compares against moves on.
            // Only when the new kept copy is what Pippa wrote before: otherwise the person saved in between, and one row
            // for both would take their work back too.
            var expected = identity, fields = extra
            if current == "restore" || current == "create", let now = expected {
                let wrote = change["sha256"] as? String ?? now.sha256
                if current == "restore", matched, let copy = extra["copy"],
                   let found = try? DurableFileIdentity.capture(URL(fileURLWithPath: copy)).sha256,
                   try absorbFileChange(run: run, path: file, identity: now, copy: found, wrote: wrote) { continue }
                fields["wrote"] = wrote
                // Saved over before Pippa could read it back: Undo then finds it changed.
                expected = DurableFileIdentity(size: now.size, modified: now.modified, device: now.device, inode: now.inode, sha256: wrote)
            }
            let name = "file." + (kind ?? current)
            let object = folder.map { RunObject.folder(kind: name, path: file, entry: $0, extra: fields) }
                ?? .file(kind: name, path: file, identity: expected, extra: fields)
            drafts.append(RunActionDraft(tool: tool, object: object, before: before, after: ["path": file], label: url.lastPathComponent))
            results.append(matched)
        }
        guard !drafts.isEmpty else { return [] }
        let rows = try planRunActions(run: run, drafts, dispatched: true)
        try unclearRunActions(Array(failed))
        _ = try completeRunActions(zip(rows, results).filter { !failed.contains($0.0.id) }.map { RunActionResult(id: $0.id, verified: $1) })
        return try runActions(run: run).filter { row in rows.contains { $0.id == row.id } }
    }

    /// `true`: the run has a done row that restores or removes the file at `path`, and `copy` (the version just kept)
    /// is what that row wrote, so nobody else saved in between. The row then expects what was written now.
    private func absorbFileChange(run: UUID, path: String, identity: DurableFileIdentity, copy: String, wrote: String) throws -> Bool {
        try runTransaction {
            // By the real path: a saved document's row and Pi's change may spell the same folder differently.
            func real(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().path }
            let target = real(path)
            // A row Pippa's own tools added (`save_document`) names what it wrote by the file's hash.
            guard var row = try rows("WHERE run=? ORDER BY seq DESC", [.text(run.uuidString)]).first(where: { $0.object.fields["path"].map(real) == target }),
                  row.state == .done, ["file.restore", "file.create"].contains(row.object.kind),
                  (row.object.fields["wrote"] ?? row.object.fields["sha256"]) == copy, let kept = row.object.fields["path"] else { return false }
            var extra = ["wrote": wrote]
            extra["copy"] = row.object.fields["copy"]
            let expected = DurableFileIdentity(size: identity.size, modified: identity.modified, device: identity.device,
                                               inode: identity.inode, sha256: wrote)
            row.object = .file(kind: row.object.kind, path: kept, identity: expected, extra: extra)
            try save(row)
            return true
        }
    }

    /// Undo for the one file a card shows: its rows of `run`, newest first, each only if the file is unchanged since
    /// Pippa wrote it. `partly`: the last change was taken back, an earlier one stays because the person saved in
    /// between. `nil`: nothing to take back (pruned, or already undone).
    public func undoFile(run: UUID, path: String, recipe: @Sendable (String) -> RunUndoRecipe?) async throws -> (outcome: RunUndoOutcome, partly: Bool)? {
        try beginRunUndo(run)
        defer { endRunUndo(run) }
        let found = try runActions(run: run).reversed().filter { $0.object.key == path && $0.state == .done && $0.note != "changed" }
        var result: (outcome: RunUndoOutcome, partly: Bool)?
        for row in found {
            guard let undo = recipe(row.object.kind) else { continue }
            let outcome = await undo(row)
            try runTransaction { try save(Self.applying(outcome, to: row)) }
            result = (outcome, result?.outcome == .undone && outcome != .undone)
            if outcome != .undone { break }
        }
        return result
    }

    /// The person's Undo on one receipt row of `run`, or a stop that took the object back: its row in that run takes the
    /// same outcome as Undo of the whole answer would give it. Other runs are never touched.
    public func markRunObject(run: UUID, key: String, _ outcome: RunUndoOutcome) throws {
        try runTransaction {
            for row in try rows("WHERE run=? AND object_key=? AND state='done'", [.text(run.uuidString), .text(key)]) {
                try save(Self.applying(outcome, to: row))
            }
        }
    }

    private static func applying(_ outcome: RunUndoOutcome, to row: RunAction) -> RunAction {
        var row = row
        switch outcome {
        case .undone, .gone: row.state = .undone; row.note = outcome == .gone ? "gone" : nil
        case .changed: row.note = "changed"
        case .failed: row.state = .undoFailed; row.note = "failed"
        case .nothing: row.state = .undone; row.note = "not_moved"
        case .inBoth: row.state = .unclear; row.note = MailMover.inBothNote
        case .unclear: row.state = .unclear; row.note = MailMover.undoNoAnswerNote
        case .unanswered, .noIdentity: break
        }
        return row
    }

    /// What one more look at unclear mail rows found (`MailMover.recheck`): moved → done and verified, not moved → as
    /// Undo's `nothing`, undone → undone, not undone → done again (Undo can be pressed again). Only rows still unclear
    /// change; nothing was moved for this.
    public func resolveUnclearMailRows(_ found: [UUID: MailMover.Recheck]) throws {
        try runTransaction {
            for (id, recheck) in found {
                guard var row = try row(id), row.state == .unclear, row.object.kind == MailMover.kind else { continue }
                switch recheck {
                case .moved(let mailID):
                    row.state = .done; row.note = nil; row.verified = true
                    row.object.fields["mailID"] = String(mailID)
                case .notMoved: row = Self.applying(.nothing, to: row)
                case .undone: row = Self.applying(.undone, to: row)
                case .notUndone: row.state = .done; row.note = nil
                }
                try save(row)
            }
        }
    }

    // MARK: Reading

    /// The run's rows in order. A row still `dispatched` by an earlier Pippa process (it died during the call) is
    /// reported, and stored, as unclear: nothing repeats it.
    public func runActions(run: UUID) throws -> [RunAction] {
        try runTransaction {
            try closeInterruptedRunActions()
            return try rows("WHERE run=? ORDER BY seq", [.text(run.uuidString)])
        }
    }

    /// The rows one call of a task wrote (`TaskStep.key`).
    func runActions(run: UUID, step: String) throws -> [RunAction] {
        try rows("WHERE run=? AND step=? ORDER BY seq", [.text(run.uuidString), .text(step)])
    }
    public func runActions(runs: [UUID]) throws -> [UUID: [RunAction]] {
        var result: [UUID: [RunAction]] = [:]
        for run in Set(runs) { result[run] = try runActions(run: run) }
        return result
    }

    // MARK: Undo

    /// One Undo per answer at a time, for the whole answer and for its single receipts alike: both reach the same
    /// objects. Throws `busy` while another Undo of `run` runs.
    public func beginRunUndo(_ run: UUID) throws {
        guard !undoingRuns.contains(run) else { throw RunJournalError.busy }
        undoingRuns.insert(run)
    }
    public func endRunUndo(_ run: UUID) { undoingRuns.remove(run) }

    /// Goes backwards through the run's done rows. Each step runs only if its recipe finds the object unchanged since
    /// Pippa touched it; the rest of the run continues either way. Consecutive rows of a kind with a `batch` recipe go
    /// in one step, together with that kind's unclear rows. One Undo per run at a time.
    public func undoRun(_ run: UUID, recipe: @Sendable (String) -> RunUndoRecipe?,
                        batch: @Sendable (String) -> RunUndoBatchRecipe? = { _ in nil }) async throws -> RunUndoReport {
        try beginRunUndo(run)
        defer { endRunUndo(run) }
        var report = RunUndoReport()
        func record(_ row: RunAction, _ outcome: RunUndoOutcome) throws {
            // Only from the state it was taken in: a concurrent single-row Undo may have finished it meanwhile.
            guard let stored = try runTransaction({ try self.row(row.id) }), stored.state == row.state else { return }
            let current = Self.applying(outcome, to: stored)
            switch outcome {
            case .undone, .gone: report.undone.append(current)
            case .changed: report.left.append(current)
            case .failed: report.failed.append(current)
            case .inBoth, .unclear, .noIdentity: report.unclear.append(current)
            case .unanswered: report.unanswered.append(current)
            case .nothing: break
            }
            try runTransaction { try save(current) }
        }
        let rows = try runActions(run: run).reversed().filter { row in
            row.note != "changed" && (row.state == .done || (row.state == .unclear && batch(row.object.kind) != nil))
        }
        var index = 0
        while index < rows.count {
            let row = rows[index]
            if let many = batch(row.object.kind) {
                var end = index
                while end < rows.count, rows[end].object.kind == row.object.kind { end += 1 }
                let group = Array(rows[index..<end])
                index = end
                let outcomes = await many(group)
                for member in group { try record(member, outcomes[member.id] ?? .failed) }
                continue
            }
            index += 1
            guard let undo = recipe(row.object.kind) else { continue }
            try record(row, await undo(row))
        }
        return report
    }

    // MARK: Pruning

    /// Rows not touched for `runRetentionDays` go, by the journal's clock. Runs when the journal opens.
    static func pruneRunActions(_ db: SQLiteDB, now: Date) throws {
        let cutoff = now.addingTimeInterval(-Double(runRetentionDays) * 86_400)
        try db.run("DELETE FROM run_actions WHERE updated < ?", [.real(cutoff.timeIntervalSince1970)])
    }

    // MARK: Storage

    private func closeInterruptedRunActions() throws {
        for var row in try rows("WHERE state='dispatched' AND process_session!=?", [.text(nativeSessionID.uuidString)]) {
            row.state = .unclear; row.note = "interrupted"
            try save(row)
        }
    }

    private func row(_ id: UUID) throws -> RunAction? { try rows("WHERE id=?", [.text(id.uuidString)]).first }

    private func setState(_ id: UUID, _ state: RunAction.State) throws {
        try db.run("UPDATE run_actions SET state=?, updated=? WHERE id=?", [.text(state.rawValue), .real(now().timeIntervalSince1970), .text(id.uuidString)])
    }

    private func save(_ row: RunAction) throws {
        try db.run("UPDATE run_actions SET kind=?, object_key=?, object=?, after=?, state=?, verified=?, note=?, updated=? WHERE id=?",
                   [.text(row.object.kind), row.object.key.map { .text($0) } ?? .null, .text(Self.encode(row.object.fields)),
                    Self.optional(row.after), .text(row.state.rawValue), row.verified.map { .int($0 ? 1 : 0) } ?? .null,
                    row.note.map { .text($0) } ?? .null, .real(now().timeIntervalSince1970), .text(row.id.uuidString)])
    }

    private func rows(_ condition: String, _ arguments: [SQLiteDB.Value]) throws -> [RunAction] {
        try db.query("SELECT id,run,seq,tool,class,kind,object,before,after,state,label,verified,note,created,updated FROM run_actions " + condition,
                     arguments).map { r in
            guard let id = r[0].string.flatMap(UUID.init), let run = r[1].string.flatMap(UUID.init), let seq = r[2].int,
                  let tool = r[3].string, let actionClass = r[4].string.flatMap(PippaActionClass.init), let kind = r[5].string,
                  let fields = r[6].string.flatMap(Self.decode), let state = r[9].string.flatMap(RunAction.State.init),
                  let label = r[10].string, case .real(let created) = r[13], case .real(let updated) = r[14] else {
                throw NativeReminderJournalError.unreadable
            }
            return RunAction(id: id, run: run, order: Int(seq), tool: tool, actionClass: actionClass, object: RunObject(kind: kind, fields: fields),
                             before: r[7].string.flatMap(Self.decode), after: r[8].string.flatMap(Self.decode), state: state, label: label,
                             verified: r[11].int.map { $0 != 0 }, note: r[12].string,
                             created: Date(timeIntervalSince1970: created), updated: Date(timeIntervalSince1970: updated))
        }
    }

    /// Every write holds BEGIN IMMEDIATE, so tool calls on other tasks and other Executor connections (the app, `--ask`)
    /// never interleave inside one transition. Nested use from a caller already in a transaction runs inline.
    private func runTransaction<Value>(_ body: () throws -> Value) throws -> Value {
        if inRunTransaction { return try body() }
        try db.exec("BEGIN IMMEDIATE")
        inRunTransaction = true
        var committed = false
        defer { inRunTransaction = false; if !committed { try? db.exec("ROLLBACK") } }
        let result = try body()
        try db.exec("COMMIT"); committed = true
        return result
    }

    private static func encode(_ fields: [String: String]) -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return String(decoding: (try? encoder.encode(fields)) ?? Data("{}".utf8), as: UTF8.self)
    }
    private static func decode(_ text: String) -> [String: String]? { try? JSONDecoder().decode([String: String].self, from: Data(text.utf8)) }
    private static func optional(_ fields: [String: String]?) -> SQLiteDB.Value { fields.map { .text(encode($0)) } ?? .null }
}

// MARK: Undo recipes for files

/// Undo for the file kinds Pi's changes produce. Each step first checks that the file or folder is still exactly where
/// and what Pippa recorded (path, inode, hash); anything else, including one that is gone or was moved away, stays and
/// counts as changed: Undo never recreates what the person removed.
public enum RunFileRecipes {
    /// A folder Pippa made for what she moved there.
    static let folderKind = "file.folder"

    public static func recipe(_ kind: String) -> RunUndoRecipe? {
        switch kind {
        case "file.create": return { row in undoCreate(row) }
        case "file.restore": return { row in undoRestore(row) }
        case "file.move", "file.trash": return { row in undoMove(row) }
        case folderKind: return { row in undoFolder(row) }
        // `file.move.otherVolume`: copied across volumes; it has a row, but no Undo.
        default: return nil
        }
    }

    /// Device and inode of a folder (not followed through a symlink); `nil` for anything else.
    static func folderEntry(_ path: String) -> (device: UInt64, inode: UInt64)? {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        return (UInt64(info.st_dev), UInt64(info.st_ino))
    }

    /// The volume of `path`, or of its nearest folder that still exists (the old place of a move may be gone).
    static func volume(of path: String) -> UInt64? {
        var info = stat(), path = path
        while lstat(path, &info) != 0 {
            guard path != "/", !path.isEmpty else { return nil }
            path = (path as NSString).deletingLastPathComponent
        }
        return UInt64(info.st_dev)
    }

    /// Nothing is at `from` any more, or only the same entry as `to` under another case or Unicode form of its name (such a
    /// rename on a volume that takes both for one): the folder lists the name of `to`, not that of `from`. By their bytes:
    /// Swift takes both Unicode forms for equal.
    static func vacated(_ from: String, by to: String) -> Bool {
        var a = stat(), b = stat()
        guard lstat(from, &a) == 0 else { return true }
        guard lstat(to, &b) == 0, a.st_dev == b.st_dev, a.st_ino == b.st_ino, !from.utf8.elementsEqual(to.utf8) else { return false }
        let parent = (from as NSString).deletingLastPathComponent, name = (from as NSString).lastPathComponent
        return !((try? FileManager.default.contentsOfDirectory(atPath: parent)) ?? [name]).contains { $0.utf8.elementsEqual(name.utf8) }
    }

    private static func unchanged(_ row: RunAction) -> RunUndoOutcome? {
        guard let path = row.object.fields["path"] else { return .failed }
        if row.object.fields["folder"] == "1" {
            guard let entry = folderEntry(path), String(entry.device) == row.object.fields["device"],
                  String(entry.inode) == row.object.fields["inode"] else { return .changed }
            return nil
        }
        guard let expected = row.object.fileIdentity, (try? DurableFileIdentity.capture(URL(fileURLWithPath: path))) == expected else { return .changed }
        return nil
    }

    static func undoCreate(_ row: RunAction) -> RunUndoOutcome {
        if let stop = unchanged(row) { return stop }
        do { try moveToTrash(URL(fileURLWithPath: row.object.fields["path"]!)); return .undone }
        catch { return .failed }
    }

    /// The folder goes once it is empty again: Undo goes backwards, so what was moved there is back already. With anything
    /// else in it, it stays. Finder's own `.DS_Store` is nothing of the person's.
    static func undoFolder(_ row: RunAction) -> RunUndoOutcome {
        if let stop = unchanged(row) { return stop }
        let path = row.object.fields["path"]!, finder = ".DS_Store"
        guard let inside = try? FileManager.default.contentsOfDirectory(atPath: path) else { return .failed }
        guard inside.allSatisfy({ $0 == finder }) else { return .changed }
        if !inside.isEmpty { unlink((path as NSString).appendingPathComponent(finder)) }
        // Refuses a folder that got something in it meanwhile.
        return rmdir(path) == 0 ? .undone : .failed
    }

    /// The old version comes back from the kept copy; the version Pi wrote goes to the Trash (never deleted).
    static func undoRestore(_ row: RunAction) -> RunUndoOutcome {
        if let stop = unchanged(row) { return stop }
        guard let copy = row.object.fields["copy"], FileManager.default.fileExists(atPath: copy) else { return .failed }
        let target = URL(fileURLWithPath: row.object.fields["path"]!)
        do {
            try moveToTrash(target)
            try FileManager.default.copyItem(at: URL(fileURLWithPath: copy), to: target)
            return .undone
        } catch { return .failed }
    }

    /// Back to the old place, only if it is free; never overwrites. A rename of only case or Unicode form goes back under its old name.
    static func undoMove(_ row: RunAction) -> RunUndoOutcome {
        if let stop = unchanged(row) { return stop }
        guard let from = row.object.fields["from"], let path = row.object.fields["path"] else { return .failed }
        guard vacated(from, by: path) else { return .changed }
        if FileManager.default.fileExists(atPath: from) {
            // The same entry under another form of its name: an exclusive rename would refuse its own name.
            return rename(path, from) == 0 ? .undone : .failed
        }
        try? FileManager.default.createDirectory(at: URL(fileURLWithPath: from).deletingLastPathComponent(), withIntermediateDirectories: true)
        return renamex_np(path, from, UInt32(RENAME_EXCL)) == 0 ? .undone : .failed
    }

    /// The Trash for Undo. Debug builds with `PIPPA_CHECK_TRASH` (set by PippaChecks) use that folder instead, so
    /// checks never touch the person's real Trash.
    static func moveToTrash(_ url: URL) throws {
        #if DEBUG
        if let folder = ProcessInfo.processInfo.environment["PIPPA_CHECK_TRASH"] {
            let trash = URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent(url.lastPathComponent))
            return
        }
        #endif
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }
}
