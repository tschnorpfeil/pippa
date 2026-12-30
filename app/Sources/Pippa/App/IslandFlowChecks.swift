import AppKit
import PiRPC
import PippaCore

/// `Pippa --check-approvals`: selected text from the shortcut to Replace and Undo through the island's own models, with an
/// invented app; and what the closed island says, in both languages. Without a window, the person's apps or an AI.
@MainActor
enum IslandFlowChecks {
    /// An invented text field.
    final class Field: SelectionAccess, @unchecked Sendable {
        private let lock = NSLock()
        private var content: NSString, range: NSRange
        /// How often the app was asked for its field, and for its text.
        private(set) var reads = 0, contentReads = 0
        var allowed = true, takes = true
        /// The field that has the keyboard; and an app that writes something else than it was given.
        var front = SelectionHandle("field"), garbles = false
        var running = true, team: String? = "TEAM1"
        /// Another window has the keyboard, the island's for example: then an app may name no field at all.
        var keyboardIsAway: @Sendable () -> Bool = { false }
        /// Holds the answer back until the check lets it go.
        let slow: DispatchSemaphore?
        init(_ content: String, selecting part: String, slow: DispatchSemaphore? = nil) {
            self.content = content as NSString; range = (content as NSString).range(of: part); self.slow = slow
        }
        var text: String { lock.withLock { content as String } }
        func select(_ part: String) { lock.withLock { range = content.range(of: part) } }
        var isAllowed: Bool { allowed }
        var isSecureInput: Bool { false }
        func isRunning(_ app: FrontApp) -> Bool { running }
        func signer(_ app: FrontApp) -> String? { team }
        func declares(_ app: FrontApp) -> SelectionRules.Block? { nil }
        func focused(in app: FrontApp) -> SelectionHandle? { lock.withLock { reads += 1 }; return keyboardIsAway() ? nil : front }
        func length(of element: SelectionHandle) -> Int? { lock.withLock { content.length } }
        func field(_ element: SelectionHandle) -> SelectionField? { SelectionField(role: "AXTextArea") }
        func selectedRange(in element: SelectionHandle) -> NSRange? { lock.withLock { range } }
        func selectedText(in element: SelectionHandle) -> String? {
            slow?.wait()
            return lock.withLock { contentReads += 1; return content.substring(with: range) }
        }
        func text(in range: NSRange, of element: SelectionHandle) -> String? { lock.withLock { NSMaxRange(range) <= content.length ? content.substring(with: range) : nil } }
        func isFormatted(_ range: NSRange, of element: SelectionHandle) -> Bool { false }
        func takesText(_ element: SelectionHandle) -> Bool { takes }
        func select(_ range: NSRange, in element: SelectionHandle) -> Bool { lock.withLock { self.range = range }; return true }
        func insert(_ text: String, into element: SelectionHandle) -> Bool {
            let text = garbles ? String(text.reversed()) : text
            lock.withLock {
                content = content.replacingCharacters(in: range, with: text) as NSString
                range = NSRange(location: range.location + text.utf16.count, length: 0)
            }
            return true
        }
        func pause() {}
    }

    static func run() async -> Int32 {
        var failures = 0
        func check(_ ok: Bool, _ name: String) {
            print("\(ok ? "PASS" : "FAIL") \(name)")
            if !ok { failures += 1 }
        }
        await selection(check)
        await outcomes(check)
        await unknownApps(check)
        files(check)
        await online(check)
        words(check)
        return failures == 0 ? 0 : 1
    }

    // MARK: From the shortcut to Undo

    private static let sentence = "Leider verschiebt sich die Lieferung um ungefähr zwei Wochen nach hinten."
    private static let page = "Guten Tag,\n\(sentence)\nViele Grüße"
    private static let short = "Die Lieferung kommt zwei Wochen später."
    private static let editor = FrontApp(name: "TextEdit", bundleID: "com.apple.TextEdit", pid: 4711)
    private static let stranger = FrontApp(name: "Example App", bundleID: "org.example.app", pid: 4711)

    /// Long enough for a write that should not happen.
    private static func aMoment() async { try? await Task.sleep(for: .milliseconds(250)) }

    private static func until(_ done: () -> Bool) async {
        for _ in 0..<200 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    private static func selection(_ check: (Bool, String) -> Void) async {
        let settings = SettingsModel.shared, chat = ChatModel.shared, model = IslandSelection.shared
        let saved = (settings.inferenceSettings, settings.activeDestination, model.access, model.front)
        settings.showForSnapshot(InferenceSettings())
        SetupModel.shared.showForSnapshot(.ready(adoptedFrom: nil))
        var started: [(id: String, text: String, outgoing: PiSession.Outgoing)] = []
        chat.startForCheck = { started.append(($0, $1, $2)) }
        defer {
            settings.showForSnapshot(saved.0, destination: saved.1)
            (model.access, model.front) = (saved.2, saved.3)
            model.show(.nothing)
            chat.startForCheck = nil
            chat.showSample([], current: nil, answering: false)
        }
        var front: pid_t = editor.pid
        model.front = { front }

        /// The shortcut on the selected sentence, one of the buttons, and the AI's answer.
        func ask(_ field: Field, _ task: SelectionTask, answer: String?) async -> ChatMessage? {
            chat.showSample([], current: nil, answering: false)
            chat.composer = ShareComposer()
            started = []
            model.show(.nothing)
            model.access = field
            model.begin(editor)
            await until { model.offered != nil }
            model.run(task)
            guard let answer, let id = started.first?.id else { return nil }
            let reply = ChatMessage(role: .assistant, text: answer)
            chat.showSample([Conversation(id: id, title: "", updated: Date(), messages: [ChatMessage(role: .user, text: started[0].text), reply])], current: id, answering: false)
            return reply
        }

        let field = Field(page, selecting: sentence)
        chat.showSample([], current: nil, answering: false)
        chat.composer = ShareComposer()
        chat.frontApp = "Mail"
        model.access = field
        model.begin(editor)
        await until { model.offered != nil }
        check(model.offered?.text == sentence && model.appName == editor.name && started.isEmpty, "⌥Space offers the selected text, and nothing goes to an AI yet")
        chat.draft = "und freundlicher"
        var habits: [String] = [], own: [String] = []
        let told = (chat.onSend, chat.onOwnWords)
        (chat.onSend, chat.onOwnWords) = ({ text, _, _, _ in habits.append(text) }, { own.append($0) })
        model.run(.shorten)
        (chat.onSend, chat.onOwnWords) = told
        check(habits.isEmpty && own.count == 1 && own.first?.hasPrefix(IslandSelection.words(.shorten)) == true, "a button for a selection asks in Pippa's words, which count as no habit")
        let sent = started.first.map { if case .local(let prompt) = $0.outgoing { prompt } else { "" } } ?? ""
        check(started.count == 1 && sent.hasPrefix(IslandSelection.words(.shorten) + "\n\nund freundlicher") && sent.contains(">>>\n" + sentence + "\n<<<end")
              && sent.contains(editor.name) && !sent.contains("Guten Tag") && started.first?.text.contains(sentence) == false && chat.composer.isEmpty && model.reading == .nothing,
              "Shorten sends the person's words and only the selection, marked as data, and empties the field")
        check(IslandSelectionResult.showsDraft("```draft\nDear Ms Kim,\n```\nKind regards") && !IslandSelectionResult.showsDraft("Dear Ms Kim,"), "beside a draft with its own blue button, Copy is not blue as well")

        let written = "Gern, hier ist sie:\n\n```draft\n\(short)\n```\n"
        if let reply = await ask(field, .shorten, answer: written), let id = started.first?.id, let text = model.text(in: reply, of: id) {
            check(text == short, "the island offers only the finished text, without the AI's words around it")
            model.replace(with: text)
            await aMoment()
            check(model.note == nil && !model.isBusy && field.text == page, "a new text whose end was not in view replaces nothing")
            model.wasSeen(text)
            front = 1
            model.replace(with: text)
            await aMoment()
            check(model.note == .problem(.changed) && field.text == page, "with another app in front Replace changes nothing and says so")
            front = editor.pid
            field.select("Guten Tag")
            model.replace(with: text)
            await until { !model.isBusy }
            check(model.note == .problem(.changed) && field.text == page && model.job != nil, "with another selection Replace changes nothing and the new text stays to copy")
            field.select(sentence)
            model.replace(with: text)
            model.replace(with: text)
            await until { !model.isBusy }
            let placed: Bool = if case .placed = model.note { true } else { false }
            check(placed && field.text == page.replacingOccurrences(of: sentence, with: short) && model.job == nil, "Replace changes exactly the selection, once")
            check(chat.conversations.first?.messages.last?.text == written, "the answer in the conversation stays as the AI wrote it")
            model.end()
            check(model.note != nil, "Undo is still there when the island opens again")
            model.undo()
            await until { !model.isBusy }
            check(model.note == .undone(app: editor.name) && field.text == page, "Undo puts the old text back")
        } else {
            check(false, "a finished text is offered for Replace")
        }

        // Each with a field of its own: what one of them writes must not hide the next.
        var untouched = Field(page, selecting: sentence)
        if let reply = await ask(untouched, .explain, answer: "Die Lieferung dauert länger."), let id = started.first?.id {
            check(model.text(in: reply, of: id) == nil, "an explanation is never offered for Replace")
            model.wasSeen("x")
            model.replace(with: "x")
            await aMoment()
            check(untouched.text == page && model.note == nil, "nor written if something asks for it")
        } else { check(false, "Explain gets an answer") }
        untouched = Field(page, selecting: sentence)
        if let reply = await ask(untouched, .reply, answer: "```draft\nDanke für die Nachricht.\n```"), let id = started.first?.id {
            let text = model.text(in: reply, of: id)
            model.wasSeen(text ?? "x")
            model.replace(with: text ?? "x")
            await aMoment()
            check(text == "Danke für die Nachricht." && untouched.text == page && model.note == nil, "a reply can be copied and is never written over the text it answers")
        } else { check(false, "Reply gets an answer") }
        untouched = Field(page, selecting: sentence)
        if var reply = await ask(untouched, .shorten, answer: written), let id = started.first?.id {
            reply.stopped = true
            let stopped = model.text(in: reply, of: id)
            reply.stopped = nil; reply.error = "x"
            check(stopped == nil && model.text(in: reply, of: id) == nil, "a stopped or failed answer offers no text")
        } else { check(false, "Shorten gets an answer") }
        if let reply = await ask(untouched, .shorten, answer: written), let id = started.first?.id {
            model.begin(editor)
            await until { Island.shared.freshAnswer == reply.id || model.offered != nil }
            // The island is closed in this check: `showAnswer` leaves it alone, and the text is not offered as new either.
            check(model.offered == nil && model.isAbout(id), "⌥Space on the same selection goes back to its answer instead of starting over")
        } else { check(false, "Shorten gets an answer a second time") }

        // Try Again asks about the same text.
        let quote = SelectedQuote(SelectedText(app: editor, element: SelectionHandle("field"), text: sentence, range: nil, placing: .notAllowed), task: .shorten)
        var question = ChatMessage(role: .user, text: IslandSelection.words(.shorten)), failed = ChatMessage(role: .assistant, text: "")
        question.selection = quote
        failed.error = "x"
        let kept = (try? JSONEncoder().encode(question)).flatMap { try? JSONDecoder().decode(ChatMessage.self, from: $0) }
        started = []
        chat.showSample([Conversation(id: "retry", title: "", updated: Date(), messages: [question, failed])], current: "retry", answering: false)
        chat.retry(in: "retry")
        let again = started.first.map { if case .local(let prompt) = $0.outgoing { prompt } else { "" } } ?? ""
        check(started.first?.id == "retry" && again.contains(sentence) && again.contains("data to work on") && kept?.selection == quote,
              "Try Again sends the selected text again, still marked as data")

        // Late, refused, gone.
        let gate = DispatchSemaphore(value: 0)
        let slow = Field(page, selecting: sentence, slow: gate)
        model.show(.nothing)
        model.access = slow
        model.begin(editor)
        model.end()
        gate.signal()
        try? await Task.sleep(for: .milliseconds(150))
        check(model.reading == .nothing, "an app that answers after the island closed puts nothing into the next opening")
        for (id, name) in [("com.apple.Terminal", "Terminal"), ("com.1password.1password", "1Password"), ("com.apple.ScreenSharing", "Screen Sharing")] {
            let closed = Field(page, selecting: sentence)
            model.access = closed
            model.begin(FrontApp(name: name, bundleID: id, pid: 7))
            let refused: Bool = if case .refused = model.reading { true } else { false }
            check(refused && closed.reads == 0, "\(name) is not even asked which field has the keyboard")
        }
        let locked = Field(page, selecting: sentence)
        locked.allowed = false
        model.access = locked
        model.begin(editor)
        check(model.reading == .needsAccess && locked.reads == 0, "without the permission nothing is asked, and the island only offers it")
    }

    // MARK: When it does not go as it should

    private static func outcomes(_ check: (Bool, String) -> Void) async {
        let model = IslandSelection.shared, saved = (model.access, model.front)
        model.front = { editor.pid }
        defer { (model.access, model.front) = saved; model.show(.nothing) }
        func replaced(_ field: Field) async {
            model.access = field
            let text = SelectedText(app: editor, element: SelectionHandle("field"), text: sentence, range: (page as NSString).range(of: sentence), placing: .possible(formatted: false))
            model.show(.nothing, job: .init(selection: text, task: .shorten, conversation: "x"))
            model.wasSeen(short)
            model.replace(with: short)
            await until { !model.isBusy }
        }
        let garbling = Field(page, selecting: sentence)
        garbling.garbles = true
        await replaced(garbling)
        let unclear = model.note
        model.end()
        check(unclear == .problem(.unclear(app: editor.name, old: sentence)) && model.note == unclear, "when Pippa can't tell what Replace did, the old text is there to copy, also after the island closed")

        let field = Field(page, selecting: sentence)
        await replaced(field)
        let new = field.text
        field.front = SelectionHandle("another window")
        model.undo()
        await until { !model.isBusy }
        let waits: Bool = if case .problem(.undoElsewhere) = model.note { model.undoable != nil } else { false }
        check(waits && field.text == new, "Undo in another window than the text's changes nothing and stays")
        model.front = { 1 }
        field.front = SelectionHandle("field")
        model.undo()
        await aMoment()
        check(field.text == new && model.undoable != nil, "with another app in front Undo changes nothing and stays")
        model.front = { editor.pid }
        field.garbles = true
        model.undo()
        await until { !model.isBusy }
        check(model.note == .problem(.undoUnclear(app: editor.name, old: sentence)), "when Pippa can't tell what Undo did, the old text is there to copy")

        // A second try would only cover up what the first one may have done.
        let twice = Field(page, selecting: sentence)
        twice.garbles = true
        await replaced(twice)
        let (once, said) = (twice.text, model.note)
        twice.garbles = false
        model.replace(with: short)
        await aMoment()
        check(said == .problem(.unclear(app: editor.name, old: sentence)) && model.note == said && twice.text == once, "after an outcome Pippa can't tell, Replace does nothing more and the old text stays")

        let closed = Field(page, selecting: sentence)
        await replaced(closed)
        closed.running = false
        model.front = { 1 }
        model.undo()
        await until { !model.isBusy }
        check(model.note == .problem(.undoGone(app: editor.name, old: sentence)), "after the app was started anew, Undo offers the old text to copy")
        model.front = { editor.pid }
        for (name, note) in [("the old text", model.note), ("Undo", .placed(PlacedText(app: editor, element: SelectionHandle("field"), place: NSRange(), text: short, before: sentence)))] {
            let job = IslandSelection.Job(selection: SelectedText(app: editor, element: SelectionHandle("field"), text: sentence, range: nil, placing: .notAllowed), task: .shorten, conversation: "x")
            model.show(.nothing, job: job, note: note)
            for id in ["another", "x"] where !ChatModel.shared.conversations.contains(where: { $0.id == id }) {
                ChatModel.shared.conversations.append(Conversation(id: id, title: "", updated: Date(), messages: []))
            }
            ChatModel.shared.delete("another")
            let kept = model.note != nil && model.job != nil
            ChatModel.shared.delete("x")
            check(kept && model.note == nil && model.job == nil, "deleting the conversation deletes \(name) with it")
        }

        field.garbles = false
        let later = Field(page, selecting: sentence)
        await replaced(later)
        later.select("Die Lieferung")
        _ = later.insert("Eine Lieferung", into: SelectionHandle("field"))
        model.undo()
        await until { !model.isBusy }
        check(model.note == .problem(.undoChanged(app: editor.name, old: sentence)), "when the text was changed since, the old one is there to copy")
    }

    // MARK: Apps Pippa doesn't know

    private static func unknownApps(_ check: (Bool, String) -> Void) async {
        let model = IslandSelection.shared, saved = (model.access, model.store)
        guard let store = CheckHome.defaults("selection-apps") else { return check(false, "a store for the answers") }
        model.store = store
        defer {
            (model.access, model.store) = saved
            model.show(.nothing)
        }
        let field = Field(page, selecting: sentence)
        func press(_ app: FrontApp) async -> SelectionDesk.Reading {
            model.access = field
            model.show(.nothing)
            model.begin(app)
            await aMoment()
            return model.reading
        }
        let first = await press(stranger), signed = SelectionDesk.SignedApp(bundleID: stranger.bundleID, team: "TEAM1")
        check(first == .asks(team: "TEAM1") && field.contentReads == 0, "in an app Pippa doesn't know she asks first and reads nothing")
        model.mayRead(true)
        await until { model.offered != nil }
        check(model.offered?.text == sentence, "after the yes the selection it was asked about is there")
        let again = await press(stranger)
        check({ if case .text = again { true } else { false } }(), "she asks once: the next time the text is there at once")
        // As after a new start.
        model.store = store
        check(model.apps == [.init(bundleID: stranger.bundleID, team: "TEAM1", name: stranger.name, reads: true)], "the answer is remembered, for Settings too")
        model.setReads(false, in: signed, name: stranger.name)
        let reads = field.contentReads, refused = await press(stranger)
        check(refused == .nothing && field.contentReads == reads, "switched off in Settings, she reads nothing there and does not ask again")
        model.setReads(true, in: .init(bundleID: "com.apple.Terminal", team: "TEAM1"), name: "Terminal")
        let terminal = await press(FrontApp(name: "Terminal", bundleID: "com.apple.Terminal", pid: 4711))
        check(terminal == .refused(.commands), "a yes never opens a terminal")
        model.setReads(true, in: signed, name: stranger.name)
        field.team = "TEAM2"
        let other = await press(stranger)
        check(other == .asks(team: "TEAM2"), "an app of the same name by somebody else is asked about anew")
        field.team = nil
        let known = model.apps, unsigned = await press(stranger)
        model.mayRead(true)
        await until { model.offered != nil }
        let offered = model.offered?.text, next = await press(stranger)
        check(unsigned == .asks(team: nil) && offered == sentence && next == .asks(team: nil) && model.apps == known, "an app nobody signed is asked about each time, and nothing is remembered")
        field.select("")
        let nothing = await press(FrontApp(name: "Other", bundleID: "org.example.other", pid: 4711))
        check(nothing == .nothing, "with nothing selected she does not ask")
    }

    // MARK: A finished file

    private static func files(_ check: (Bool, String) -> Void) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("pippa-check-\(getpid()).pdf"), activities = IslandActivities.shared
        try? Data("sample".utf8).write(to: file)
        defer { activities.show(); try? FileManager.default.removeItem(at: file) }
        let cards: [ResultCard] = [.savedDocument(SavedDocumentCard(run: UUID(), path: file.path, folder: "Documents", bytes: 6, pages: 1)),
                                   .preparedFiles(PreparedFilesCard(jobID: UUID(), files: [file], pageCount: 1, totalBytes: 6, sizeLimitBytes: nil, withinLimit: nil, note: ""))]
        activities.show(file: .init(url: file, finished: Date()))
        func offered() -> (closed: Bool, open: Int) {
            (IslandStatus.facts(chat: .shared, setup: .shared, questions: 0, flash: nil, targeted: false, activities: activities).file != nil, cards.flatMap(\.finishedFiles).count)
        }
        let before = offered()
        try? FileManager.default.removeItem(at: file)
        check(before == (true, 2) && offered() == (false, 0), "a file that was deleted is no longer offered, closed or open")
    }

    // MARK: An online AI without Mac access

    private static func online(_ check: (Bool, String) -> Void) async {
        let settings = SettingsModel.shared, chat = ChatModel.shared
        let saved = (settings.inferenceSettings, settings.activeDestination)
        let destination = ShareDestination(PiModelSelection(providerID: "openai", modelID: "gpt-fixture", providerName: "OpenAI"), recipient: "account-a")
        settings.showForSnapshot(InferenceSettings(piModel: PiModelSelection(providerID: "openai", modelID: "gpt-fixture", providerName: "OpenAI")), destination: destination)
        var started = 0
        chat.startForCheck = { _, _, _ in started += 1 }
        chat.showSample([], current: nil, answering: false)
        defer {
            settings.showForSnapshot(saved.0, destination: saved.1)
            chat.startForCheck = nil
            chat.showSample([], current: nil, answering: false)
        }
        let quote = SelectedQuote(SelectedText(app: stranger, element: SelectionHandle("field"), text: sentence, range: nil, placing: .notAllowed), task: .shorten)
        guard settings.inferenceSettings.isRestrictedOnline(ShareDestination.active(settings.inferenceSettings)) else {
            return check(false, "the check's online AI has no Mac access")
        }
        let conversation = chat.ask(IslandSelection.words(.shorten), about: quote)
        ChatWindow.shared.hide()
        let review = chat.review
        check(started == 0 && conversation != nil && review?.plan.pieces.map(\.text) == [sentence] && review?.plan.pieces.first?.unknownOrigin == true,
              "an online AI without Mac access gets the selection only through the review: nothing is sent, the text waits there as its own part")
        chat.dismissReview()
        check(started == 0, "cancelling the review sends nothing")

        // A question on this Mac about a selected mail, then its answer handed to an online AI.
        for (app, sources) in [("com.apple.mail", Set([SharingSource.mail])), ("org.example.unknown", Set(SharingSource.allCases))] {
            var question = ChatMessage(role: .user, text: IslandSelection.words(.shorten))
            question.selection = SelectedQuote(SelectedText(app: FrontApp(name: "X", bundleID: app, pid: 1), element: SelectionHandle("field"), text: sentence, range: nil, placing: .notAllowed), task: .shorten)
            let answer = ChatMessage(role: .assistant, text: short, provenance: [])
            for rule in [SharingRule.ask, .localOnly] {
                var rules = settings.inferenceSettings
                rules.sharing[.mail] = rule
                settings.showForSnapshot(rules, destination: destination)
                // One of its own each time: a review that was put away waits in its conversation.
                let id = "handoff \(app) \(rule)"
                chat.showSample([Conversation(id: id, title: "", updated: Date(), messages: [question, answer])], current: id, answering: false)
                chat.startReview(destination, handoff: true, composer: ShareComposer(text: "Und nun?"))
                ChatWindow.shared.hide()
                let plan = chat.review?.plan
                check(rule == .ask ? plan?.pieces.first?.sources == sources : plan?.pieces.isEmpty == true && plan?.withheld.isEmpty == false,
                      "handing over an answer about text selected in \(app) counts \(sources.count == 1 ? "Mail" : "every source"), and the rule \(rule) holds")
                chat.dismissReview()
                chat.discardParkedReview()
            }
        }
    }

    // MARK: The closed island

    private static let titles = ["Vertrauliches Gespräch mit Dr. Beispiel", "Kündigung-Beispiel.pdf", "Suche nach Scheidungsanwalt", "Mahnung von Dr. Beispiel"]

    /// Every label the closed island can show, with its longest numbers.
    private static func labels(_ language: String) -> [String] {
        guard let path = Bundle.module.path(forResource: language, ofType: "lproj"), let bundle = Bundle(path: path) else { return [] }
        func text(_ key: String, _ table: String, _ args: CVarArg...) -> String {
            String(format: bundle.localizedString(forKey: key, value: "", table: table), arguments: args)
        }
        return [text("Drop something on me!", "App"), text("Pippa has a question", "Island"), text("Listening…", "Island"), text("Your event has started", "Island"),
                text("Event in %lld min", "Island", 10), text("Continuing in %lld s", "Island", 888), text("Trying again in %lld s", "Island", 888),
                text("Working on it…", "Island"), text("Writing…", "App"), text("Starting my AI…", "App"), text("Thinking…", "App"), text("That didn’t work", "App"),
                text("Your answer is ready", "App"), text("Making one PDF…", "App"), text("Loading my AI · %lld %%", "App", 100), text("Getting ready…", "App"),
                text("Set up my AI", "App"), text("Your file is ready", "Island"), text("Pippa is ready", "App"), text("Something for you", "Island")]
    }

    private static func words(_ check: (Bool, String) -> Void) {
        let chat = ChatModel.shared
        let event = IslandEvent(CalendarEvent(id: "e", title: titles[0], start: Date().addingTimeInterval(600), end: Date().addingTimeInterval(4_000), calendar: titles[0], location: titles[0]))
        let activities: [IslandActivity] = [.dragged, .question, .listening, .event(event, minutes: 10), .event(event, minutes: 0), .answer, .ended(failed: true), .ended(failed: false),
                                            .conversion, .download(1), .preparing, .setup, .file(URL(fileURLWithPath: "/tmp/" + titles[1])), .ready, .notice(title: titles[3])]
        var answer = ChatMessage(role: .assistant, text: "")
        answer.steps = [ChatStep(id: "1", label: titles[2], done: false)]
        chat.showSample([Conversation(id: "w", title: "", updated: Date(), messages: [ChatMessage(role: .user, text: "x"), answer])], current: "w", answering: true)
        defer { chat.showSample([], current: nil, answering: false) }
        let closed = activities.map { IslandStatus.words(for: $0, chat: chat, names: false).label }
        let named = activities.map { IslandStatus.words(for: $0, chat: chat, names: true).label }
        check(closed.allSatisfy { label in !titles.contains { label.contains($0) } } && titles.allSatisfy { title in named.contains { $0.contains(title) } },
              "the closed island names no event, file, search or notice unless the person allowed names")
        let running = Bundle.module.preferredLocalizations.first ?? "en"
        let known = Set(labels(running))
        check(closed.allSatisfy(known.contains), "every label of the closed island is measured below: \(closed.filter { !known.contains($0) })")
        for language in ["en", "de"] {
            let all = labels(language)
            let wide = all.filter { label in
                let status = IslandStatus(tone: .notice("calendar"), label: label)
                return status.wingWidth > IslandGeometry.wingWidth.upperBound || status.capsuleWidth > IslandGeometry.capsuleMaxWidth
            }
            check(all.count == 20 && !all.contains("") && wide.isEmpty, "every label fits the wing and the capsule in \(language): \(wide)")
        }
    }
}
