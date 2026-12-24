import AppKit
import PippaCore

/// The text the person had selected when they pressed the shortcut: what the island offers for it, the answer about it
/// and, after a press on Replace, the new text in its place. Nothing here is written to disk or to the log.
@MainActor
final class IslandSelection: ObservableObject {
    static let shared = IslandSelection()

    /// What the shortcut found, for this opening of the island only.
    @Published private(set) var reading = SelectionDesk.Reading.nothing
    /// The app it was read in, for the sentences about it.
    private(set) var appName = ""

    /// The selection a question went out about. Its answer may take the place of the selection.
    struct Job: Equatable {
        var selection: SelectedText
        var task: SelectionTask
        var conversation: String
    }
    @Published private(set) var job: Job?

    /// What the last press did, until the next one.
    enum Note: Equatable, Sendable {
        /// Pippa can take it back while the text is unchanged.
        case placed(PlacedText)
        case undone(app: String)
        case problem(Problem)

        var isDone: Bool { if case .problem = self { false } else { true } }
    }
    enum Problem: Equatable, Sendable {
        /// The selection is not what it was.
        case changed
        /// The app does not let others change this text.
        case notAllowed(app: String)
        case unclear(app: String, old: String)
        case same
        case undoChanged(app: String, old: String)
        case undoUnclear(app: String, old: String)
        /// The person is in another window or field: Undo waits for them.
        case undoElsewhere(PlacedText)
        /// The app or the window was closed since.
        case undoGone(app: String, old: String)

        /// What stood there before, to copy whenever Pippa can't say what stands there now.
        var old: String? {
            switch self {
            case .unclear(_, let old), .undoChanged(_, let old), .undoUnclear(_, let old), .undoGone(_, let old): old
            default: nil
            }
        }
    }
    @Published private(set) var note: Note?
    /// What Undo would take back.
    var undoable: PlacedText? {
        switch note {
        case .placed(let placed), .problem(.undoElsewhere(let placed)): placed
        default: nil
        }
    }
    private var oldText: String? { if case .problem(let problem) = note { problem.old } else { nil } }
    private var noted = Date.distantPast
    /// The conversation that `job` and `note` belong to: their text goes with it.
    private var about: String?
    /// Replace or Undo is on its way: a second press does nothing.
    @Published private(set) var isBusy = false
    /// Undo and the old text are offered this long; after that the app's own ⌘Z is the better memory.
    static let undoStays: TimeInterval = 10 * 60

    var access: any SelectionAccess = SystemSelectionAccess()
    private var desk: SelectionDesk { SelectionDesk(access, answers: Dictionary(apps.map { ($0.signed, $0.reads) }) { $1 }) }
    /// The app in front. The island never comes to the front itself.
    var front: @MainActor () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    private var round = 0
    private var chat: ChatModel { .shared }

    // MARK: The shortcut

    /// Right at the keypress, before the island takes the keyboard: notes which element has it. What is selected there is
    /// read a moment later, away from the main thread, so a slow app never holds the island up.
    func begin(_ app: NSRunningApplication?) {
        guard let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return end() }
        begin(FrontApp(name: app.localizedName ?? "", bundleID: app.bundleIdentifier ?? "", pid: app.processIdentifier))
    }

    func begin(_ app: FrontApp) {
        end()
        appName = app.name
        if case .never(let block) = SelectionRules.standing(bundleID: app.bundleID) {
            reading = block == .pippa ? .nothing : .refused(block)
            return
        }
        guard access.isAllowed else { reading = .needsAccess; return }
        look(app, focused: access.focused(in: app))
    }

    private func look(_ app: FrontApp, focused: SelectionHandle?, allowed: Bool = false) {
        let desk = desk, round = round
        asked = (app, focused)
        Task {
            let found = await Task.detached(priority: .userInitiated) { desk.read(app, focused: focused, allowed: allowed) }.value
            guard round == self.round else { return }
            // The same selection again: its answer is what the person came back for.
            if case .text(let text) = found, let job, job.selection == text, let answer = answer(of: job), self.text(in: answer, of: job.conversation) != nil {
                Island.shared.showAnswer(answer.id, in: job.conversation)
            } else {
                reading = found
            }
        }
    }

    /// The island closed, or the person put the chip away.
    func end() {
        round += 1
        if reading != .nothing { reading = .nothing }
        if note != nil, undoable == nil && oldText == nil || Date().timeIntervalSince(noted) > Self.undoStays { note = nil }
    }

    // MARK: Apps Pippa doesn't know

    /// What the person said about one of them; changeable in Settings.
    struct AppAnswer: Codable, Equatable, Identifiable {
        var bundleID: String, team: String, name: String, reads: Bool
        var signed: SelectionDesk.SignedApp { .init(bundleID: bundleID, team: team) }
        var id: SelectionDesk.SignedApp { signed }
    }
    @Published private(set) var apps = remembered(in: .standard)
    /// Checks use a store of their own.
    var store = Pippa.defaults { didSet { apps = Self.remembered(in: store) } }
    private var asked: (app: FrontApp, focused: SelectionHandle?)?
    private static let appsKey = "islandSelectionApps"

    private static func remembered(in store: UserDefaults) -> [AppAnswer] {
        store.data(forKey: appsKey).flatMap { try? JSONDecoder().decode([AppAnswer].self, from: $0) } ?? []
    }

    var asksAboutApp: Bool { if case .asks = reading { true } else { false } }

    /// The answer in the island: with a yes the selection it was asked about is read now. Without a signature any app could
    /// pass for this one next time, so the answer counts just once.
    func mayRead(_ reads: Bool) {
        guard case .asks(let team) = reading, let asked else { return }
        reading = .nothing
        if let team { setReads(reads, in: .init(bundleID: asked.app.bundleID, team: team), name: asked.app.name) }
        if reads { look(asked.app, focused: asked.focused, allowed: true) }
    }

    func setReads(_ reads: Bool, in app: SelectionDesk.SignedApp, name: String) {
        apps = (apps.filter { $0.signed != app } + [AppAnswer(bundleID: app.bundleID, team: app.team, name: name, reads: reads)])
            .sorted { ($0.name, $0.bundleID, $0.team) < ($1.name, $1.bundleID, $1.team) }
        store.set(try? JSONEncoder().encode(apps), forKey: Self.appsKey)
    }

    // MARK: Ask

    var offered: SelectedText? { if case .text(let text) = reading { text } else { nil } }

    /// One of the buttons, or Return in the field (`own`). Words already in the field go along.
    func run(_ task: SelectionTask) {
        guard let selection = offered, !chat.isAnswering, SetupModel.shared.canAnswer else { return }
        if VoiceInputModel.shared.isActive { VoiceInputModel.shared.stopForImmediateAction() }
        let input = chat.composer
        let typed = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = [Self.words(task), typed].filter { !$0.isEmpty }.joined(separator: "\n\n")
        guard !words.isEmpty else { return }
        // A button's words are Pippa's, so asking them often is no habit to make a routine of.
        if task != .own { chat.onOwnWords?(words) }
        // What was picked with @, a quote and a skill are shown in the window only: they wait there with its draft.
        chat.composer = ShareComposer(context: chat.along)
        guard let id = chat.ask(words, about: SelectedQuote(selection, task: task), files: input.files) else { chat.composer = input; return }
        note = nil
        job = Job(selection: selection, task: task, conversation: id)
        about = id
        reading = .nothing
        Island.shared.selectionSent(in: id)
    }

    /// The question as the person would write it.
    static func words(_ task: SelectionTask) -> String {
        switch task {
        case .rewrite: T("Rewrite this text so that it reads clearly and well. Keep its meaning, its language and its tone.", table: "Island")
        case .shorten: T("Shorten this text. Keep what matters, its language and its tone.", table: "Island")
        case .explain: T("Explain this text in plain words.", table: "Island")
        case .translate(let language): T("Translate this text into %@.", table: "Island", languageName(language))
        case .reply: T("Write a reply to this text, in its language.", table: "Island")
        case .own: ""
        }
    }

    static func languageName(_ code: String) -> String {
        Locale(identifier: Bundle.module.preferredLocalizations.first ?? "en").localizedString(forLanguageCode: code) ?? code
    }

    // MARK: The answer

    func isAbout(_ conversation: String) -> Bool { job?.conversation == conversation }

    private func answer(of job: Job) -> ChatMessage? {
        chat.answeringID == job.conversation ? nil : chat.conversations.first { $0.id == job.conversation }?.messages.last { $0.role == .assistant }
    }

    /// The finished text of an answer about the selection, exactly as Replace would write it.
    func text(in message: ChatMessage, of conversation: String) -> String? {
        guard let job, job.conversation == conversation, message.error == nil, message.stopped != true else { return nil }
        return SelectionPrompt.plain(message.result, task: job.task, for: job.selection.text, singleLine: job.selection.isSingleLine && job.task.replaces)
    }

    // MARK: Replace and Undo

    /// The new text whose end was in view. A text longer than the island is not replaced unread.
    @Published private(set) var seen: String?
    func wasSeen(_ text: String) { if seen != text { seen = text } }

    /// After a try that would end the same way, or whose outcome only the person can tell, there is no second one.
    var canReplace: Bool {
        guard let job, job.task.replaces, case .possible = job.selection.placing else { return false }
        switch note {
        case .problem(.notAllowed), .problem(.unclear), .problem(.same): return false
        default: return true
        }
    }

    /// Only from the button. `text` is what the island shows.
    func replace(with text: String) {
        guard !isBusy, let job, canReplace, seen == text else { return }
        let selection = job.selection, app = selection.app.name
        change(selection.app, elsewhere: .problem(.changed)) { desk in
            switch desk.replace(selection, with: text) {
            case .done(let placed): .placed(placed)
            case .same: .problem(.same)
            case .changed: .problem(.changed)
            case .notAllowed: .problem(.notAllowed(app: app))
            case .unclear: .problem(.unclear(app: app, old: selection.text))
            }
        }
    }

    func undo() {
        guard !isBusy, let placed = undoable else { return }
        let app = placed.app.name, gone = Note.problem(.undoGone(app: app, old: placed.before))
        change(placed.app, elsewhere: access.isRunning(placed.app) ? .problem(.undoElsewhere(placed)) : gone) { desk in
            switch desk.undo(placed) {
            case .done, .alreadyBack: .undone(app: app)
            case .elsewhere: .problem(.undoElsewhere(placed))
            case .changed: .problem(.undoChanged(app: app, old: placed.before))
            case .gone: gone
            case .unclear: .problem(.undoUnclear(app: app, old: placed.before))
            }
        }
    }

    /// The one way to a write, one at a time. The app in front has the keyboard meanwhile. `elsewhere`: what to say when that
    /// is not `app`.
    private func change(_ app: FrontApp, elsewhere: Note, _ write: @escaping @Sendable (SelectionDesk) -> Note) {
        let desk = desk, about = about
        isBusy = true
        Task {
            defer { isBusy = false }
            guard await Island.shared.lendKeyboard() else { return }
            let note = front() == app.pid ? await Task.detached(priority: .userInitiated) { write(desk) }.value : elsewhere
            // Its conversation was deleted meanwhile, and the old text with it.
            guard about == self.about else { return }
            say(note)
            guard note.isDone else { return Island.shared.takeKeyboardBack() }
            job = nil
            Island.shared.textPlaced()
        }
    }

    /// The conversation was deleted: the selected text and the old text for Undo go too.
    func forget(_ conversation: String) {
        guard about == conversation else { return }
        (job, note, about, seen) = (nil, nil, nil, nil)
    }

    /// Where Copy puts a text; checks have one of their own.
    var pasteboard = NSPasteboard.general

    func copy(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    func dismissNote() { note = nil }

    /// Also aloud with VoiceOver: after Replace the other app has the keyboard again.
    private func say(_ note: Note) {
        self.note = note
        noted = Date()
        NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested,
                             userInfo: [.announcement: IslandSelectionWords.sentence(note), .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    // MARK: The permission

    /// The line that offers the permission was put away for good.
    @Published var offerHidden = Pippa.defaults.bool(forKey: "islandSelectionOfferHidden") {
        didSet { Pippa.defaults.set(offerHidden, forKey: "islandSelectionOfferHidden") }
    }

    /// Only from its button: macOS asks once; after a no it can only be changed in System Settings.
    func askForAccess() {
        let reader = SystemAccessibilityFrontReader()
        if reader.accessibilityAccess(ask: false) == .denied {
            NSWorkspace.shared.open(PermissionRepairTarget.accessibility.settingsURL)
        } else {
            _ = reader.accessibilityAccess(ask: true)
        }
        Island.shared.close()
    }

    /// Snapshots only: nothing is remembered.
    func showForSnapshot(_ apps: [AppAnswer]) { self.apps = apps }

    /// Checks and snapshots only.
    func show(_ reading: SelectionDesk.Reading, app: String = "TextEdit", job: Job? = nil, note: Note? = nil) {
        round += 1
        appName = app; self.reading = reading; self.job = job; self.note = note; noted = Date(); isBusy = false; seen = nil; about = job?.conversation
    }
}
