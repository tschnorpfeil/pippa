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
        case unclear(app: String)
        case same
        /// `old`: the text that Undo would have put back, to copy.
        case undoChanged(app: String, old: String)
        case undoUnclear(app: String)
    }
    @Published private(set) var note: Note?
    private var noted = Date.distantPast
    /// Replace or Undo is on its way: a second press does nothing.
    @Published private(set) var isBusy = false
    /// Undo is offered this long; after that the app's own ⌘Z is the better memory.
    static let undoStays: TimeInterval = 10 * 60

    var desk = SelectionDesk(SystemSelectionAccess())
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
        if let block = SelectionRules.block(bundleID: app.bundleID) {
            reading = block == .pippa ? .nothing : .refused(block)
            return
        }
        guard desk.access.isAllowed else { reading = .needsAccess; return }
        let desk = desk, round = round, focused = desk.access.focused(in: app)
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
        switch note {
        case .placed where Date().timeIntervalSince(noted) < Self.undoStays: break
        case nil: break
        default: note = nil
        }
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
        guard let job, job.conversation == conversation, message.error == nil, message.stopped != true,
              let messages = chat.conversations.first(where: { $0.id == conversation })?.messages else { return nil }
        // A follow-up may be a question about the text: then only what the AI marks as the text is one.
        let task = messages.filter { $0.role == .user }.count > 1 && job.task.isText ? .own : job.task
        return SelectionPrompt.plain(message.result, task: task, for: job.selection.text, singleLine: job.selection.isSingleLine && job.task.replaces)
    }

    // MARK: Replace and Undo

    /// Only from the button. `text` is what the island shows.
    func replace(with text: String) {
        guard !isBusy, let job, job.task.replaces else { return }
        guard front() == job.selection.app.pid else { return say(.problem(.changed)) }
        let desk = desk, selection = job.selection, app = selection.app.name
        isBusy = true
        Task {
            let result = await Task.detached(priority: .userInitiated) { desk.replace(selection, with: text) }.value
            isBusy = false
            switch result {
            case .done(let placed):
                say(.placed(placed))
                self.job = nil
                Island.shared.textPlaced()
            case .same: say(.problem(.same))
            case .changed: say(.problem(.changed))
            case .notAllowed: say(.problem(.notAllowed(app: app)))
            case .ignored: say(.problem(.ignored(app: app)))
            case .unclear: say(.problem(.unclear(app: app)))
            }
        }
    }

    func undo() {
        guard !isBusy, case .placed(let placed) = note else { return }
        let desk = desk, app = placed.app.name
        isBusy = true
        Task {
            let result = await Task.detached(priority: .userInitiated) { desk.undo(placed) }.value
            isBusy = false
            switch result {
            case .done, .alreadyBack: say(.undone(app: app)); Island.shared.textPlaced()
            case .changed: say(.problem(.undoChanged(app: app, old: placed.before)))
            case .unclear: say(.problem(.undoUnclear(app: app)))
            }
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

    /// Checks and snapshots only.
    func show(_ reading: SelectionDesk.Reading, app: String = "TextEdit", job: Job? = nil, note: Note? = nil) {
        round += 1
        appName = app; self.reading = reading; self.job = job; self.note = note; noted = Date(); isBusy = false
    }
}
