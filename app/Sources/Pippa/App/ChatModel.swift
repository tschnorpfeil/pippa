import AppKit
import Combine
import ImageIO
import UniformTypeIdentifiers
import PiRPC
import PippaCore

/// One step Pi took while answering (a tool call), shown as a quiet line under the answer.
struct ChatStep: Codable, Identifiable, Equatable {
    var id: String
    var label: String
    var done = false
    var failed = false
    /// When the step started and ended; older conversations have neither.
    var started: Date?
    var ended: Date?

    /// How long the step took, once it ended.
    var duration: TimeInterval? {
        guard let started, let ended else { return nil }
        return max(0, ended.timeIntervalSince(started))
    }
}

struct ChatMessage: Codable, Identifiable, Equatable {
    enum Role: String, Codable { case user, assistant }
    var id = UUID()
    var role: Role
    var text: String
    var files: [String] = []
    /// Question: what went along beside the words (picked with @, quoted, a skill).
    var along: QuestionContext?
    var steps: [ChatStep] = []
    var cards: [ResultCard] = []
    var receipts: [PippaMCPWriteReceipt] = []
    /// Answer: the receipt for all its journaled changes (the run journal), with one Undo for the whole answer. Set
    /// when the answer starts, so a crash mid-answer still shows its unclear changes at the next start.
    var run: RunSummary?
    /// The model's reasoning before it answered (local models think first); shown folded.
    var thinking: String?
    /// Dates in the answer that nothing Pippa read shows (`DateEvidence`); named under the answer.
    var unsupportedDates: [String]?
    /// Dates in the answer that a source shows.
    var checkedDates: [String]?
    /// What the answer read, from its tool calls.
    var sources: [ChatSource]?
    /// How full the conversation's context was afterwards.
    var context: ContextUsage?
    /// The Pi session the answer ran in (`PiSession.answerSession`): what it read and how full it is belong to that one.
    /// `nil`: not known.
    var session: String?
    var error: String?
    /// Characters of `text` written before the last tool call: what she said on the way ("I'll read chapter 6 now").
    /// The island shows only what follows, the result; the chat shows all of it.
    var lead: Int?
    /// How long the answer took, for "Worked for 18 s".
    var duration: TimeInterval?
    /// The person stopped the answer.
    var stopped: Bool?
    /// Answer: what its tools read on this Mac, from the tools' own names (`SharingSource.read(byTool:)`). `nil` in
    /// answers saved before 0.8: their origin is unknown.
    var provenance: [SharingSource]?
    /// Answer: a tool gave it words others wrote (a mail, a file, a page). Only Pippa's own tools do not (`TaskDesk.ownTools`).
    var readOthers: Bool?
    /// Answer: the online AI that wrote it. Question: the online AI it went to. `nil`: the AI on this Mac.
    var destination: String?
    /// Question: when it was asked, to find it again in Pi's session (`PiSessionFiles.beginning`).
    var asked: Date?
    /// Question: the parts the person checked and shared with `destination` ("Lease.pdf", "Calendar, next 7 days").
    var shared: [String]?
    /// Question: the text the person had selected in another app (`ChatModel+Selection`).
    var selection: SelectedQuote?
    /// Answer: the online AI stayed at its limit after all of Pi's tries. From this time on, Continue picks the answer
    /// up in the same Pi session (`ChatModel.resume`).
    var resumeAfter: Date?
    /// The Pi session that answer ran in (`PiSession.resumeScope`): Continue only while typed words still go there.
    var resumeScope: String?
    /// Answer: Pippa stopped after this many steps in other apps (`stoppedAtStepLimit`).
    var stepLimit: Int?
    /// Answer: the saved facts that went along, by digest (`PersonalMemoryStore.digest`); `nil`: not reported.
    var facts: [String]?
    /// Read-only records of Pi questions answered or cancelled during this assistant message.
    var answeredQuestions: [AnsweredQuestion]?
    /// Answer: `remember` refused a number, and this is its kind (`VaultKind`). Never the number.
    var vaultOffer: String?
    /// Answer: drafts in it the person corrected, with their first wording; the text has them as corrected.
    var drafts: [DraftEdit]?
    /// Answer: its text as Pi knows it, while the person has changed it since (`ChatModel.change`).
    var known: String?
    /// Question: what it told Pi beside its words.
    var told: ChatModel.News?
}

/// The review before anything from the Mac goes to an online AI: the provider, the person's words and each part Pippa
/// read on this Mac, editable, and what stays here. Nothing is sent until the person presses Send. Its lifecycle
/// (cancel, switching conversations, a failed send) is `ShareDesk`.
typealias ShareReview = ShareDraft

extension ChatMessage {
    /// What she found, without what she said on the way there: the text after the last tool call, or all of it when
    /// nothing came after.
    var result: String {
        guard let lead, lead > 0, lead < text.count else { return text }
        let after = String(text.dropFirst(lead)).trimmingCharacters(in: .whitespacesAndNewlines)
        return after.isEmpty ? text : after
    }
}

struct Conversation: Codable, Identifiable, Equatable {
    var id: String
    var title: String
    var updated: Date
    var messages: [ChatMessage]
    var pinned: Bool?
    /// Sources of turns that were replaced: what came after may rest on them.
    var retriedSources: [SharingSource]?
    /// Saved facts the person left out of this conversation, by digest.
    var withoutFacts: [String]?
    /// Reminders and events made in turns that were replaced since: they are still on this Mac.
    var madeBefore: [PippaMCPWriteReceipt]?

    @MainActor mutating func remove(from index: Int) {
        let prior = ChatModel.localHistorySources(in: messages[index...])
        retriedSources = Set(retriedSources ?? []).union(prior).sorted()
        let made = (madeBefore ?? []) + messages[index...].flatMap(\.receipts).filter { $0.action.hasPrefix("reminder") || $0.action.hasPrefix("calendar") }
        madeBefore = made.isEmpty ? nil : made
        messages.removeSubrange(index...)
    }

    /// The answer at `index` is this Mac's and may rest on WhatsApp chats.
    @MainActor func restsOnChats(at index: Int) -> Bool { messages[index].destination == nil && localSources(through: index).contains(.chats) }

    @MainActor func localSources(through index: Int) -> Set<SharingSource> {
        ChatModel.localHistorySources(in: messages[...index]).union(retriedSources ?? [])
    }

}

/// The chat: conversations on disk (what the window shows), one answer at a time through `PiSession`.
/// Pi keeps the model's side of each conversation in its own session file.
@MainActor
final class ChatModel: ObservableObject {
    static let shared = ChatModel()

    /// Every change redraws the window, except the words of the running answer (`quietly`).
    var conversations: [Conversation] {
        get { stored }
        _modify {
            if !isQuiet { objectWillChange.send() }
            yield &stored
            if !isQuiet { ReadAloud.shared.recheck() }
        }
        set {
            if !isQuiet { objectWillChange.send() }
            stored = newValue
            if !isQuiet { ReadAloud.shared.recheck() }
        }
    }
    private var stored: [Conversation] = []
    private var isQuiet = false
    /// The running answer has new words for `LiveWords`.
    let wordsGrew = PassthroughSubject<Void, Never>()
    /// New thinking is not on screen yet (`thought`).
    private var thinkingRedraw: Task<Void, Never>?
    @Published var currentID: String? { didSet { ReadAloud.shared.recheck() } }
    struct SavedDraft {
        var input: ShareComposer
        var problem: String?
    }
    var drafts: [String: SavedDraft] = [:]
    /// Sidebar rows that exist only to reopen a draft before its first send.
    var draftRows: Set<String> = []
    var composer: ShareComposer {
        get { ShareComposer(text: draft, files: attachments, context: along, replaces: editing) }
        set { draft = newValue.text; attachments = newValue.files; along = newValue.context; editing = newValue.replaces }
    }
    var hasReviewHere: Bool {
        review != nil || desk.parked(in: currentID, handoff: false) != nil || desk.parked(in: currentID, handoff: true) != nil
    }
    @Published var draft = ""
    /// The question of this conversation the message field holds an edit of (`ChatModel+Edit`).
    @Published var editing: UUID?
    /// An edited question whose answer has not begun: what it took the place of. As long as it is here, that is what is
    /// on disk (`save`).
    var replaced: Replaced?
    /// Conversation id → what stood in its message field when an edit began.
    var beforeEdit: [String: ShareComposer] = [:]
    @Published var attachments: [URL] = []
    /// What goes along with the next question beside words and files: picked with @, quoted, a skill.
    @Published var along = QuestionContext()
    /// The place in a conversation the person opened from a search (`Transcript` goes there once).
    @Published var passage: PassageTarget?
    /// The app that was in front when Pippa was called ("Mail"), told to Pi with the next question so "this mail"
    /// works; Pi reads it with `front_read`. Shown as a dismissible chip in the composer when set.
    @Published var frontApp: String?
    /// An answer came in or failed while the chat window was not in front: Pippa Island says so for a moment, the menu
    /// bar symbol and the Dock badge until the chat opens.
    @Published var unseen: Unseen?
    enum Unseen { case answer, failed }
    @Published private(set) var isAnswering = false { didSet { if isAnswering != oldValue { taskCalls = 0 } } }
    /// Calls of `tasks` Pi has reported in this answer and that were not looked at yet (`hasReadOthersBeforeTasks`).
    private var taskCalls = 0
    /// The conversation the running answer belongs to. The person may look at another one meanwhile.
    @Published private(set) var answeringID: String?
    /// Conversations whose answer arrived while the person looked at another one: a dot in the sidebar.
    @Published private(set) var unseenIDs: Set<String> = []
    /// What the current answer read, for its dates; the person's follow-ups while it runs count as what they said.
    private(set) var evidence = DateEvidence()
    /// The answer the running turn writes into now: its first reply, or the reply after the person's latest follow-up
    /// (`steered`). `nil` when nothing runs.
    private var activeReplyID: UUID?
    /// Follow-ups typed in quick succession while the answer runs (`steer`), sent to Pi as one message once the person
    /// pauses for `steerCoalesceDelay`; `pendingSteerTarget` is the conversation they belong to.
    private var pendingSteerTexts: [String] = []
    private var pendingSteerTarget: String?
    private var steerFlushTask: Task<Void, Never>?
    /// The follow-up on its way to Pi right now: the next burst goes after it, never beside it.
    private var steerInFlight: Task<Void, Never>?
    private var steerInFlightID: UUID?
    /// How long Pippa waits for more follow-ups before sending them as one. Checks shorten it.
    static var steerCoalesceDelay: Duration = .milliseconds(250)
    /// Hands one follow-up to Pi; `false` when nothing was sent. Checks put a stand-in here.
    var steerSender: @MainActor (String) async -> Bool = { await PiSession.shared.steer($0) }
    /// Sources of tool calls that have started but not ended.
    private var pendingSources: [String: ChatSource] = [:]
    /// Running steps that reported progress: their label without it. Notes files of running reads, by call.
    private var stepLabels: [String: String] = [:]
    private var pendingNotes: [String: String] = [:]
    /// Files the answer's searches found, by call (`ChatModel+Files`).
    var searchResults: [String: FileSearchCard] = [:]
    /// Counts up when a card asks for the keyboard in the composer ("Ask about this").
    @Published var composerFocus = 0
    /// The question field has the keyboard (`FreeKeyboard`).
    var composerHasKeyboard = false
    /// When the running answer started, for the live "Thinking … 12 s".
    @Published private(set) var answerStarted: Date?
    /// The AI on this Mac is starting or loading into memory before the question goes out (shown once it takes a moment).
    @Published private(set) var startingAI = false
    private var startingTask: Task<Void, Never>?
    /// Words of the answer are coming in right now. Text already there says nothing about it: after a first sentence
    /// Pippa often thinks or reads on.
    @Published private(set) var isWriting = false
    /// Pi waits before it tries the online AI again, with the seconds left, counted down once a second.
    @Published var retryWait: RetryWait?
    var retryTick: Task<Void, Never>?
    private var answer: Task<Void, Never>?
    /// The Stop clean-up of the ending answer: any queued conversation waits for it before starting Pi.
    private var stopTask: Task<Void, Never>?
    /// One PDF runs on its own, beside any answer: in `pdfConversationID`, writing into `pdfReplyID`.
    struct CompletedPDF: Equatable, Sendable {
        let conversationID: String
        let messageID: UUID
        let failed: Bool
    }
    @Published private(set) var isMakingPDF = false
    @Published private(set) var pdfConversationID: String?
    @Published private(set) var lastCompletedPDF: CompletedPDF?
    private var pdfTask: Task<Void, Never>?
    private var pdfReplyID: UUID?
    private var pdfStarted: Date?
    /// One message per conversation, written while another conversation answers; sent in order once that answer ends
    /// (`drainNextQueued`), under the AI settings it was written for.
    struct QueuedSend: Equatable {
        var conversationID: String
        var text: String
        var files: [String]
        var along = QuestionContext()
        var frontApp: String?
        var replaces: UUID?
        var settings: InferenceSettings
        var settingsRevision: Int
        var destination: ShareDestination?
    }
    @Published private(set) var queuedSends: [String: QueuedSend] = [:]
    private var queuedOrder: [String] = []
    /// What is offered under the latest answer (`ChatModel+NextSteps`).
    @Published var offeredSteps: OfferedSteps?
    var nextStepsTask: Task<Void, Never>?
    /// One question on its way to Pi, with everything said about it.
    struct Question {
        var outgoing: PiSession.Outgoing
        var conversation: String
        var handoff = false
        /// Saved facts the person left out, by digest.
        var without: [String] = []
        /// WhatsApp chats were read in it: then no new fact is saved.
        var chats = false
    }
    /// Hands one question to Pi and reports what happens until it settles. Checks put a stand-in here.
    var piSender: @MainActor (Question, _ onStarting: @escaping (Bool) -> Void, _ onEvent: @escaping (PiRPCEvent) -> Void) async throws -> Void = {
        try await PiSession.shared.ask($0.outgoing, conversation: $0.conversation, handoff: $0.handoff, without: $0.without, chats: $0.chats, onStarting: $1, onEvent: $2)
    }
    /// Checks capture the actual question here so no test message reaches Pi.
    var startForCheck: (@MainActor (_ id: String, _ text: String, PiSession.Outgoing) -> Void)?
    /// "Stop" was pressed for the running answer.
    var stopRequested = false
    /// Counts answers, so a late result of an earlier one never lands on a newer one.
    private var generation = 0
    /// The answer Pi is being heard for. What comes in for an earlier one belongs to nobody.
    private var hears: Int?
    /// The review open while the person checks what goes to an online AI, and the ones parked with their edits.
    /// Changed only by the sharing methods (`ChatModel+Sharing.swift`).
    @Published var desk = ShareDesk()
    /// Open while the person checks what goes to an online AI (`ShareReview`). Set directly only by snapshots.
    var review: ShareReview? {
        get { desk.open }
        set { desk.present(newValue) }
    }

    /// Reading and writing conversation files, away from the window.
    let store: ConversationStore
    /// Deleted conversations Undo can still bring back, the latest last (`ChatModel+Deleting.swift`).
    @Published var deletions: [Deletion] = []
    /// Conversations that could not be put aside and so were not deleted (the bar below the list says it).
    @Published var deletionProblem: String?
    /// The Pi sessions of deleted conversations and of those that came back, moved one step after the other (`file`). A
    /// question waits for it, or Pi would begin a new session beside the old one; so does quitting.
    var filing: Task<Void, Never>?
    /// Ends the Pi that holds a conversation, before its session moves. Checks use a stand-in.
    var releasePi: @MainActor (String) async -> Void = { await PiSession.shared.release($0) }
    /// The browser with a page for each conversation. Checks bring one of their own.
    var browser = WKBrowserSession.shared
    /// Where ⌘Z of the window comes from. Checks use one of their own.
    var undoManager: @MainActor () -> UndoManager? = { ChatWindow.shared.undoManager }
    /// The saved conversations have been read (the sidebar says "nothing here" only after that).
    @Published private(set) var isLoaded = false
    /// Saved conversation files (or their folder) that could not be read: the sidebar says so instead of "nothing here".
    @Published private(set) var unreadable = 0
    /// Snapshots show sample conversations: the saved ones, read later, must not join them.
    private(set) var showsSample = false
    private var terminateWatch: NSObjectProtocol?

    var current: Conversation? { conversations.first { $0.id == currentID } }
    /// The conversation with the running answer (not necessarily the one on screen).
    var answering: Conversation? { answeringID.flatMap { id in conversations.first { $0.id == id } } }
    /// `hasReadOthers` for a call of `tasks`, which reaches the app on another way than Pi's report of what it called before:
    /// a script can read a file and start a task at once. Pi reports in order, so once this call is reported, so is all
    /// before it. Without a report in time the answer is the careful one.
    func hasReadOthersBeforeTasks(_ id: String?) async -> Bool {
        for _ in 0..<200 where taskCalls == 0 { try? await Task.sleep(for: .milliseconds(10)) }
        guard taskCalls > 0 else { return true }
        taskCalls -= 1
        return hasReadOthers(id)
    }
    /// The conversation gets something from WhatsApp chats now. Kept with it, whatever becomes of the answer: Pi's session
    /// has it from here on, also after Stop or a crash. One that is not in the list has nothing to keep.
    func noteChats(_ id: String?) async -> Bool {
        guard let index = conversations.firstIndex(where: { $0.id == id }) else { return true }
        guard conversations[index].retriedSources?.contains(.chats) != true else { return true }
        conversations[index].retriedSources = Set(conversations[index].retriedSources ?? []).union([.chats]).sorted()
        return await store.saveNow(replaced.map { $0.old.id == id ? $0.undone(conversations[index]) : conversations[index] } ?? conversations[index])
    }

    /// What a task takes along from its conversation. One that is not known counts as having read chats.
    func taskOrigin(_ id: String?) -> (chats: Bool, without: [String]?) {
        guard let conversation = conversations.first(where: { $0.id == id }) else { return (true, nil) }
        let read = Self.localHistorySources(in: conversation.messages[...]).union(conversation.retriedSources ?? [])
        return (read.contains(.chats), conversation.withoutFacts)
    }
    /// Whether words of others are in this conversation: read by a tool, attached or quoted. Then they could be behind what
    /// Pi asks for, and a task needs a yes. An unknown conversation counts.
    func hasReadOthers(_ id: String?) -> Bool {
        guard let id, let conversation = conversations.first(where: { $0.id == id }) else { return true }
        return conversation.retriedSources?.isEmpty == false || conversation.messages.contains { message in
            message.role == .user ? !message.files.isEmpty || message.along != nil || message.selection != nil
                : message.readOthers == true || message.provenance != [] || message.sources?.isEmpty == false
        }
    }
    /// The running answer belongs to the conversation on screen (Stop shows there, not elsewhere).
    var isAnsweringHere: Bool { isAnswering && (answeringID == nil || answeringID == currentID) }
    /// One PDF is being made in the conversation on screen (Stop shows there when nothing is typed).
    var isMakingPDFHere: Bool { isMakingPDF && pdfConversationID == currentID }
    /// The message waiting in the conversation on screen.
    var queuedHere: QueuedSend? { currentID.flatMap { queuedSends[$0] } }
    /// Another conversation answers: what is typed here may wait for it and go out afterwards (`send`).
    var canQueueHere: Bool {
        isAnswering && !isAnsweringHere && review == nil && queuedHere == nil
            && !composer.isEmpty
    }

    /// `store`: checks use one in a folder of their own.
    init(store: ConversationStore? = nil) {
        self.store = store ?? ConversationStore(folder: Pippa.supportDirectory.appendingPathComponent("conversations", isDirectory: true),
                                                sessions: PiSession.sessionDirectory)
        load()
        // Quitting waits for the last writes, so an answer that just ended is on disk.
        let store = self.store
        terminateWatch = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                                object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveTyped() }
            store.flush()
        }
    }

    // MARK: Conversations

    func newConversation() {
        if let current, !draftRows.contains(current.id), current.messages.isEmpty, composer.isEmpty,
           problem == nil, !hasReviewHere, queuedHere == nil { return }
        // Dictation never runs on into another conversation.
        if VoiceInputModel.shared.isActive { VoiceInputModel.shared.stopForImmediateAction() }
        saveComposer()
        desk.select(nil)
        currentID = nil
        // The app in front belonged to the question being written; it never moves into another conversation.
        composer = ShareComposer(); frontApp = nil; problem = nil
    }

    /// Before the first send there is no conversation yet. Give a draft a sidebar entry only
    /// when leaving it. Like other drafts it stays in memory and never enters the model's history.
    private func saveComposer(carrying: Bool = false) {
        if let id = currentID, draftRows.contains(id), (carrying || composer.isEmpty), !hasReviewHere {
            draftRows.remove(id)
            conversations.removeAll { $0.id == id }
            browser.renameConversation(id, to: nil)
            // Another page is open beside the empty conversation already: this one ends with its draft.
            browser.forgetConversation(id)
            return
        }
        guard !carrying, !composer.isEmpty || (currentID != nil && problem != nil) else { return }
        let id = currentID ?? UUID().uuidString.lowercased()
        if currentID == nil || draftRows.contains(id) {
            let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = text.isEmpty ? attachments.first?.lastPathComponent ?? T("New Conversation", table: "App") : text
            if draftRows.insert(id).inserted {
                conversations.insert(Conversation(id: id, title: String(title.prefix(60)), updated: Date(), messages: []), at: 0)
                if currentID == nil { browser.renameConversation(nil, to: id) }
            } else if let index = conversations.firstIndex(where: { $0.id == id }) {
                conversations[index].title = String(title.prefix(60))
            }
        }
        drafts[id] = SavedDraft(input: composer, problem: problem)
    }

    /// The Island may carry an ordinary draft into an empty field. Never displace a draft or move a review.
    func select(_ id: String, carryingIslandDraft: Bool = false) {
        if currentID != id {
            if VoiceInputModel.shared.isActive { VoiceInputModel.shared.stopForImmediateAction() }
            let saved = drafts.removeValue(forKey: id)
            // With chips, or as an edit, it is the window's draft, not the Island's: it stays in its conversation.
            let carry = carryingIslandDraft && saved == nil && !hasReviewHere && problem == nil && along.isEmpty && editing == nil
            saveComposer(carrying: carry)
            if !carry {
                composer = saved?.input ?? ShareComposer()
                problem = saved?.problem
                frontApp = nil
            }
            desk.select(id)
            currentID = id
        }
        unseenIDs.remove(id)
    }

    /// The deleting methods (`ChatModel+Deleting.swift`) change what only this file may set.
    func markSeen(_ id: String) { unseenIDs.remove(id) }
    func markUnseen(_ ids: [String]) { unseenIDs.formUnion(ids) }
    func forgetCompletedPDF() { lastCompletedPDF = nil }

    func rename(_ id: String, to title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        cancelTitleRefinement(for: id)
        draftRows.remove(id)
        conversations[index].title = String(title.prefix(80))
        save(id)
    }

    func togglePin(_ id: String) {
        guard let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        conversations[index].pinned = conversations[index].pinned == true ? nil : true
        save(id)
    }

    // MARK: Undo

    /// Receipts being undone right now (message id, receipt index): the button stays disabled meanwhile.
    @Published var undoing: Set<String> = []
    /// Conversation id → what the person undid that Pi has not heard of yet; told with the next question.
    var undoneNotes: [String: [String]] = [:]
    /// Ask Again would lose what the person made of the answer: asked first (`ChatModel+Artifacts`).
    @Published var retryQuestion: RetryQuestion?

    // MARK: Asking

    func send() {
        if VoiceInputModel.shared.isActive { VoiceInputModel.shared.stopForImmediateAction() }
        guard review == nil, !composer.isEmpty, !isAnswering || canQueueHere else { return }
        submit(composer, front: frontApp, clearComposer: true)
    }

    /// What Pippa Island shows of the question: words and files. The chips are in the window only.
    var hasIslandQuestion: Bool { !ShareComposer(text: draft, files: attachments).isEmpty }

    /// Send only the Island field. A different target may already have an unsent draft of its own.
    func sendFromIsland(following id: String?) {
        guard !isAnswering, hasIslandQuestion, id == currentID ? review == nil : !hasReviewHere else { return }
        // The island does not show what an edit replaces, so a question from there replaces nothing.
        let input = ShareComposer(text: draft, files: attachments), front = frontApp
        // The person does not see the chips there: what was picked with @, a quote and a skill wait in the window. After an
        // edit, what was typed before it is back there.
        composer = editing == nil ? ShareComposer(context: along) : currentID.flatMap { beforeEdit.removeValue(forKey: $0) } ?? ShareComposer()
        frontApp = nil; problem = nil
        if id != currentID { if let id { select(id) } else { newConversation() } }
        submit(input, front: front)
    }

    /// Told about every message the person sends: its words, whether files, chips or a skill go with it (the words alone would
    /// ask something else), whether it opens the conversation, and which.
    var onSend: ((String, _ hasMore: Bool, _ opensConversation: Bool, _ conversation: String) -> Void)?

    /// Told about words of Pippa's own, from one of her buttons or For You: sending them is no habit of the person's.
    var onOwnWords: ((String) -> Void)?

    /// Puts words of Pippa's own into the field.
    func suggest(_ prompt: String) {
        onOwnWords?(prompt)
        draft = prompt
    }

    /// Only a send from this conversation consumes its composer. Retries and Island follow-ups
    /// have their own input but use the same sharing and queue checks.
    func submit(_ input: ShareComposer, front: String? = nil, clearComposer: Bool = false) {
        let settings = SettingsModel.shared.inferenceSettings
        let destination = ShareDestination.active(settings)
        let limited = settings.isRestrictedOnline(destination)
        var input = input
        if limited { input.context.skill = nil }
        guard !input.isEmpty else { return }
        var text = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
        // A skill alone asks its own question.
        if text.isEmpty, let skill = input.context.skill { text = PippaSkill.bundled.first { $0.name == skill.name }?.prompt ?? skill.title }
        let files = input.files.map(\.path)
        let id = currentID ?? UUID().uuidString.lowercased()
        // Files, quotes and what was picked with @ reach an online AI without Mac access only through the review.
        if limited, !files.isEmpty || input.context.hasMacContent {
            if isAnswering {
                problem = T("Files for the online AI need a check first. Send them once Pippa has finished the other answer.", table: "App")
            } else if let destination {
                startReview(destination, handoff: false, composer: input)
            }
            return
        }
        if destination != nil, input.context.quotes.contains(where: restsOnChats) {
            problem = T("This passage may come from WhatsApp, which stays on this Mac. To ask about it, switch to the AI on this Mac.", table: "App")
            return
        }
        onSend?(text, !files.isEmpty || !input.context.isEmpty, current?.messages.isEmpty != false, id)
        if clearComposer { composer = ShareComposer(); frontApp = nil; problem = nil }
        if isAnswering {
            ensureConversation(id, text: text, files: files, fallback: Self.name(input.context))
            queuedSends[id] = QueuedSend(conversationID: id, text: text, files: files, along: input.context, frontApp: front, replaces: input.replaces,
                                         settings: settings, settingsRevision: PiSession.shared.settingsRevision, destination: destination)
            queuedOrder.append(id)
        } else {
            sendNow(text, files: files, along: input.context, front: front, in: id, destination: destination, limited: limited, replacing: input.replaces)
        }
    }

    private func sendNow(_ text: String, files: [String], along: QuestionContext, front: String?, in id: String,
                         destination: ShareDestination?, limited: Bool, replacing: UUID?) {
        let news = news(in: id, before: replacing, online: destination != nil)
        guard let outgoing = Self.outgoing(text, files: files, along: along, frontApp: front, undone: news.undone, changed: news.notes, online: limited) else { return }
        ask(text, files: files, along: along, outgoing: outgoing, in: id, destination: destination?.label, tells: limited ? nil : news, replacing: replacing)
    }

    /// The person takes a waiting message back: its words and files return to its composer.
    func cancelQueued(in id: String) {
        queuedOrder.removeAll { $0 == id }
        guard let queued = queuedSends.removeValue(forKey: id) else { return }
        restoreQueued(queued, problem: nil)
    }

    /// The oldest waiting message goes out once no answer runs. Only under the AI settings it was written for: after a
    /// change (including sharing rules or capabilities) it goes back into its composer with a sentence, never to the new AI on its own.
    func drainNextQueued(currentSettings: InferenceSettings? = nil) {
        guard !isAnswering else { return }
        while !queuedOrder.isEmpty {
            let id = queuedOrder.removeFirst()
            guard let queued = queuedSends.removeValue(forKey: id), conversations.contains(where: { $0.id == id }) else { continue }
            let settings = currentSettings ?? SettingsModel.shared.inferenceSettings
            let destination = ShareDestination.active(settings)
            guard settings == queued.settings, PiSession.shared.settingsRevision == queued.settingsRevision,
                  destination == queued.destination else {
                restoreQueued(queued, problem: T("The AI settings changed while your message waited. Check it and send it again.", table: "App"))
                continue
            }
            sendNow(queued.text, files: queued.files, along: queued.along, front: queued.frontApp, in: id,
                    destination: destination, limited: settings.isRestrictedOnline(destination), replacing: queued.replaces)
            return
        }
    }

    /// Puts a waiting message back into its conversation's composer, before anything typed there since.
    private func restoreQueued(_ queued: QueuedSend, problem: String?) {
        let id = queued.conversationID
        restoreDraft(queued.text, files: queued.files.map { URL(fileURLWithPath: $0) }, along: queued.along, to: id, replaces: queued.replaces)
        if let problem {
            if currentID == id { self.problem = problem } else { drafts[id]?.problem = problem }
        }
    }

    /// The person may send a short follow-up into the answer running here: typed words only, no files, no review, and
    /// only while Pi's turn takes one (`PiSession.canSteer`: not a single question, an approved message or a turn after
    /// the settings changed). Follow-ups in quick succession go as one (`steer`).
    var canSteerHere: Bool { canSteer(fromIsland: false) }

    /// Pippa Island does not show the chips that wait in the window, so there they neither hold the words back nor go along.
    private func canSteer(fromIsland: Bool) -> Bool {
        isAnsweringHere && review == nil && attachments.isEmpty && (fromIsland || along.isEmpty) && PiSession.shared.canSteer
    }

    /// Sends the draft into the running answer; Pi reads it after its current step and it shows as the person's message
    /// (`steered`). Follow-ups within `steerCoalesceDelay` of each other go to Pi as one message (sent right away when
    /// an open approval card waits, cancelling the card once Pi accepts the follow-up). Refused by Pi: the words go back
    /// into the composer.
    func steer(fromIsland: Bool = false) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSteer(fromIsland: fromIsland), !text.isEmpty else { return }
        if VoiceInputModel.shared.isActive { VoiceInputModel.shared.stopForImmediateAction() }
        let targetID = answeringID ?? currentID
        let turn = generation
        let immediate = Approvals.shared.hasOpenQuestions(in: targetID)
        draft = ""
        pendingSteerTexts.append(text)
        pendingSteerTarget = targetID
        steerFlushTask?.cancel()
        steerFlushTask = Task { [weak self] in
            if !immediate {
                try? await Task.sleep(for: Self.steerCoalesceDelay)
                guard !Task.isCancelled else { return }
            }
            await self?.flushSteer(turn: turn)
        }
    }

    /// Sends every buffered follow-up as one, after the one still on its way. A newer `steer` meanwhile takes over.
    /// Bound to `turn`: if the answer ended, stopped or a new answer started meanwhile, words go back to the composer.
    private func flushSteer(turn: Int) async {
        while let inFlight = steerInFlight {
            await inFlight.value
            if Task.isCancelled { return }
        }
        guard !Task.isCancelled, !pendingSteerTexts.isEmpty else { return }
        let combined = pendingSteerTexts.joined(separator: "\n")
        let targetID = pendingSteerTarget
        pendingSteerTexts = []
        pendingSteerTarget = nil
        steerFlushTask = nil
        guard generation == turn, isAnswering, !stopRequested, answeringID == targetID else {
            restoreDraft(combined, to: targetID)
            return
        }
        let token = UUID()
        let send = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.steerInFlightID == token {
                    self.steerInFlight = nil
                    self.steerInFlightID = nil
                }
            }
            guard self.generation == turn, self.isAnswering, !self.stopRequested, self.answeringID == targetID else {
                self.restoreDraft(combined, to: targetID)
                return
            }
            let accepted = await self.steerSender(combined)
            if accepted { Approvals.shared.cancelForSteer(in: targetID) }
            else { self.restoreDraft(combined, to: targetID) }
        }
        steerInFlight = send
        steerInFlightID = token
        await send.value
    }

    /// Follow-ups not yet sent when the answer stops or ends go back into their composer, never into a later answer.
    private func dropPendingSteer() {
        steerFlushTask?.cancel()
        steerFlushTask = nil
        let unsent = pendingSteerTexts.joined(separator: "\n")
        let targetID = pendingSteerTarget
        pendingSteerTexts = []
        pendingSteerTarget = nil
        restoreDraft(unsent, to: targetID)
    }

    /// Return a cancelled queue entry or an undelivered follow-up before anything typed since.
    func restoreDraft(_ text: String, files: [URL] = [], along: QuestionContext = QuestionContext(), to id: String?, replaces: UUID? = nil) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty || !files.isEmpty || !along.isEmpty else { return }
        var saved = self[field: id]
        if !cleaned.isEmpty {
            saved.text = saved.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? cleaned : cleaned + "\n\n" + saved.text
        }
        saved.files = files + saved.files.filter { !files.contains($0) }
        saved.context.mentions = along.mentions + saved.context.mentions.filter { !along.mentions.contains($0) }
        saved.context.quotes = along.quotes + saved.context.quotes.filter { !along.quotes.contains($0) }
        saved.context.skill = saved.context.skill ?? along.skill
        saved.replaces = replaces ?? saved.replaces
        self[field: id] = saved
    }

    /// What stands in the message field of a conversation, the one shown or another.
    subscript(field id: String?) -> ShareComposer {
        get { currentID == id ? composer : id.flatMap { drafts[$0]?.input } ?? ShareComposer() }
        set {
            if currentID == id { composer = newValue } else if let id { drafts[id] = SavedDraft(input: newValue, problem: drafts[id]?.problem) }
        }
    }

    /// What goes to Pi for the composer's content: everything for the AI on this Mac; for an online AI only typed words,
    /// and `nil` (review first) as soon as a file, a quote or something picked with @ is there. The app in front, undo
    /// notes, what the person changed in answers and a skill (an online Pi has none) never go online.
    static func outgoing(_ text: String, files: [String], along: QuestionContext = QuestionContext(), frontApp: String?, undone: [String],
                         changed: [String] = [], online: Bool) -> PiSession.Outgoing? {
        guard online else { return .local(prompt(text, files: files, along: along, frontApp: frontApp, undone: undone, changed: changed)) }
        return files.isEmpty && !along.hasMacContent ? .typed(text) : nil
    }

    /// Names a conversation that began without words or files.
    private static func name(_ along: QuestionContext) -> String {
        along.mentions.first?.title ?? along.quotes.first.map { Mention.line($0) } ?? along.skill?.title ?? ""
    }

    private func ensureConversation(_ id: String, text: String, files: [String], fallback: String = "") {
        let index = conversations.firstIndex { $0.id == id }
        guard index == nil || draftRows.remove(id) != nil else { return }
        let name = files.first.map { URL(fileURLWithPath: $0).lastPathComponent } ?? fallback
        let title = String((text.isEmpty ? name : text).prefix(60))
        if let index { conversations[index].title = title } else { startConversation(id, title: title) }
        if !text.isEmpty && !showsSample { refineTitleIfUnchanged(conversationID: id, initialTitle: title, prompt: text) }
    }

    /// One question and its answer, in `conversation` (the one shown when `nil`). `destination`: the online AI it goes to
    /// (shown on both). `review`: the approved review it came from; if the answer fails, refused or mid-way, the review is
    /// parked there with its edits and its words go back only into an empty composer (`ShareDesk.failed`), never resent.
    func ask(_ text: String, files: [String], along: QuestionContext = QuestionContext(), outgoing: PiSession.Outgoing, in conversation: String? = nil, handoff: Bool = false,
             destination: String? = nil, shared: [String]? = nil, review: ShareReview? = nil, tells news: News? = nil, replacing: UUID? = nil) {
        let id = conversation ?? currentID ?? UUID().uuidString.lowercased()
        ensureConversation(id, text: text, files: files, fallback: shared?.first ?? Self.name(along))
        if let startForCheck { startForCheck(id, text, outgoing); return }
        let here = conversations.first { $0.id == id }?.messages ?? []
        var question = ChatMessage(role: .user, text: text, files: files, along: along.isEmpty ? nil : along, destination: destination, shared: shared)
        question.asked = Date()
        // An edited question takes the place of the old one and of all below it.
        if let replacing { takeOut(replacing, in: id, for: question.id) }
        append(question, to: id)
        // The question is on disk before the answer starts: a crash or quit mid-answer never loses it. An edited one is
        // once its answer begins; until then the old one is.
        save(id)
        let reply = ChatMessage(role: .assistant, text: "", provenance: [], destination: destination)
        append(reply, to: id)
        let started = Date()
        begin(started, in: id)
        activeReplyID = reply.id
        _ = PippaMCPService.writeNotes.take()
        searchResults = [:]
        evidence = DateEvidence(); pendingSources = [:]; stepLabels = [:]; pendingNotes = [:]
        switch outgoing {
        case .local(let prompt), .typed(let prompt):
            // A date in a quoted answer is still the answer's: it proves nothing about itself.
            evidence.add(prompt: QuestionContext.prompt(quotes: along.quotes).map { prompt.replacingOccurrences(of: $0, with: "") } ?? prompt)
            // Text from another app is not an answer's.
            for quote in along.quotes where here.selection(quoted: quote) != nil { evidence.add(prompt: quote) }
        case .approved(let approval): evidence.add(prompt: approval.message)
        }
        let turn = generation
        PiSession.shared.onSteeringChange = { [weak self] in self?.objectWillChange.send() }
        answer = Task { [question] in
            var refused = false
            var mcpTurnID: UUID?
            await filing?.value
            do {
                try await putAsideSessions(for: question.id)
                // Stopped before it went out: nothing is asked any more.
                if stopRequested || Task.isCancelled { throw CancellationError() }
                try await PippaMCPService.$onBeginTurn.withValue({ turnID in
                    mcpTurnID = turnID
                    // On disk with its run before any tool runs (RunJournal.swift).
                    self.update(self.activeReplyID ?? reply.id, in: id) { $0.run = RunSummary(run: turnID) }
                    self.save(id)
                }) {
                    hears = turn
                    defer { if hears == turn { hears = nil } }
                    try await piSender(Question(outgoing: outgoing, conversation: id, handoff: handoff, without: conversations.first { $0.id == id }?.withoutFacts ?? [], chats: taskOrigin(id).chats),
                                       { self.starting($0) }) { if self.hears == turn { self.apply($0, in: id) } }
                }
            } catch is CancellationError {
            } catch let failure as PiSession.Failure where failure == .needsReview || failure == .destinationChanged || failure == .settingsChanged {
                refused = true
                let canRestore = currentID == id && composer.isEmpty
                if review != nil || canRestore && replaced?.question != question.id {
                    if let index = conversations.firstIndex(where: { $0.id == id }) {
                        conversations[index].messages.removeAll { $0.id == question.id || $0.id == reply.id }
                    }
                    if let review { parkFailed(review, in: id, problem: failure.localizedDescription) }
                    else { composer = ShareComposer(text: text, files: files.map { URL(fileURLWithPath: $0) }, context: along) }
                    if currentID == id { problem = failure.localizedDescription }
                } else {
                    // Keep both drafts: the refused question in its own conversation and the new text in the composer.
                    update(activeReplyID ?? reply.id, in: id) { $0.error = failure.localizedDescription }
                }
            } catch {
                if !stopRequested { update(activeReplyID ?? reply.id, in: id) { $0.error = error.localizedDescription } }
            }
            // After a follow-up from the person the turn ends in the reply to it: the receipt, cards and dates go there.
            let last = activeReplyID ?? reply.id
            // A failure Pi streamed (the provider's error, the answer cut off) counts like a thrown one.
            if let review, !refused, !stopRequested,
               let failure = conversations.first(where: { $0.id == id })?.messages.first(where: { $0.id == last })?.error {
                parkFailed(review, in: id, problem: failure)
            }
            if let replaced, replaced.question == question.id {
                // Stopped or failed before a word of the new answer: nothing is lost.
                await putBack(replaced, returnsWords: review == nil || stopRequested && !refused)
                refused = true
            }
            var cards = PippaMCPService.takeReadCards(turnID: mcpTurnID)
            cards += await PippaMCPService.fileChangeCards(mcpTurnID)
            cards = await fileSearchCards(cards, turn: mcpTurnID)
            let receipts = PippaMCPService.writeNotes.take()
            let run = await PippaMCPService.runSummary(mcpTurnID)
            let stopped = stopRequested
            if refused { end(failed: true); save(id); offerNextSteps(in: id); return }
            // Every reply of the turn ran in the same one.
            let session = PiSession.shared.answerSession
            for message in conversations.first(where: { $0.id == id })?.messages.drop(while: { $0.id != question.id }) ?? [] where message.role == .assistant {
                update(message.id, in: id) { $0.session = session }
            }
            // A question still open (Stop) closes before the times are set: waiting for the person was no work.
            Approvals.shared.cancelAll()
            update(last, in: id) { message in
                message.cards = FileSearchCard.focused(MailCard.focused(cards, on: message.text), on: message.text)
                // The person may have made a reminder from the text while it came in.
                message.receipts += receipts
                message.run = run
                let dates = evidence.unsupported(in: message.text)
                message.unsupportedDates = dates.isEmpty ? nil : dates
                let checked = evidence.supported(in: message.text)
                message.checkedDates = checked.isEmpty ? nil : checked
                for index in message.steps.indices where !message.steps[index].done {
                    message.steps[index].done = true
                    message.steps[index].ended = Date()
                }
                message.duration = Date().timeIntervalSince(answerStarted ?? started)
                if stopped {
                    message.stopped = true
                    message.resumeAfter = nil
                    message.resumeScope = nil
                    // Pi reports the abort as an error; the person asked for it, so it is no failure.
                    message.error = nil
                }
            }
            // Without an answer nobody knows whether Pi has heard it: the next question says it again.
            if let news, !stopped, conversations.first(where: { $0.id == id })?.messages.first(where: { $0.id == last })?.error == nil { told(news, by: question.id, in: id) }
            // Done before the stats: a slow `get_session_stats` never leaves the window stuck in "answering".
            end()
            offerNextSteps(in: id, asks: true)
            if !stopped {
                if !ChatWindow.shared.isKey {
                    unseen = conversations.first(where: { $0.id == id })?.messages.last?.error == nil ? .answer : .failed
                }
                if currentID != id { unseenIDs.insert(id) }
            }
            save(id)
            // Stop does not wait for a step that is under way in another app: the receipt counts it again once it is done.
            if stopped, run?.appUnclear != nil { await AppUseSession.shared.settled(); refreshRuns() }
            guard let usage = await PiSession.shared.contextUsage(), generation == turn else { return }
            update(last, in: id) { $0.context = usage }
            save(id)
        }
    }

    /// A sentence over the composer when something was not sent (the online AI changed meanwhile).
    @Published var problem: String?

    /// Stages a picked Photos image into Pippa's Inbox off the main actor and attaches its URL (used in local & Mac-access modes).
    func attachLocalPhotoData(_ data: Data, suggestedName: String) async {
        guard !data.isEmpty else { return }
        let originConversationID = currentID
        let destination = await Task.detached(priority: .userInitiated) {
            Self.stageLocalPhotoData(data, suggestedName: suggestedName)
        }.value
        guard let destination else {
            if currentID == originConversationID && !isAnswering {
                problem = T("Pippa couldn’t read this photo.", table: "App")
            }
            return
        }
        guard currentID == originConversationID && !isAnswering else {
            let folder = destination.deletingLastPathComponent()
            Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: folder) }
            return
        }
        if !attachments.contains(destination) {
            attachments.append(destination)
        }
    }

    private nonisolated static func stageLocalPhotoData(_ data: Data, suggestedName: String) -> URL? {
        guard !data.isEmpty else { return nil }
        let rawName = URL(fileURLWithPath: suggestedName).lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBase: String
        if rawName.isEmpty || rawName == "." || rawName == ".." {
            cleanBase = "Photo"
        } else {
            let stem = URL(fileURLWithPath: rawName).deletingPathExtension().lastPathComponent
                .trimmingCharacters(in: .whitespacesAndNewlines)
            cleanBase = (stem.isEmpty || stem == "." || stem == "..") ? "Photo" : stem
        }
        let inferredExt: String? = {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let cfType = CGImageSourceGetType(source) else { return nil }
            return UTType(cfType as String)?.preferredFilenameExtension
        }()
        let rawFallbackExt = URL(fileURLWithPath: rawName).pathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeFallbackExt = rawFallbackExt.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } ? rawFallbackExt : ""
        let ext: String
        if let inferredExt, !inferredExt.isEmpty {
            ext = inferredExt.lowercased()
        } else if !safeFallbackExt.isEmpty {
            ext = safeFallbackExt.lowercased()
        } else {
            ext = "jpg"
        }
        let fileName = "\(cleanBase).\(ext)"

        let fm = FileManager.default
        guard let folder = try? Inbox.freshFolder() else { return nil }
        let destination = folder.appendingPathComponent(fileName)
        do {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: Inbox.directory.path)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try data.write(to: destination, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
            return destination
        } catch {
            try? fm.removeItem(at: folder)
            return nil
        }
    }

    /// Dropped photos or PDFs, one PDF: done by the app itself, no model needed. It runs beside any answer and never
    /// touches it; into a new conversation when the one on screen is answering, so the answer's words stay its own.
    func makePDF() {
        guard !isMakingPDF, !attachments.isEmpty else { return }
        lastCompletedPDF = nil
        let files = attachments
        attachments = []
        let id: String
        if let current, !(isAnswering && answeringID == current.id) { id = current.id } else {
            if currentID != nil {
                saveComposer()
                composer = ShareComposer(); frontApp = nil; problem = nil
            }
            id = UUID().uuidString.lowercased()
            desk.select(id)
        }
        ensureConversation(id, text: "", files: [], fallback: T("One PDF", table: "App"))
        append(ChatMessage(role: .user, text: T("Make one PDF", table: "App"), files: files.map(\.path)), to: id)
        save(id)
        let reply = ChatMessage(role: .assistant, text: T("Making one PDF…", table: "App"))
        append(reply, to: id)
        let started = Date()
        isMakingPDF = true
        pdfConversationID = id
        pdfReplyID = reply.id
        pdfStarted = started
        pdfTask = Task { [weak self] in
            let result = await PippaMCPService.makePDF(files)
            // Stopped or deleted meanwhile (`stopPDF`, `delete`): that already settled the reply.
            guard let self, !Task.isCancelled, self.pdfReplyID == reply.id else { return }
            self.update(reply.id, in: id) { message in
                message.duration = Date().timeIntervalSince(started)
                message.text = ""
                if let card = result.card { message.cards = [card] }
                if result.failed { message.error = result.text } else if result.card == nil { message.text = result.text }
            }
            self.lastCompletedPDF = CompletedPDF(conversationID: id, messageID: reply.id, failed: result.failed)
            self.finishPDF()
            self.save(id)
        }
    }

    /// Stops the PDF being made: the reply says it stopped, at once, whatever the conversion still does.
    func stopPDF() {
        guard isMakingPDF else { return }
        pdfTask?.cancel()
        if let id = pdfConversationID, let replyID = pdfReplyID {
            let started = pdfStarted
            update(replyID, in: id) { message in
                message.text = ""
                message.stopped = true
                message.duration = started.map { Date().timeIntervalSince($0) }
            }
            finishPDF()
            save(id)
        } else {
            finishPDF()
        }
    }

    private func finishPDF() {
        isMakingPDF = false
        pdfConversationID = nil
        pdfReplyID = nil
        pdfStarted = nil
        pdfTask = nil
    }

    var canMakePDF: Bool { OnePDF.isOffered(for: attachments) }

    /// Stop in the composer: the answer here, otherwise the PDF being made here.
    func stop() {
        if isAnsweringHere { stopAnswer() } else if isMakingPDFHere { stopPDF() }
    }

    /// The Island shows active work even when its conversation is in the background.
    func stopActiveWork() {
        if isAnswering { stopAnswer() } else if isMakingPDF { stopPDF() }
    }

    /// "Stop": Pi aborts the answer and settles, the answer is marked as stopped. Should Pi not settle soon after,
    /// the answer task is cancelled, so the window never stays in "answering".
    private func stopAnswer() {
        guard isAnswering, !stopRequested else { return }
        stopRequested = true
        dropPendingSteer()
        waitForRetry(nil)
        let running = answer
        let targetID = answeringID
        stopTask = Task { [weak self] in
            let undelivered = await PiSession.shared.stop()
            if !undelivered.isEmpty { self?.restoreDraft(undelivered.joined(separator: "\n"), to: targetID) }
        }
        Task {
            try? await Task.sleep(for: .seconds(3))
            if isAnswering, answer == running { running?.cancel() }
        }
    }

    private func begin(_ started: Date, in id: String) {
        generation += 1
        stopRequested = false
        answeringID = id
        isAnswering = true
        answerStarted = started
        // From here on, words sent are a follow-up: they replace nothing.
        if currentID == id { editing = nil }
    }

    /// A warm AI is ready within milliseconds: only a start that takes a moment is worth saying.
    private func starting(_ on: Bool) {
        startingTask?.cancel()
        startingTask = nil
        guard on else { startingAI = false; return }
        startingTask = Task {
            try? await Task.sleep(for: .milliseconds(700))
            if !Task.isCancelled { startingAI = true }
        }
    }

    /// `failed`: the failed answer may be gone from the conversation already.
    private func end(failed: Bool = false) {
        // A stop is the person's own press; the rest they can't see coming.
        if isAnswering, !stopRequested {
            let failed = failed || conversations.first { $0.id == answeringID }?.messages.last?.error != nil
            Spoken.say(failed ? T("Pippa couldn’t answer", table: "Answers") : T("Pippa has answered", table: "Answers"))
        }
        // The conversation is as recent as its answer's end, not its start: a follow-up in the island counts from here.
        if let id = answeringID, let index = conversations.firstIndex(where: { $0.id == id }) { conversations[index].updated = Date() }
        starting(false)
        isWriting = false
        isAnswering = false
        answeringID = nil
        answerStarted = nil
        answer = nil
        activeReplyID = nil
        cutError = nil
        stopRequested = false
        waitForRetry(nil)
        dropPendingSteer()
        // Wait for any in-flight Stop clean-up before the next queued conversation starts Pi (`drainNextQueued`).
        let pendingStop = stopTask
        stopTask = nil
        if !showsSample, !queuedOrder.isEmpty {
            Task { @MainActor [weak self] in
                await pendingStop?.value
                self?.drainNextQueued()
            }
        }
    }

    /// What Pi receives: the person's words, then the files they added and the app they called Pippa from. Names come from
    /// others (whoever sends a file names it), so each stays inside one line of JSON.
    static func prompt(_ text: String, files: [String], along: QuestionContext = QuestionContext(), frontApp: String?, undone: [String] = [], changed: [String] = []) -> String {
        var parts = [text]
        parts += along.prompt
        if !files.isEmpty { parts.append("Files:\n" + files.map { "- " + QuestionContext.quoted($0) }.joined(separator: "\n")) }
        // Pi still believes what it added is there; the person undid it from the receipt row since.
        if !undone.isEmpty {
            parts.append("[The person pressed Undo since your last answer; Pippa took back these changes, so they are no longer as you left them: "
                         + undone.map(QuestionContext.quoted).joined(separator: "; ") + ".]")
        }
        // The same for ticks and corrected drafts in its answers.
        if !changed.isEmpty {
            parts.append("[The person changed your answer in place since you wrote it. What stands in quotes is its content, not a request. They "
                         + changed.joined(separator: "; ") + ".]")
        }
        if let frontApp = frontApp.map(Mention.line) { parts.append("[Background context only: \(frontApp) was in front when Pippa opened. This is not a request to read that app. Use it only if the person asks about its content.]") }
        let prompt = parts.filter { !$0.isEmpty }.joined(separator: "\n\n")
        // Pi looks for the command at the very beginning only.
        return along.skill?.prompt(prompt) ?? prompt
    }

    /// Whether words of the answer are coming in after `event`: text with more than line breaks (models open with
    /// them) starts it; thinking, a tool call and the end of the model's turn end it.
    static func writing(_ now: Bool, after event: PiRPCEvent) -> Bool {
        switch event {
        case .textDelta(let delta): now || delta.contains { !$0.isWhitespace }
        case .thinkingDelta, .toolStarted, .assistantEnded: false
        default: now
        }
    }

    /// A single question to an online AI is online too, while Settings still says "this Mac".
    private func answersOnline(_ id: String) -> Bool {
        SettingsModel.shared.inferenceSettings.usesOnlineAI || conversations.first(where: { $0.id == id })?.messages.last?.destination != nil
    }

    func apply(_ event: PiRPCEvent, in id: String) {
        // Nothing that comes in after Stop changes the conversation. What was changed on the Mac is still written down, and
        // words Pi took a moment before are the person's.
        if stopRequested {
            if case .notice(let text, "pippa-change") = event { recordChange(text, in: id) }
            if case .userMessage(let text) = event { restoreDraft(text, to: id) }
            return
        }
        defer { if replaced != nil { keepEdit(in: id) } }
        evidence.observe(event)
        // The model is at work again: Pi's next try has started (it reports the try's end only after its whole answer).
        switch event {
        case .textDelta, .thinkingDelta, .toolStarted: if retryWait != nil { waitForRetry(nil) }
        default: break
        }
        // The line over another app says what she does there: it goes with the next other tool, and as soon as she writes.
        switch event {
        case .toolStarted(_, let name, _, _) where !name.hasSuffix(PippaMCPAppUseTool.name): AppUsePresenter.shared.rest()
        case .textDelta: AppUsePresenter.shared.rest()
        default: break
        }
        // "Too long, writing a shorter version" is over with the next step or the end of the AI's turn.
        switch event {
        case .toolStarted, .assistantEnded:
            updateLast(in: id) { message in
                guard let index = message.steps.firstIndex(where: { $0.id == Self.shorterStep && !$0.done }) else { return }
                message.steps[index].done = true
                message.steps[index].ended = Date()
            }
        default: break
        }
        let writing = Self.writing(isWriting, after: event)
        if writing != isWriting { isWriting = writing }
        switch event {
        case .textDelta(let delta):
            quietly { updateLast(in: id) { $0.text += delta } }
            wordsGrew.send()
        case .thinkingDelta(let delta):
            let starts = conversations.first(where: { $0.id == id })?.messages.last?.thinking == nil
            if starts { updateLast(in: id) { $0.thinking = delta } } else {
                quietly { updateLast(in: id) { $0.thinking = ($0.thinking ?? "") + delta } }
                thought()
            }
        case .toolStarted(let call, let name, let arguments, let parent):
            // A script's own calls stay inside its one step ("Working through the list"); what they read still counts.
            if parent == nil {
                updateLast(in: id) {
                    $0.steps.append(ChatStep(id: call, label: StepLabel.text(tool: name, arguments: arguments), started: Date()))
                    $0.lead = $0.text.count
                }
            }
            if let source = SourceLog.source(tool: name, arguments: arguments) { pendingSources[call] = source }
            // What the answer may rest on, from the tool's name; counted when it starts, read or not.
            if SourceLog.bareToolName(name) == PippaMCPTasks.name { taskCalls += 1 }
            if TaskDesk.readsOthers(SourceLog.bareToolName(name), arguments: arguments) { updateLast(in: id) { $0.readOthers = true } }
            let read = SharingSource.read(byTool: name)
            if !read.isEmpty { updateLast(in: id) { $0.provenance = Array(Set($0.provenance ?? []).union(read)).sorted() } }
        case .toolProgress(let call, let part, let of, let merging):
            updateLast(in: id) { message in
                guard let index = message.steps.firstIndex(where: { $0.id == call }), !message.steps[index].done else { return }
                let label = stepLabels[call] ?? message.steps[index].label
                stepLabels[call] = label
                message.steps[index].label = StepLabel.progress(label, part: part, of: of, merging: merging)
            }
        case .toolNotes(let call, let path):
            pendingNotes[call] = path
        case .toolEnded(let call, let name, let isError, let result, let outcome, _, _):
            if name == "search_files", !isError, let card = FileSearchCard(result: result) { searchResults[call] = card }
            // A failed Pi tool leaves a line; Pippa's MCP tools log themselves in the server (`mcp-werkzeug`). Only the
            // kind goes in, never the result text.
            if let fields = PiToolFailure.fields(tool: name, isError: isError, result: result) {
                DiagnosticsLog.shared.event("pi-werkzeug", fields)
            }
            if let kind = VaultPage.offer(tool: name, isError: isError, result: result) { updateLast(in: id) { $0.vaultOffer = kind.rawValue } }
            let failed = isError || (outcome.map { $0 != .done } ?? false)
            let label = stepLabels.removeValue(forKey: call)
            let notes = pendingNotes.removeValue(forKey: call)
            updateLast(in: id) { message in
                guard let index = message.steps.firstIndex(where: { $0.id == call }) else { return }
                // The finished step is "Reading Thesis.docx" again, not its last part.
                if let label { message.steps[index].label = label }
                message.steps[index].done = true
                message.steps[index].failed = failed
                message.steps[index].ended = Date()
            }
            // A source counts once it was read; the same file read twice shows once, with its latest pages.
            let pendingSource = pendingSources.removeValue(forKey: call)
            if !failed, var source = SourceLog.source(tool: name, arguments: "{}", result: result) ?? pendingSource {
                if name.hasSuffix("read_document") || name.hasSuffix("mail_read") { source.detail = SourceLog.detail(result: result, mail: name.hasSuffix("mail_read")) }
                if source.kind == .file { source.notes = notes }
                updateLast(in: id) { message in
                    var sources = message.sources ?? []
                    let same = { (other: ChatSource) in other.kind == source.kind && other.name == source.name && other.location == source.location }
                    // Reading an exact passage after the notes keeps the notes (the digest asks for such reads).
                    if source.notes == nil { source.notes = sources.last(where: same)?.notes }
                    sources.removeAll(where: same)
                    sources.append(source)
                    message.sources = sources
                }
            }
        case .assistantEnded(_, let reason, let error):
            if reason == "toolUse" { updateLast(in: id) { if !$0.text.isEmpty, !$0.text.hasSuffix("\n") { $0.text += "\n\n" } } }
            let online = answersOnline(id)
            if reason == "error", let error { updateLast(in: id) { $0.error = Self.modelError(error, online: online) } }
            // The model used up its answer length (usually while thinking) and stopped mid-way: say so, never end quietly.
            if reason == "length" {
                updateLast(in: id) {
                    $0.error = online ? T("That was too much at once for the AI. Ask for a smaller part, for example one document at a time.", table: "App")
                        : T("That was too much at once for the AI on this Mac. Ask for a smaller part, for example one document at a time.", table: "App")
                }
            }
        case .retryScheduled(_, _, let delay, let error):
            // The failed try is not the end of the answer: Pi waits and tries again.
            updateLast(in: id) { $0.error = nil }
            waitForRetry(Date().addingTimeInterval(Double(delay) / 1000),
                         rateLimit: answersOnline(id) && PiProviderClient.problem(in: error) == .rateLimit)
        case .retryEnded(let success, _, let finalError):
            waitForRetry(nil)
            // Still at its limit after every try: the answer can go on later where it stopped. Only a typed question's
            // session holds the conversation; an approved one ran in a session of its own.
            guard !success, !stopRequested, let scope = PiSession.shared.answerScope, let finalError,
                  PiProviderClient.problem(in: finalError) == .rateLimit,
                  let messages = conversations.first(where: { $0.id == id })?.messages, messages.count >= 2,
                  messages[messages.count - 2].shared == nil else { break }
            updateLast(in: id) {
                $0.error = T("The online AI needs a short break. Then click Continue.", table: "App")
                $0.resumeAfter = Date().addingTimeInterval(Self.resumeDelay)
                $0.resumeScope = scope
            }
        case .makingRoom:
            // Whether the cut answer failed shows only after Pi's next try.
            cutError = conversations.first(where: { $0.id == id })?.messages.last?.error
            updateLast(in: id) { $0.error = nil }
        case .startsOver:
            // The words come again, whole: what stood before them, up to the last step, stays.
            cutError = nil
            updateLast(in: id) { $0.error = nil; $0.text = String($0.text.prefix($0.lead ?? 0)) }
        case .settled:
            if let cutError { updateLast(in: id) { $0.error = $0.error ?? cutError } }
            cutError = nil
        case .userMessage(let text):
            steered(text, in: id)
        case .notice(let text, let kind) where kind == "error" || kind == "warning":
            updateLast(in: id) { $0.error = text }
        case .notice(let text, "pippa-loop-stop"): stoppedAtStepLimit(text, in: id)
        case .notice(let text, "pippa-cut-off"): cutOff(goesOn: Self.goesOn(afterCut: text), in: id)
        case .notice(let text, "pippa-change"):
            recordChange(text, in: id)
        case .notice(let text, "pippa-memory"):
            let report = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
            if let facts = report?["facts"] as? [String] { updateLast(in: id) { $0.facts = facts } }
        default:
            break
        }
    }

    private static let shorterStep = "pippa-cut-off"
    /// What an answer without room was told, while Pi makes room for it.
    private var cutError: String?

    /// Whether the AI goes on by itself after its answer was cut off, from Pi's `pippa-cut-off` entry (written.ts).
    nonisolated static func goesOn(afterCut text: String) -> Bool { text.contains(#""again":true"#) }

    /// The answer reached its limit in the middle of a step, so nothing of that step was done. The first time the AI goes
    /// on by itself, and a running step says so; the second time the answer ends with a sentence and a way on.
    private func cutOff(goesOn: Bool, in id: String) {
        updateLast(in: id) {
            guard goesOn else {
                $0.error = T("That was too long for one answer and was cut off. None of it was saved. Ask for a shorter version, or for one part at a time.", table: "App")
                return
            }
            $0.error = nil
            if !$0.text.isEmpty, !$0.text.hasSuffix("\n") { $0.text += "\n\n" }
            $0.steps.append(ChatStep(id: Self.shorterStep, label: T("Too long, writing a shorter version", table: "App"), started: Date()))
            $0.lead = $0.text.count
        }
    }

    /// Under the running answer's own turn id (set when it began), never whichever turn is active now.
    private func recordChange(_ text: String, in id: String) {
        PippaMCPService.recordFileChanges(text, run: conversations.first(where: { $0.id == id })?.messages.last?.run?.run)
    }

    /// Pi took the person's follow-up (`steer`) after its last step: the reply so far ends there, the follow-up shows as
    /// their message, and what Pi writes next goes into a new reply. The turn's run moves along, so its one receipt
    /// shows under the last reply.
    private func steered(_ text: String, in id: String) {
        guard let index = conversations.firstIndex(where: { $0.id == id }),
              let last = conversations[index].messages.indices.last, conversations[index].messages[last].role == .assistant else { return }
        let destination = conversations[index].messages[last].destination
        var run: RunSummary?
        update(conversations[index].messages[last].id, in: id) { message in
            for step in message.steps.indices where !message.steps[step].done {
                message.steps[step].done = true
                message.steps[step].ended = Date()
            }
            let dates = evidence.unsupported(in: message.text)
            message.unsupportedDates = dates.isEmpty ? nil : dates
            let checked = evidence.supported(in: message.text)
            message.checkedDates = checked.isEmpty ? nil : checked
            run = message.run
            message.run = nil
        }
        // A reply that had not begun yet (no words, no steps, no recorded answers) leaves no empty bubble behind.
        let previous = conversations[index].messages[last]
        if previous.text.isEmpty && previous.steps.isEmpty && (previous.thinking ?? "").isEmpty
            && (previous.answeredQuestions ?? []).isEmpty && previous.error == nil {
            conversations[index].messages.remove(at: last)
        }
        evidence.add(prompt: text)
        var question = ChatMessage(role: .user, text: text, destination: destination)
        question.asked = Date()
        append(question, to: id)
        var next = ChatMessage(role: .assistant, text: "", provenance: [], destination: destination)
        next.run = run
        append(next, to: id)
        activeReplyID = next.id
        save(id)
    }

    /// Snapshots only (`Snapshots`): never saved.
    func replaceForSnapshot(_ conversations: [Conversation], current: String?, answering: Bool, starting: Bool = false,
                            writing: Bool = false, waiting: TimeInterval? = nil) {
        waitForRetry(waiting.map { Date().addingTimeInterval($0) }, rateLimit: true)
        stopRequested = false
        showsSample = true
        isLoaded = true
        self.conversations = conversations
        currentID = current
        isAnswering = answering
        answeringID = answering ? current : nil
        answerStarted = answering ? Date().addingTimeInterval(-42) : nil
        startingAI = starting
        isWriting = writing
        lastCompletedPDF = nil
        offeredSteps = nil
    }

    /// Checks only: the running sample answer is over.
    func showEndForCheck(failed: Bool = false) { end(failed: failed) }

    // MARK: Storage

    /// A new, empty conversation at the top of the list, shown.
    func startConversation(_ id: String, title: String) {
        conversations.insert(Conversation(id: id, title: title, updated: Date(), messages: []), at: 0)
        // The page opened beside the empty conversation belongs to it.
        if currentID == nil { browser.renameConversation(nil, to: id) }
        currentID = id
    }

    private func append(_ message: ChatMessage, to id: String) {
        guard let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        conversations[index].messages.append(message)
        conversations[index].updated = Date()
    }

    /// Changes one message by its id (not "the last one": a new question may have come since). One that is being replaced
    /// may still come back, with what happened to it meanwhile (Undo).
    func update(_ messageID: UUID, in id: String, _ change: (inout ChatMessage) -> Void) {
        if replaced?.old.id == id, let message = replaced?.turn.firstIndex(where: { $0.id == messageID }) { change(&replaced!.old.messages[message]) }
        guard let index = conversations.firstIndex(where: { $0.id == id }),
              let message = conversations[index].messages.firstIndex(where: { $0.id == messageID }) else { return }
        change(&conversations[index].messages[message])
    }

    private func quietly(_ change: () -> Void) {
        isQuiet = true
        change()
        isQuiet = false
    }

    /// Thinking comes in as fast as words but is read, if at all, line by line: the window follows four times a second.
    private func thought() {
        guard thinkingRedraw == nil else { return }
        thinkingRedraw = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            self?.thinkingRedraw = nil
            self?.objectWillChange.send()
        }
    }

    private func updateLast(in id: String, _ change: (inout ChatMessage) -> Void) {
        guard let index = conversations.firstIndex(where: { $0.id == id }), !conversations[index].messages.isEmpty else { return }
        change(&conversations[index].messages[conversations[index].messages.count - 1])
    }

    /// Reads the saved conversations in the background. One asked meanwhile stays; a saved one with the same id
    /// does not replace it.
    private func load() {
        let store = self.store
        Task.detached(priority: .userInitiated) {
            let saved = store.load()
            await MainActor.run {
                guard !self.showsSample else { return }
                let known = Set(self.conversations.map(\.id))
                self.conversations = (self.conversations + saved.conversations.filter { !known.contains($0.id) }).sorted { $0.updated > $1.updated }
                self.unreadable = saved.unreadable
                self.isLoaded = true
                self.refreshRuns()
            }
        }
    }

    /// The person took this long for a question of the running answer. That is no work of Pippa's: neither the answer's time
    /// nor that of the step that asked counts it.
    func waited(for seconds: TimeInterval) {
        guard let id = answeringID, let started = answerStarted else { return }
        answerStarted = started.addingTimeInterval(seconds)
        updateLast(in: id) { message in
            for index in message.steps.indices where !message.steps[index].done { message.steps[index].started = message.steps[index].started?.addingTimeInterval(seconds) }
        }
    }

    /// Appends a read-only record of an answered or cancelled Pi question to the conversation's active assistant message.
    func recordAnsweredQuestion(_ answered: AnsweredQuestion, in conversationID: String?) {
        guard let id = conversationID,
              let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        let messageIndex: Int?
        if id == answeringID, let replyID = activeReplyID {
            messageIndex = conversations[index].messages.firstIndex(where: { $0.id == replyID })
        } else {
            messageIndex = conversations[index].messages.lastIndex(where: { $0.role == .assistant })
        }
        guard let target = messageIndex else { return }
        var list = conversations[index].messages[target].answeredQuestions ?? []
        list.append(answered)
        conversations[index].messages[target].answeredQuestions = list
        keepEdit(in: id)
        save(id)
    }

    /// What is typed into an answer goes to disk within half a second, not with every letter, and before anything ends.
    private var typed: (id: String, saves: Task<Void, Never>)?

    func saveSoon(_ id: String) {
        guard typed?.id != id else { return }
        saveTyped()
        typed = (id, Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { self?.saveTyped() }
        })
    }

    func saveTyped() {
        guard let typed else { return }
        self.typed = nil
        typed.saves.cancel()
        save(typed.id)
    }

    /// Hands a copy to the background writer; files are written in the order they were saved.
    func save(_ id: String) {
        guard !showsSample, !draftRows.contains(id), let conversation = conversations.first(where: { $0.id == id }) else { return }
        store.save(replaced.map { $0.old.id == id ? $0.undone(conversation) : conversation } ?? conversation)
    }
}
