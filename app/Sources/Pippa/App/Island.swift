import AppKit
import Combine
import PippaCore
import PiRPC
import UniformTypeIdentifiers

/// Summary of files currently being dragged toward Pippa Island (derived from pasteboard metadata only, zero file I/O).
struct IslandDragPreview: Equatable {
    enum Kind: Equatable { case pdfReady, mail, files }
    let count: Int
    let kind: Kind
}

/// Pippa Island: a black companion at the notch (or under the menu bar symbol on a display without one). It shows
/// what Pippa is doing, asks Pi's questions, and takes a quick question or dropped files. At rest it is invisible:
/// hidden in the camera housing, or just the menu bar symbol.
@MainActor
final class Island: ObservableObject {
    static let shared = Island()

    /// On unless the person switched it off; the pill's saved choice ("showsPill") still counts.
    @Published var isShown = UserDefaults.standard.object(forKey: "showsPill") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(isShown, forKey: "showsPill")
            apply()
        }
    }
    @Published private(set) var status = IslandStatus.rest
    @Published private(set) var isOpen = false
    /// Pointer is hovering the closed compact wing or resting notch ear (non-activating).
    @Published private(set) var isCompactHovered = false
    /// Incremented on answer completion, PDF completion, and file drop acceptance to pulse Pippa's mark.
    @Published private(set) var pulseToken = 0
    /// Metadata preview of the active file drag while the magnetic drop tray is shown.
    @Published private(set) var dragPreview: IslandDragPreview?
    /// Raised to put the keyboard in the question field.
    @Published private(set) var focusToken = 0
    private(set) var wantsFocus = false
    /// The menu bar symbol: the island hangs under it on a display without a notch.
    weak var statusButton: NSStatusBarButton?

    private(set) var presenter: IslandPresenter?
    /// The menu bar symbol's state. Beside the notch the island carries her live mark, so the symbol stays at rest;
    /// set after every status or placement change, so the two never animate together or both rest while she works.
    @Published private(set) var menuMark = MarkState.ruht
    /// Whether the menu bar symbol shows Scribble while words of the answer come in.
    @Published private(set) var menuWriting = false
    private var watches: [AnyCancellable] = []
    private var screenObserver: NSObjectProtocol?
    /// "Your answer is ready" or "That didn't work", for a few seconds after an answer.
    private var flash: ChatModel.Unseen?
    private var flashClear: Task<Void, Never>?
    /// The finished answer the open island shows: one the person has not seen yet. It goes once the island closes
    /// after showing it or the chat window comes to the front, so the island never keeps an old answer.
    @Published private(set) var freshAnswer: UUID?
    /// "New conversation" pressed in the island: the next question starts fresh although a recent one could go on.
    @Published var startsFresh = false
    /// The earlier conversation picked in the island (its row, or ↑ in the empty field): the next question goes on
    /// with it here, without the chat window, however old it is. For this opening only, like `startsFresh`.
    @Published var continuing: String?
    /// When this opening began: the ten-minute rule of `followUp` counts from here, so what the island showed on
    /// opening does not flip while the person types.
    var openedAt: Date?
    private var answeringID: String?
    /// The island opened by itself for a question and closes again once it is answered.
    private var openedForQuestion = false
    /// True while `openChat()` is closing the island to transition into the chat window (preserves `frontApp`).
    private var openingChat = false
    private var presenting = false
    /// Files are being dragged in another app with the pointer near the top of the island's display: the island opens
    /// as a large drop tray, so nobody has to open it first.
    @Published private(set) var dropMode = false
    private var dragMonitor: Any?
    /// A display came or went: `refresh` asks the displays for the island's place again.
    private var placementStale = false
    private var dragStart = 0
    private var inspectedDragChangeCount = -1
    private var cachedDragPreview: IslandDragPreview?
    private static let promiseDragTypes: [NSPasteboard.PasteboardType] =
        NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
    static let fileDragTypes: [NSPasteboard.PasteboardType] = [.fileURL] + promiseDragTypes
    private static let mailExtensions: Set<String> = ["eml", "emlx", "msg"]
    /// How far below the top of the display a drag counts as heading for the island.
    static let dragReach: CGFloat = 160

    /// At launch: shows the island if it is switched on.
    func start() { apply() }

    /// Snapshots only (`IslandSnapshots`).
    func showForSnapshot(_ status: IslandStatus, dropMode: Bool = false, fresh: UUID? = nil, dragPreview: IslandDragPreview? = nil) {
        self.status = status
        self.dropMode = dropMode
        self.dragPreview = dragPreview
        freshAnswer = fresh
    }

    func setCompactHovered(_ hovered: Bool) {
        let next = hovered && isShown && !isOpen
        if isCompactHovered != next { isCompactHovered = next }
    }

    private func apply() {
        // The menu bar symbol follows the status also while the island is off.
        watch()
        if isShown {
            if presenter == nil { presenter = makePresenter() }
            if !presenting {
                // The island can always show a question, so it is a presenter for as long as it is on.
                Approvals.shared.present("island") { [weak self] in self?.reveal() }
                presenting = true
            }
            refresh()
        } else {
            if presenting {
                Approvals.shared.dismiss("island")
                presenting = false
            }
            presenter?.place(nil, compactWidth: nil)
            isOpen = false
            if isCompactHovered { isCompactHovered = false }
            refresh()
        }
    }

    private func makePresenter() -> IslandPresenter {
        let presenter = IslandPresenter(island: self)
        presenter.sourceRect = { [weak self] in self?.statusButtonFrame ?? .zero }
        presenter.onEscape = { [weak self] in
            // Escape while dictating ends the dictation and keeps the words; the next Escape closes the island.
            if VoiceInputModel.shared.isActive {
                VoiceInputModel.shared.stop()
                return true
            }
            return self?.declineQuestion() ?? false
        }
        presenter.onClosed = { [weak self] in
            // The microphone never stays open behind a closed island.
            if VoiceInputModel.shared.isActive { VoiceInputModel.shared.stop() }
            guard let self else { return }
            isOpen = false
            dropMode = false
            dragPreview = nil
            openedForQuestion = false
            wantsFocus = false
            // "New conversation" counts for this opening only, also when it was closed with Escape or a click outside.
            startsFresh = false
            continuing = nil
            openedAt = nil
            // Seen: the next time the island opens it starts fresh.
            let chat = ChatModel.shared
            if !chat.isAnswering && !chat.isMakingPDF { freshAnswer = nil }
            if !openingChat && chat.draft.isEmpty && chat.attachments.isEmpty { chat.frontApp = nil }
            statusButton?.highlight(false)
        }
        presenter.onIdle = { [weak self] in self?.refresh() }
        return presenter
    }

    private func watch() {
        guard watches.isEmpty else { return }
        let chat = ChatModel.shared
        let changes = Publishers.MergeMany(
            chat.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            SetupModel.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            Approvals.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            DropFeedback.island.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            VoiceInputModel.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            // A calm notice only changes what the open island shows; it never opens the island.
            ProactivityCoordinator.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher())
        // objectWillChange comes before the change: read the models on the next turn of the run loop.
        watches.append(changes.receive(on: RunLoop.main).sink { [weak self] in self?.refresh() })
        // Not deduplicated: `unseen` stays `.answer` until the chat is opened, and every later answer flashes too.
        watches.append(chat.$unseen.sink { [weak self] unseen in self?.showFlash(unseen) })
        // Inline One PDF completion: show the finished card in the island and pulse Pippa's mark.
        // Receive on RunLoop.main so `ChatModel` has finished updating `isMakingPDF` and conversation messages first.
        watches.append(chat.$lastCompletedPDF.dropFirst().removeDuplicates().compactMap { $0 }
            .receive(on: RunLoop.main)
            .sink { [weak self] completed in
                self?.pdfEnded(completed)
            })
        // Setup finished: celebrate quietly on the notch wing (read after `willSet` commits `justBecameReady`).
        watches.append(SetupModel.shared.$justBecameReady.dropFirst().removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] ready in
                guard let self else { return }
                if ready { self.pulseToken &+= 1 }
                self.refresh()
            })
        // An answer that ends while the chat window is not in front stays in the island until it was seen there.
        watches.append(chat.$answeringID.sink { [weak self] id in
            guard let self else { return }
            let ended = answeringID
            answeringID = id
            guard id == nil, let ended else { return }
            DispatchQueue.main.async { self.answerEnded(in: ended) }
        })
        watches.append(Approvals.shared.$questions.map(\.isEmpty).removeDuplicates().sink { [weak self] empty in
            guard let self, empty, openedForQuestion else { return }
            DispatchQueue.main.async { self.close() }
        })
        // Mouse events of other apps need no permission; the drag pasteboard tells a file drag from any other.
        dragMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            let type = event.type
            MainActor.assumeIsolated { self?.followDrag(type) }
        }
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                // A display came or went: start again from rest on whichever display has the island now.
                self?.presenter?.close(animated: false)
                self?.placementStale = true
                self?.refresh()
            }
        }
    }

    /// Runs for every mouse event in every app: the cheap checks come before the drag pasteboard and the displays.
    private func followDrag(_ type: NSEvent.EventType) {
        switch type {
        case .leftMouseDown:
            guard isShown else { return }
            dragStart = NSPasteboard(name: .drag).changeCount
            inspectedDragChangeCount = -1
            cachedDragPreview = nil
        case .leftMouseUp where dropMode:
            // The drop reaches the island after this event: a tray that got nothing closes once it would have.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self, dropMode, NSEvent.pressedMouseButtons & 1 == 0 else { return }
                close()
            }
        case .leftMouseDragged:
            // An island opened by hand already takes drops as it is.
            // Files only (also Mail's promised files): dragged text or a link is not headed for Pippa.
            guard isShown, !isOpen || dropMode, let placement = presenter?.placement else { return }
            let board = NSPasteboard(name: .drag)
            let changeCount = board.changeCount
            guard changeCount != dragStart else { return }
            let preview: IslandDragPreview?
            if inspectedDragChangeCount == changeCount {
                preview = cachedDragPreview
            } else {
                inspectedDragChangeCount = changeCount
                preview = Self.inspectDragPasteboard(board)
                cachedDragPreview = preview
            }
            guard let preview else { return }
            // Horizontal proximity funnel with hysteresis once open, strictly on the display holding the island.
            let point = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { $0.frame.contains(point) }
            let near = screen.map { IslandGeometry.isNearDrag(point: point, placement: placement, screen: $0.frame, alreadyOpen: dropMode) } == true
            if near, !dropMode {
                dragPreview = preview
                dropMode = true
                open(key: false)
            } else if near, dropMode, dragPreview != preview {
                dragPreview = preview
            } else if !near, dropMode {
                close()
            }
        default:
            break
        }
    }

    /// Inspects the active drag pasteboard using metadata and URL extensions only (zero file I/O).
    private static func inspectDragPasteboard(_ board: NSPasteboard) -> IslandDragPreview? {
        guard board.availableType(from: Self.fileDragTypes) != nil else { return nil }
        var hasMailType = board.types?.contains { $0.rawValue.localizedCaseInsensitiveContains("com.apple.mail") } == true
        let urls = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        if !urls.isEmpty {
            let extensions = urls.map { $0.pathExtension.lowercased() }
            if hasMailType || extensions.allSatisfy({ mailExtensions.contains($0) }) {
                return IslandDragPreview(count: urls.count, kind: .mail)
            }
            let allPDFReady = extensions.allSatisfy { ext in
                guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else { return false }
                return type.conforms(to: .image) || type.conforms(to: .pdf)
            }
            if allPDFReady {
                return IslandDragPreview(count: urls.count, kind: .pdfReady)
            }
            return IslandDragPreview(count: urls.count, kind: .files)
        }
        let items = board.pasteboardItems ?? []
        var promiseCount = 0
        for item in items {
            if let promised = item.string(forType: NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-content-type")) {
                promiseCount += 1
                if promised.localizedCaseInsensitiveContains("mail") || promised.localizedCaseInsensitiveContains("email") {
                    hasMailType = true
                }
            } else if item.availableType(from: Self.promiseDragTypes) != nil {
                promiseCount += 1
                if item.types.contains(where: { $0.rawValue.localizedCaseInsensitiveContains("mail") || $0.rawValue.localizedCaseInsensitiveContains("email") }) {
                    hasMailType = true
                }
            }
        }
        return IslandDragPreview(count: max(1, promiseCount), kind: hasMailType ? .mail : .files)
    }

    private func answerEnded(in conversation: String) {
        let message = ChatModel.shared.conversations.first { $0.id == conversation }?.messages.last { $0.role == .assistant }
        guard let message, isOpen || !ChatWindow.shared.isKey else { return }
        freshAnswer = message.id
        if message.error == nil, message.stopped != true { pulseToken &+= 1 }
    }

    private func pdfEnded(_ completed: ChatModel.CompletedPDF) {
        let message = ChatModel.shared.conversations
            .first { $0.id == completed.conversationID }?
            .messages.last { $0.id == completed.messageID && $0.role == .assistant }
        guard message != nil, isOpen || !ChatWindow.shared.isKey else { return }
        freshAnswer = completed.messageID
        showFlash(completed.failed ? .failed : .answer)
        if !completed.failed { pulseToken &+= 1 }
        refresh()
    }

    private func showFlash(_ unseen: ChatModel.Unseen?) {
        flashClear?.cancel()
        // The chat window came to the front: the answer was seen there.
        if unseen == nil, ChatWindow.shared.isKey { freshAnswer = nil }
        flash = unseen
        guard unseen != nil else { return }
        flashClear = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, let self else { return }
            // The unread dot on the menu bar symbol and the Dock badge stay until the chat is opened.
            flash = nil
            refresh()
        }
    }

    func refresh() {
        defer { updateMenuMark() }
        let status = IslandStatus.current(chat: .shared, setup: .shared, questions: Approvals.shared.questions.count,
                                          flash: flash, targeted: DropFeedback.island.targeted)
        if status != self.status { self.status = status }
        guard isShown, let presenter else { return }
        presenter.setStatusTone(status.tone)
        presenter.view.compact.setAccessibilityValue(status.label)
        // Refreshes come with every token and keystroke: the displays are asked again only when the island has no place
        // yet, a display changed, or it hangs under the menu bar symbol (which moves when other symbols come or go).
        let mayMove = presenter.placement.map { !$0.isNotch } ?? true
        if !isOpen, presenter.isIdle, placementStale || mayMove {
            placementStale = false
            if let placement = placement(), placement != presenter.placement {
                // Placing sets the wing to its width already.
                presenter.place(placement, compactWidth: compactWidth(status, placement))
                return
            }
        }
        guard let placement = presenter.placement else { return }
        presenter.setCompact(width: compactWidth(status, placement))
    }

    private func compactWidth(_ status: IslandStatus, _ placement: IslandPlacement) -> CGFloat? {
        guard status.showsCompact else { return nil }
        return placement.isNotch ? status.wingWidth : status.capsuleWidth
    }

    // MARK: Where

    private var statusButtonFrame: NSRect? {
        guard let button = statusButton, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    /// At the notch when a display has one; under the menu bar symbol otherwise, or when the symbol was clicked on
    /// another display than the notched one.
    private func placement(fromStatusItem: Bool = false) -> IslandPlacement? {
        let screens = NSScreen.screens
        let notch = screens.lazy.compactMap { screen -> IslandPlacement? in
            IslandGeometry.housing(screen: screen.frame, leftArea: screen.auxiliaryTopLeftArea,
                                   rightArea: screen.auxiliaryTopRightArea, topInset: screen.safeAreaInsets.top)
                .map { .notch(housing: $0, screen: screen.frame) }
        }.first
        if let anchor = statusButtonFrame, let screen = statusButton?.window?.screen {
            var onNotchScreen = false
            if case .notch(_, let frame) = notch { onNotchScreen = frame == screen.frame }
            if notch == nil || (fromStatusItem && !onNotchScreen) { return .menuBar(anchor: anchor, visible: screen.visibleFrame) }
        }
        if let notch { return notch }
        guard let screen = NSScreen.main ?? screens.first else { return nil }
        // No menu bar symbol (checks): where it usually is, near the right end of the menu bar.
        let visible = screen.visibleFrame
        return .menuBar(anchor: CGRect(x: visible.maxX - 160, y: visible.maxY, width: 30, height: screen.frame.maxY - visible.maxY),
                        visible: visible)
    }

    // MARK: Actions

    /// The menu bar symbol, or a click on the island.
    func toggle(fromStatusItem: Bool = false) {
        if isOpen {
            close()
        } else {
            AppActions.noteFrontApp(NSWorkspace.shared.frontmostApplication)
            open(key: true, fromStatusItem: fromStatusItem)
        }
    }

    /// The shortcut: open with the keyboard in the question field. The app in front goes with the next question.
    func ask(front: NSRunningApplication? = NSWorkspace.shared.frontmostApplication) {
        if isOpen, presenter?.panel.isKeyWindow == true { close(); return }
        AppActions.noteFrontApp(front)
        open(key: true, focus: true)
    }

    /// A new question from Pi: the island opens by itself, without taking the keyboard from the app in front.
    func reveal() {
        // Open as a drop tray: the question takes its place, and the drag no longer closes it.
        if dropMode {
            dropMode = false
            dragPreview = nil
            openedForQuestion = true
            return
        }
        guard isShown, !isOpen else { return }
        openedForQuestion = true
        open(key: false)
    }

    func compactClicked() {
        // Right after an answer or PDF, expand the island in place so the person can read or drag it right here.
        if !isOpen, status.tone == .done || status.tone == .failed {
            if freshAnswer != nil {
                open(key: true, focus: true)
            } else {
                openChat()
            }
            return
        }
        toggle()
    }

    private func open(key: Bool, focus: Bool = false, fromStatusItem: Bool = false) {
        guard isShown, let presenter else { return }
        isCompactHovered = false
        if !isOpen, let placement = placement(fromStatusItem: fromStatusItem), placement != presenter.placement {
            presenter.place(placement, compactWidth: compactWidth(status, placement))
        }
        updateMenuMark()
        guard presenter.placement != nil else { return }
        if !isOpen { openedAt = Date() }
        isOpen = true
        wantsFocus = focus
        presenter.open(key: key)
        if focus { focusToken += 1 }
        if case .menuBar = presenter.placement {
            // After the button's own mouse-up handling, which resets its highlight.
            DispatchQueue.main.async { [weak self] in self?.statusButton?.highlight(self?.isOpen == true) }
        }
    }

    func close() { presenter?.close() }

    private func updateMenuMark() {
        let notchCarriesMark = isShown && presenter?.placement?.isNotch == true
        let state = notchCarriesMark ? MarkState.ruht : status.markState
        let writing = !notchCarriesMark && status.writing
        if state != menuMark { menuMark = state }
        if writing != menuWriting { menuWriting = writing }
    }

    /// The panel's content is on screen: a focus asked for while it was still hidden takes effect now.
    func panelShown() {
        if wantsFocus { focusToken += 1 }
    }

    /// "Open Pippa" (⌘↩), "Set up my AI", or a click on "Your answer is ready".
    func openChat() {
        openingChat = true
        defer { openingChat = false }
        close()
        ProactivityCoordinator.shared.dismissDesk()
        ChatWindow.shared.show()
    }

    func openChat(in conversationID: String?) {
        guard let conversationID, ChatModel.shared.conversations.contains(where: { $0.id == conversationID }) else {
            openChat()
            return
        }
        openConversation(conversationID)
    }

    /// The earlier conversation under the empty field: the chat opens on it.
    func openConversation(_ id: String) {
        ChatModel.shared.select(id, carryingIslandDraft: true)
        openChat()
    }

    /// Files dropped on the island go with the next quick question.
    func attach(_ urls: [URL]) {
        dropMode = false
        dragPreview = nil
        let chat = ChatModel.shared
        let added = MailDropIdentity.attachments(urls, excluding: chat.attachments)
        chat.attachments += added
        if !added.isEmpty { pulseToken &+= 1 }
        open(key: true, focus: true)
    }

    /// Combines attached photos or PDFs into one verified PDF right inside Pippa Island (no AI required).
    func makePDF() {
        let chat = ChatModel.shared
        guard chat.canMakePDF, !chat.isMakingPDF else { return }
        if VoiceInputModel.shared.isActive { VoiceInputModel.shared.stopForImmediateAction() }
        freshAnswer = nil
        chat.makePDF()
        if let id = chat.pdfConversationID { continuing = id }
    }

    /// Sends a one-tap pill prompt from the island without losing attached files or front-app context.
    func sendQuickPrompt(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, SetupModel.shared.canAnswer else { return }
        let chat = ChatModel.shared
        guard !chat.isAnswering else { return }
        chat.draft = trimmed
        send()
    }

    /// Attaches a freshly prepared PDF to the field so the person can ask about it right in the island.
    func askAboutFile(_ url: URL) {
        let chat = ChatModel.shared
        if !chat.attachments.contains(url) { chat.attachments.append(url) }
        freshAnswer = nil
        wantsFocus = true
        focusToken += 1
    }

    /// Opens a file picker without collapsing Pippa Island, then attaches any chosen files and restores focus.
    func pickFiles() {
        guard presenter?.suspendOutsideClose != true else { return }
        presenter?.suspendOutsideClose = true
        defer { presenter?.suspendOutsideClose = false }
        let openPanel = NSOpenPanel()
        openPanel.allowsMultipleSelection = true
        openPanel.canChooseDirectories = true
        openPanel.canChooseFiles = true
        NSApp.activate()
        let response = openPanel.runModal()
        if response == .OK, !openPanel.urls.isEmpty {
            attach(openPanel.urls)
        } else if isOpen {
            open(key: true, focus: true)
        }
    }

    /// The earlier conversation under the empty field: the next question goes on with it in the island. ⌘N starts a
    /// new one again, "Open Pippa" shows it in the chat.
    func continueConversation(_ id: String) {
        startsFresh = false
        continuing = id
        ChatModel.shared.select(id, carryingIslandDraft: true)
        wantsFocus = true
        focusToken += 1
    }

    /// How long after its last message a conversation is still followed up on its own.
    static let followUpWindow: TimeInterval = 600

    /// What a question in the island goes on with; `nil` starts a new conversation. In this order, first match wins:
    /// 1. "New conversation" (pencil, ⌘N) in this opening: new.
    /// 2. Picked in this opening (its row, ↑) or asked here already: that one; deleted meanwhile: new, never another.
    /// 3. The island shows a fresh answer: its conversation.
    /// 4. The latest conversation's last message is at most ten minutes older than this opening: that one.
    /// 5. Otherwise: new.
    /// The island always shows the outcome: an answer or a lit row with "Follow up…" for 2–4, the plain field for 1 and 5.
    var followUp: Conversation? {
        guard !startsFresh else { return nil }
        let chat = ChatModel.shared
        let started = chat.conversations.filter { !$0.messages.isEmpty }
        if let continuing { return started.first { $0.id == continuing } }
        guard let latest = started.max(by: { $0.updated < $1.updated }) else { return nil }
        let showing = freshAnswer.map { id in latest.messages.contains { $0.id == id } } ?? false
        return showing || latest.updated > (openedAt ?? Date()).addingTimeInterval(-Self.followUpWindow) ? latest : nil
    }

    /// Return in the question field: the question and any dropped files, going on with `followUp` or in a new
    /// conversation.
    func send() {
        let chat = ChatModel.shared
        // The microphone closes before the words go anywhere; what is in the field stays as it is.
        if VoiceInputModel.shared.isActive { VoiceInputModel.shared.stopForImmediateAction() }
        let text = chat.draft, files = chat.attachments
        // While she answers here, typed words go into that answer: Pi reads them after its current step.
        if chat.isAnswering {
            if chat.canSteerHere, files.isEmpty, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               chat.currentID == nil || chat.answeringID == chat.currentID {
                chat.steer()
            }
            return
        }
        // Like the composer: until the AI can answer, the question stays in the field (the island shows the setup above it).
        guard SetupModel.shared.canAnswer,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty else { return }
        if chat.hasReviewHere, followUp?.id != chat.currentID {
            openChat(in: chat.currentID)
            return
        }
        // The app in front when the island opened goes with this question, into whichever conversation it lands in.
        let front = chat.frontApp
        if let followUp { chat.select(followUp.id) } else { chat.newConversation() }
        startsFresh = false
        chat.draft = text
        chat.attachments = files
        chat.frontApp = front
        chat.send()
        // The next question in this opening goes on with this one, however the clock or the answer turns out.
        continuing = chat.currentID
    }

    /// Escape on a question: "Don't Allow", or no answer.
    private func declineQuestion() -> Bool {
        guard let question = Approvals.shared.questions.first else { return false }
        Approvals.shared.answer(question.id, question.request.method == "confirm" ? .confirmed(false) : .cancelled)
        return true
    }
}
