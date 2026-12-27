import AppKit
import PiRPC
import PippaCore

/// Pippa's MCP server for the app's own Pi processes. Starts at the first Pi start,
/// one endpoint and key per Pi process, revoked on Stop or incomplete completion. Reading happens here in the Pippa process, so every
/// system prompt (calendar, reminders, automation for Mail/Excel) names Pippa.
///
/// With `PIPPA_DEMO=1` only invented data (never real apps). `PIPPA_PI_MCP`: path to the extension, otherwise `pippa-mcp.ts`
/// in Pippa's extensions folder. Pi conversations require this endpoint; direct native utilities do not.
@MainActor
enum PippaMCPService {
    private static var server: PippaMCPServer?
    private static var startingServer: PippaMCPServer?
    private static var generation: UInt64 = 0

    /// What Pippa's readers read in this app run, in order; PiRPCChat collects it per answer.
    nonisolated static let readNotes = Notes<PippaMCPReadNote>()
    /// What Pippa's writers did (calendar, reminders, mail drafts, prepared files), for the receipt under the answer.
    nonisolated static let writeNotes = Notes<PippaMCPWriteReceipt>()

    /// Gives the caller the ID of its answer before Pi starts, so it can collect cards after the answer ends.
    @TaskLocal static var onBeginTurn: (@MainActor @Sendable (UUID) -> Void)?

    /// Binds the MCP tools to one answer: writes outside an answer are refused (`requireActiveWriteTurn`).
    static func begin(_ turn: PippaMCPTurn) {
        currentHost.turns.begin(turn)
        WKBrowserSession.shared.beginWork(conversation: turn.writes.conversation)
        onBeginTurn?(turn.id)
    }
    static func end(_ turn: PippaMCPTurn) {
        currentHost.turns.end(turn)
        WKBrowserSession.shared.endWork()
        serverEgress?.onlineBrowser?.end(turn)
        if currentHost.turns.active == nil { AppUsePresenter.shared.end() }
    }

    /// An answer runs and was not stopped.
    static var isTurnLive: Bool { currentHost.turns.active.map { !$0.writes.snapshot.cancelled } ?? false }

    static func cancelNativeTurn() { currentHost.turns.active?.cancelWrites() }

    /// Photos and PDFs into one PDF without the model: the same tool Pi calls, started by a button. It runs in a turn
    /// registry of its own, never in `currentHost.turns`: beginning there would cancel a running answer's writes, and
    /// that answer's Stop never reaches this job. Cancelling the calling task stops it.
    static func makePDF(_ files: [URL]) async -> (card: ResultCard?, text: String, failed: Bool) {
        let turn = PippaMCPTurn()
        var host = currentHost
        host.turns = PippaMCPTurns()
        host.onWrite = nil
        host.onRead = nil
        // An alert: the chat's card belongs to the running answer and would close with it.
        host.askDocumentPassword = { await askPassword($0, asksForAccess: asksForAccess, inChat: false) }
        host.turns.begin(turn)
        defer {
            host.turns.end(turn)
            // Its receipts belong to no chat answer: collected here, so they never land under the next one.
            _ = writeNotes.take(turnID: turn.id, at: \.turnID)
        }
        let preparation = PippaMCPFilePreparation(host: host, turn: turn, scope: turn.writes)
        let paths = files.map(\.path)
        let result = await withTaskCancellationHandler {
            await preparation.call(["paths": paths])
        } onCancel: { turn.cancelWrites() }
        let note = PippaMCPFilePreparation.readNote(for: result, turnID: turn.id)
        return (note.card, note.line, result.isError)
    }

    /// A reminder from a passage the person selected, without the model: the same tool Pi calls, with its journal and
    /// Undo, in a turn registry of its own like `makePDF`. `tell`: what stood in the way, in a sentence for the person.
    static func addReminder(_ reminder: AnswerSelection.Reminder, conversation: String) async -> (receipt: PippaMCPWriteReceipt?, tell: String?) {
        let turn = PippaMCPTurn(conversation: conversation)
        var host = currentHost
        host.turns = PippaMCPTurns()
        host.onWrite = nil
        host.onRead = nil
        host.turns.begin(turn)
        defer { host.turns.end(turn) }
        var input = ["title": reminder.title]
        input["date"] = reminder.date
        input["notes"] = reminder.notes
        // Its receipt carries its own turn: there, not under the answer's, Undo finds it in the journal.
        let result = await PippaMCPWriteTools(host: host, scope: turn.writes).call("reminder_add", input)
        let said = (try? JSONSerialization.jsonObject(with: Data(result.text.utf8))) as? [String: Any]
        return (result.receipt, said?["tell"] as? String)
    }

    /// One reminder without the model, from a checklist's button: the writer behind Pi's own `reminder_add`, with its
    /// journal and receipt, in a scope of its own beside whatever answer is running. `run`: the answer it is kept with.
    static func addReminder(_ title: String, run: UUID, conversation: String) async -> PippaMCPWriteReceipt? {
        var input = ["title": title]
        if title.count > 200 { input["notes"] = title }
        return await PippaMCPWriteTools(host: currentHost, scope: .init(turnID: run, conversation: conversation)).call("reminder_add", input).receipt
    }

    final class Notes<Note: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var notes: [Note] = []
        private var collected: [UUID] = []
        func append(_ note: Note, turnID: UUID? = nil) {
            lock.withLock {
                if let turnID, collected.contains(turnID) { return }
                notes.append(note)
            }
        }
        func take() -> [Note] { lock.withLock { defer { notes = [] }; return notes } }
        func take(turnID: UUID, at keyPath: KeyPath<Note, UUID?>) -> [Note] {
            lock.withLock {
                if !collected.contains(turnID) { collected.append(turnID) }
                if collected.count > 512 { collected.removeFirst(collected.count - 512) }
                var taken: [Note] = []
                notes.removeAll { note in
                    guard note[keyPath: keyPath] == turnID else { return false }
                    taken.append(note)
                    return true
                }
                return taken
            }
        }
    }

    static func takeReadCards(turnID: UUID?) -> [ResultCard] {
        guard let turnID else { return [] }
        return readNotes.take(turnID: turnID, at: \.turnID).compactMap(\.card)
    }

    enum EndpointFailure: Error, Equatable { case extensionMissing, serverUnavailable }

    /// Only entry point from `PiRPCChat`: starts the server if needed; address, key and extension for
    /// `PippaPiLaunch.configuration(…, mcp:)`, which turns them into `addMCP`. Failure stops Pi admission before any user prompt.
    /// `egress`: set for an online AI's Pi. The endpoint is new per Pi process (`invalidateEndpoint`), so its limits hold
    /// for exactly that process and never carry over to the AI on this Mac or back.
    /// `apps`: whether this Pi's server lists `app_use` (`PippaPiLaunch.Capabilities.apps`).
    static func endpoint(extensions: URL, egress: PippaMCPEgress? = nil, apps: Bool = false, whatsApp: Bool = false) async throws -> (endpoint: PippaPiLaunch.MCPEndpoint, extension: URL) {
        let file = ProcessInfo.processInfo.environment["PIPPA_PI_MCP"] ?? extensions.appendingPathComponent("pippa-mcp.ts").path
        try Task.checkCancellation()
        guard FileManager.default.fileExists(atPath: file) else { throw EndpointFailure.extensionMissing }
        if server != nil, serverEgress != egress || serverApps != apps || serverWhatsApp != whatsApp { invalidateEndpoint() }
        let running = try await started(egress: egress, apps: apps, whatsApp: whatsApp)
        return (.init(url: running.url, token: running.token), URL(fileURLWithPath: file))
    }

    /// An abandoned Pi process must never borrow a later answer's authority.
    static func invalidateEndpoint() {
        generation &+= 1
        server?.revoke()
        startingServer?.revoke()
        serverEgress?.onlineBrowser?.invalidate()
        serverEgress = nil; serverApps = false; serverWhatsApp = false
        AppUsePresenter.shared.end()
        server = nil; startingServer = nil
    }

    /// Before the first system prompt when reading, Pippa's own sentence (texts like the permission card of the
    /// connections, `PermissionContent`). "Erlauben …" → then the Mac asks; "Später" → nothing asked, nothing read.
    static func explain(_ subject: PippaMCPAccessSubject, _ sentence: String) async -> Bool {
        let alert = NSAlert()
        alert.messageText = T("Just a quick question.", table: "Settings")
        alert.informativeText = sentence + "\n\n" + T("Your Mac will ask you in a moment.", table: "App")
        alert.addButton(withTitle: T("Allow…", table: "Settings"))
        alert.addButton(withTitle: T("Later", table: "Settings"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// `false` in `Pippa --ask`: only access that is already granted is used. The tools then say `needs_access` instead of
    /// showing Pippa's sentence and the system prompt (`PippaMCPHost.askForAccess`). Set through `PiSession.interaction`.
    static var asksForAccess = true {
        didSet {
            guard asksForAccess != oldValue else { return }
            invalidateEndpoint()
            host = nil
        }
    }

    /// The server's integrations (with PIPPA_DEMO=1 a substitute appointment lives only in this substitute's memory).
    private static var host: PippaMCPHost?

    /// Where the host starts from; checks replace it with stand-in readers and writers.
    static var baseHost: () -> PippaMCPHost = { ProcessInfo.processInfo.environment["PIPPA_DEMO"] == "1" ? .demo() : .system() } {
        didSet { host = nil }
    }

    static var currentHost: PippaMCPHost {
        if let host { return host }
        let fresh = configured(baseHost(), asksForAccess: asksForAccess)
        host = fresh
        return fresh
    }

    /// Pippa's own wiring of a host. Without `asksForAccess` neither Pippa's sentence nor a system prompt can appear.
    static func configured(_ base: PippaMCPHost, asksForAccess: Bool) -> PippaMCPHost {
        var fresh = base
        fresh.onRead = { note in if let id = note.turnID { readNotes.append(note, turnID: id) } }
        fresh.onWrite = { receipt in writeNotes.append(receipt, turnID: receipt.turnID) }
        fresh.requireActiveWriteTurn = true
        fresh.askForAccess = asksForAccess
        if asksForAccess { fresh.explainAccess = { subject, sentence in await explain(subject, sentence) } }
        // Pippa's browser panel; PIPPA_DEMO=1 keeps the demo host's invented pages.
        if fresh.browser == nil, ProcessInfo.processInfo.environment["PIPPA_DEMO"] != "1" {
            let session = WKBrowserSession.shared
            let approvals = fresh.browserApprovals
            let turns = fresh.turns
            session.authorizeNavigation = { url, tabKey, personsStep in
                await authorizeLocalNavigation(url: url, tabKey: tabKey, personsStep: personsStep, turns: turns, approvals: approvals) { title, message, lasts in
                    await confirmBrowser(title: title, message: message, asksForAccess: asksForAccess, lasting: lasts ? .answer : nil)
                }
            }
            wire(session, turns: turns, approvals: approvals) { title, message, options, advice in
                await confirmBrowser(title: title, message: message, asksForAccess: asksForAccess, options: options, advice: advice)
            }
            fresh.browser = session
            // The banner goes to the tab of the conversation whose answer asked for it.
            fresh.onBrowserHandoff = { _, _ in
                let conversation = turns.active?.writes.conversation
                Task { @MainActor in
                    WKBrowserSession.shared.showHandoff(T("Please sign in or finish the check here. Pippa never sees your password. Click Done, then tell Pippa to continue.", table: "App"),
                                                        conversation: conversation)
                }
            }
        }
        fresh.confirmBrowser = { action, title, message, lasts in
            await confirmBrowser(title: title, message: message, asksForAccess: asksForAccess,
                                 options: action == "vault" ? [T("Don’t Fill In", table: "Vault"), T("Fill In", table: "Vault")] : [], lasting: lasts ? .answer : nil)
        }
        fresh.confirmBrowserClicks = { _, title, message, standing in await confirmClicks(title: title, message: message, standing: standing, asksForAccess: asksForAccess) }
        fresh.checkPage = { await PageCheck.run($0) }
        AppUseWiring.configure(&fresh, asksForAccess: asksForAccess)
        fresh.documentPasswords = .shared
        fresh.askDocumentPassword = { request in await askPassword(request, asksForAccess: asksForAccess) }
        // Irreversible and external tools: the same question card, answered only by its button (PippaMCPTools.gate).
        fresh.confirmAction = { card in
            // Buttons in plain words when the card names them ("Don’t Send", "Send"): `confirm` reads them from options.
            let labels = [card.declineLabel, card.confirmLabel].compactMap { $0 }
            return await confirmBrowser(title: card.title, message: card.message, asksForAccess: asksForAccess, options: labels.count == 2 ? labels : [])
        }
        return fresh
    }

    /// The person's OK for `browse` and for irreversible or external tools, in Pippa's own approval. `Pippa --ask` never shows it: the question counts as
    /// declined (`PiSession.Interaction.headless`), so the run reports needs_input.
    /// `options`: for `confirm`, the labels of no and yes, in that order; empty for Don’t Allow and Allow.
    /// `advice`: the button the card advises, when it is the no. `lasting`: how long the yes holds, `nil` for this once.
    static func confirmBrowser(title: String, message: String, asksForAccess: Bool, options: [String] = [], advice: String? = nil,
                               lasting: PiUIRequest.Lasting? = nil) async -> Bool {
        let request = PiUIRequest(id: UUID().uuidString, method: "confirm", title: title, message: message,
                                  options: options, placeholder: nil, prefill: advice, timeout: nil, lasting: lasting)
        guard asksForAccess else {
            if case .headless(let declined) = PiSession.shared.interaction { declined(request) }
            return false
        }
        return await Confirmations.ask(request) == .confirmed(true)
    }

    /// The same card with a third button, `standing`: the yes that lasts for the answer. Only a click on it says so.
    /// `allow`: the yes for this once in other words.
    static func confirmClicks(title: String, message: String, allow: String? = nil, standing: String?, asksForAccess: Bool) async -> BrowserClickAnswer {
        let options = [T("Don’t Allow", table: "App"), allow ?? T("Allow", table: "App")] + (standing.map { [$0] } ?? [])
        let request = PiUIRequest(id: UUID().uuidString, method: "confirm", title: title, message: message,
                                  options: options, placeholder: nil, prefill: nil, timeout: nil)
        guard asksForAccess else {
            if case .headless(let declined) = PiSession.shared.interaction { declined(request) }
            return .no
        }
        return switch await Confirmations.ask(request) {
        case .confirmed(true): .once
        case .value(let chosen) where chosen == standing: .forThisAnswer
        default: .no
        }
    }

    /// The panel's browser tells the approvals where its pages are, and asks about files.
    static func wire(_ session: WKBrowserSession, turns: PippaMCPTurns, approvals: PippaMCPBrowserApprovals,
                     confirm: @escaping @MainActor (_ title: String, _ message: String, _ options: [String], _ advice: String?) async -> Bool) {
        session.onArrival = { url, tabKey in approvals.arrived(at: url, conversation: tabKey == WKBrowserSession.defaultKey ? nil : tabKey) }
        session.askToSave = { file, folder in
            guard let turn = turns.active, !turn.writes.snapshot.cancelled else { return false }
            let prompt = BrowserDownloads.prompt(name: file.name, bytes: file.bytes, site: file.site, folder: folder)
            let no = T("Don’t Save", table: "Browser")
            guard await confirm(prompt.title, prompt.message, [no, T("Save", table: "Browser")], file.isProgram ? no : nil) else { return false }
            return turns.active === turn && !turn.writes.snapshot.cancelled
        }
        session.onPersonsFile = { file, tabKey in
            // Into the message field of the conversation on screen; elsewhere the file waits in Downloads.
            guard tabKey == ChatModel.shared.currentID ?? WKBrowserSession.defaultKey else { return }
            ChatModel.shared.askAbout(file)
        }
    }

    /// The secure card for a locked PDF. `Pippa --ask` never shows it: the question counts as declined.
    /// `inChat` false: an alert, where a sheet covers the chat (the sharing review) or no answer is asking (`makePDF`).
    static func askPassword(_ request: DocumentPasswords.Request, asksForAccess: Bool = true, inChat: Bool = true) async -> DocumentPasswords.Answer {
        let question = PiUIRequest(id: UUID().uuidString, method: "password",
                                   title: T("Password for “%@”", table: "App", request.fileName),
                                   message: request.isRetry ? T("That password didn’t open it. Please try again.", table: "App")
                                       : T("Stays on this Mac. The AI never sees it.", table: "App"),
                                   placeholder: T("Password", table: "App"))
        guard asksForAccess else {
            if case .headless(let declined) = PiSession.shared.interaction { declined(question) }
            return .cancelled
        }
        guard !Task.isCancelled else { return .cancelled }
        let response = !inChat ? Confirmations.alert(question) : await withTaskCancellationHandler {
            await Confirmations.ask(question)
        } onCancel: { Task { @MainActor in Approvals.shared.answer(question.id, .cancelled) } }
        guard case .secret(let password, let remember) = response else { return .cancelled }
        return .password(password, remember: remember)
    }

    /// Undo from the receipt row: removes the event or reminder only if it is unchanged since Pippa added it. Its row
    /// in the answer's run journal (`run`) takes the same outcome, so Undo for the whole answer sees it.
    static func undo(_ receipt: PippaMCPWriteReceipt, run: UUID?) async -> PippaMCPWriteReceipt {
        await currentHost.undo(receipt, run: run)
    }

    // MARK: Run journal (RunJournal.swift)

    /// File changes Pi reported (`pippa-change`), recorded in order under the running answer.
    private static var fileChanges: Task<Void, Never>?

    /// Pi already changed these files; the journal reads each back under the answer `run` (its turn id) and keeps it
    /// for Undo of the whole answer.
    static func recordFileChanges(_ entry: String, run: UUID?) {
        guard let run, let journal = currentHost.reminderJournal else { return }
        let previous = fileChanges
        fileChanges = Task {
            await previous?.value
            do { try await journal.recordFileChanges(run: run, entry: entry) }
            catch { DiagnosticsLog.shared.event("lauf-journal-fehler", ["art": "pippa-change"]) }
        }
    }

    /// Diff cards for the text files this answer changed, after the changes it reported are recorded.
    static func fileChangeCards(_ run: UUID?) async -> [ResultCard] {
        guard let run, let journal = currentHost.reminderJournal else { return [] }
        await fileChanges?.value
        guard let rows = try? await journal.runActions(run: run) else { return [] }
        return await Task.detached(priority: .userInitiated) { FileChangeCard.cards(run: run, rows: rows).map(ResultCard.fileChange) }.value
    }

    /// Undo from a file card: the outcome as the card says it, `nil` when there was nothing left to take back.
    static func undoFile(_ path: String, run: UUID) async -> String? {
        guard let journal = currentHost.reminderJournal else { return "failed" }
        await fileChanges?.value
        let host = currentHost
        do {
            let found = try await journal.undoFile(run: run, path: path, recipe: { host.runUndoRecipe($0) })
            if found?.partly == true { return "partly" }
            return switch found?.outcome {
            case .undone?, .gone?: "removed"
            case .changed?: "changed"
            case nil: nil
            default: "failed"
            }
        } catch { return "failed" }
    }

    /// The receipt for one answer, after the file changes it reported are recorded. `nil`: it changed nothing.
    static func runSummary(_ run: UUID?) async -> RunSummary? {
        guard let run else { return nil }
        await fileChanges?.value
        // Mail moves Mail did not confirm in time get one more look before the receipt counts them.
        await currentHost.recheckUnclearMail(run)
        return await currentHost.runSummaries([run])[run]
    }

    /// The single changes behind a receipt; made-up ones for the sample windows, which have no journal.
    static func runChanges(_ run: UUID) async -> [RunChange] {
        if let sample = sampleChanges[run] { return sample }
        return await currentHost.runChanges(run)
    }
    static var sampleChanges: [UUID: [RunChange]] = [:]

    static func runSummaries(_ runs: [UUID]) async -> [UUID: RunSummary] { await currentHost.runSummaries(runs) }

    /// Undo for a whole answer. `nil` report: the journal could not be read or another Undo of it is running.
    static func undoRun(_ run: UUID) async -> (summary: RunSummary?, report: RunUndoReport?) {
        let report = try? await currentHost.undoRun(run)
        DiagnosticsLog.shared.event("lauf-rueckgaengig", ["rueckgaengig": String(report?.undone.count ?? 0),
                                                         "geblieben": String(report?.left.count ?? 0), "fehler": String(report?.failed.count ?? 0)])
        return (await runSummary(run), report)
    }

    /// Bring mail to the front ("Entwurf öffnen"). With PIPPA_DEMO=1 nothing (no real apps).
    static func showMail() async {
        guard ProcessInfo.processInfo.environment["PIPPA_DEMO"] != "1",
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Integration.mail.bundleIdentifier) else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: config)
    }

    /// The limits the running server was started with.
    private static var serverEgress: PippaMCPEgress?
    private static var serverApps = false
    private static var serverWhatsApp = false

    private static func onlineHost(_ host: PippaMCPHost, egress: PippaMCPEgress) -> PippaMCPHost {
        var host = host
        var egress = egress
        // `browse` and the server give an online AI without Mac access no names and fill nothing in (`PippaMCPHost.egress`).
        host.browser = nil
        host.onBrowserHandoff = nil
        if egress.web {
            let turns = host.turns
            let confirm = host.confirmBrowser
            let demo = ProcessInfo.processInfo.environment["PIPPA_DEMO"] == "1"
            // Navigation policy and the tool's initial open must consult the same turn-scoped approvals.
            let approvals = PippaMCPBrowserApprovals()
            egress.onlineBrowser = PippaMCPOnlineBrowser(approvals: approvals) { turn in
                if demo { return DemoBrowserOperator() }
                guard let session = WKBrowserSession.makeOnline() else { return nil }
                session.onArrival = { url, _ in approvals.arrived(at: url, conversation: turn.writes.conversation) }
                session.authorizeNavigation = { url, _, _ in
                    await authorizeNavigation(url, turn: turn, approvals: approvals, isCurrent: { turns.active === turn }) { title, message, lasts in
                        await confirm?("open", title, message, lasts) == true
                    }
                }
                return session
            }
        }
        host.egress = egress
        return host
    }

    /// Navigation check for one local tab: only the conversation whose turn is running uses its approvals; any other
    /// tab cannot borrow that turn, and a human handoff click in another tab stays allowed without prompting here.
    static func authorizeLocalNavigation(url: URL, tabKey: String, personsStep: Bool, turns: PippaMCPTurns,
                                         approvals: PippaMCPBrowserApprovals,
                                         confirm: (_ title: String, _ message: String, _ lasts: Bool) async -> Bool) async -> Bool {
        guard PippaMCPBrowserTool.isAllowedURL(url), PippaMCPBrowserTool.normalizedHost(url) != nil else { return false }
        let activeTurn = turns.active.flatMap { turn -> PippaMCPTurn? in
            let key = turn.writes.conversation ?? WKBrowserSession.defaultKey
            return key == tabKey ? turn : nil
        }
        guard let turn = activeTurn else { return personsStep }
        return await authorizeNavigation(url, turn: turn, approvals: approvals, isCurrent: { turns.active === turn }, confirm: confirm)
    }

    /// One main-frame destination or popup in `turn`: a host approved earlier in the turn passes, any other asks the
    /// person first. Refused once the turn was cancelled or (`isCurrent`) is no longer the one this browser serves,
    /// also while the question was open.
    private static func authorizeNavigation(_ url: URL, turn: PippaMCPTurn, approvals: PippaMCPBrowserApprovals,
                                            isCurrent: () -> Bool,
                                            confirm: (_ title: String, _ message: String, _ lasts: Bool) async -> Bool) async -> Bool {
        guard isCurrent(), !turn.writes.snapshot.cancelled, let host = PippaMCPBrowserTool.normalizedHost(url), !approvals.refuses(url, turn: turn.id) else { return false }
        guard approvals.needsCard(for: url, turn: turn.id) else { return true }
        let isNew = !approvals.approved(host, turn: turn.id), prompt = PippaMCPBrowserTool.openHostPrompt(url, lasts: isNew)
        guard await confirm(prompt.title, prompt.message, isNew) else { approvals.refuse(url, turn: turn.id); return false }
        guard isCurrent(), !turn.writes.snapshot.cancelled else { return false }
        approvals.approve(host, turn: turn.id)
        approvals.approve(address: url, turn: turn.id)
        return true
    }

    private static func started(egress: PippaMCPEgress?, apps: Bool, whatsApp: Bool) async throws -> PippaMCPServer {
        if let server, serverEgress == egress, serverApps == apps, serverWhatsApp == whatsApp { return server }
        let generation = Self.generation
        var host = currentHost
        host.egress = nil
        if let egress { host = onlineHost(host, egress: egress) }
        host.appUse = apps ? AppUseWiring.operating() : nil
        host.whatsApp = whatsApp && egress == nil ? InferenceSettings.load(from: PiSession.settingsDirectory).whatsAppFolder.map(WhatsAppChats.init(bookmark:)) : nil
        host.whatsAppAllowed = { [folder = PiSession.settingsDirectory] in InferenceSettings.load(from: folder).whatsAppFolder != nil }
        do {
            let fresh = try PippaMCPServer(host: host)
            startingServer = fresh
            defer { if startingServer === fresh { startingServer = nil } }
            try await withTaskCancellationHandler {
                try await withThrowingTaskGroup(of: Void.self) { group in
                    group.addTask { try await fresh.start() }
                    group.addTask {
                        try await Task.sleep(for: .seconds(5))
                        fresh.revoke()
                        throw EndpointFailure.serverUnavailable
                    }
                    defer { group.cancelAll() }
                    try await group.next()
                }
            } onCancel: { fresh.revoke() }
            guard generation == Self.generation, !Task.isCancelled else { fresh.revoke(); throw CancellationError() }
            server = fresh; serverEgress = host.egress; serverApps = apps; serverWhatsApp = whatsApp
            return fresh
        } catch {
            if Task.isCancelled || generation != Self.generation { throw CancellationError() }
            DiagnosticsLog.shared.event("mcp-server-fehler", ["fehler": "listener unavailable"])
            throw EndpointFailure.serverUnavailable
        }
    }
}
