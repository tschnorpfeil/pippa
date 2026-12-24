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
    enum Note: Equatable {
        /// Pippa can take it back while the text is unchanged.
        case placed(PlacedText)
        case undone(app: String)
        case problem(Problem)
    }
    enum Problem: Equatable {
        /// The selection is not what it was.
        case changed
        /// The app does not let others change this text.
        case notAllowed(app: String)
        case ignored(app: String)
        case unclear(app: String, old: String)
        case same
        case undoChanged(app: String, old: String)
        case undoUnclear(app: String, old: String)
        /// The person is in another window or field: Undo waits for them.
        case undoElsewhere(PlacedText)

        /// What stood there before, to copy whenever Pippa can't say what stands there now.
        var old: String? {
            switch self {
            case .unclear(_, let old), .undoChanged(_, let old), .undoUnclear(_, let old): old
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
    /// Replace or Undo is on its way: a second press does nothing.
    @Published private(set) var isBusy = false
    /// Undo and the old text are offered this long; after that the app's own ⌘Z is the better memory.
    static let undoStays: TimeInterval = 10 * 60

    var access: any SelectionAccess = SystemSelectionAccess()
    private var desk: SelectionDesk { SelectionDesk(access, answers: Dictionary(apps.map { ($0.bundleID, $0.reads) }) { $1 }) }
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

    private func look(_ app: FrontApp, focused: SelectionHandle?) {
        let desk = desk, round = round
        asked = (app, focused)
        Task {
            let found = await Task.detached(priority: .userInitiated) { desk.read(app, focused: focused) }.value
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
        var bundleID: String, name: String, reads: Bool
        var id: String { bundleID }
    }
    @Published private(set) var apps = remembered(in: .standard)
    /// Checks use a store of their own.
    var store = UserDefaults.standard { didSet { apps = Self.remembered(in: store) } }
    private var asked: (app: FrontApp, focused: SelectionHandle?)?
    private static let appsKey = "islandSelectionApps"

    private static func remembered(in store: UserDefaults) -> [AppAnswer] {
        store.data(forKey: appsKey).flatMap { try? JSONDecoder().decode([AppAnswer].self, from: $0) } ?? []
    }

    /// The answer in the island: with a yes the selection it was asked about is read now.
    func mayRead(_ reads: Bool) {
        guard reading == .asks, let asked else { return }
        reading = .nothing
        setReads(reads, in: asked.app.bundleID, name: asked.app.name)
        if reads { look(asked.app, focused: asked.focused) }
    }

    func setReads(_ reads: Bool, in bundleID: String, name: String) {
        apps = (apps.filter { $0.bundleID != bundleID } + [AppAnswer(bundleID: bundleID, name: name, reads: reads)]).sorted { ($0.name, $0.bundleID) < ($1.name, $1.bundleID) }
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
        chat.composer = ShareComposer()
        guard let id = chat.ask(words, about: SelectedQuote(selection, task: task), files: input.files) else { chat.composer = input; return }
        note = nil
        job = Job(selection: selection, task: task, conversation: id)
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

    /// Only from the button. `text` is what the island shows.
    func replace(with text: String) {
        guard !isBusy, let job, job.task.replaces, seen == text else { return }
        guard front() == job.selection.app.pid else { return say(.problem(.changed)) }
        let desk = desk, selection = job.selection, app = selection.app.name
        isBusy = true
        Island.shared.lendKeyboard()
        Task {
            let result = await Task.detached(priority: .userInitiated) { desk.replace(selection, with: text) }.value
            isBusy = false
            switch result {
            case .done(let placed):
                say(.placed(placed))
                self.job = nil
                return Island.shared.textPlaced()
            case .same: say(.problem(.same))
            case .changed: say(.problem(.changed))
            case .notAllowed: say(.problem(.notAllowed(app: app)))
            case .ignored: say(.problem(.ignored(app: app)))
            case .unclear: say(.problem(.unclear(app: app, old: selection.text)))
            }
            Island.shared.takeKeyboardBack()
        }
    }

    func undo() {
        guard !isBusy, let placed = undoable else { return }
        guard front() == placed.app.pid else { return say(.problem(.undoElsewhere(placed))) }
        let desk = desk, app = placed.app.name
        isBusy = true
        Island.shared.lendKeyboard()
        Task {
            let result = await Task.detached(priority: .userInitiated) { desk.undo(placed) }.value
            isBusy = false
            switch result {
            case .done, .alreadyBack:
                say(.undone(app: app))
                return Island.shared.textPlaced()
            case .elsewhere: say(.problem(.undoElsewhere(placed)))
            case .changed: say(.problem(.undoChanged(app: app, old: placed.before)))
            case .unclear: say(.problem(.undoUnclear(app: app, old: placed.before)))
            }
            Island.shared.takeKeyboardBack()
        }
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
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
    @Published var offerHidden = UserDefaults.standard.bool(forKey: "islandSelectionOfferHidden") {
        didSet { UserDefaults.standard.set(offerHidden, forKey: "islandSelectionOfferHidden") }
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
        appName = app; self.reading = reading; self.job = job; self.note = note; noted = Date(); isBusy = false; seen = nil
    }
}
