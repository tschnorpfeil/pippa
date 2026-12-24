import AppKit
import PiRPC
import PippaCore

/// `Pippa --check-approvals`: selected text from the shortcut to Replace and Undo through the island's own models, with an
/// invented app; and what the closed island says, in both languages. Without a window, the person's apps or an AI.
@MainActor
enum IslandFlowChecks {
    /// An invented text field.
    private final class Field: SelectionAccess, @unchecked Sendable {
        private let lock = NSLock()
        private var content: NSString, range: NSRange
        private(set) var reads = 0
        var allowed = true, takes = true
        /// Holds the answer back until the check lets it go.
        let slow: DispatchSemaphore?
        init(_ content: String, selecting part: String, slow: DispatchSemaphore? = nil) {
            self.content = content as NSString; range = (content as NSString).range(of: part); self.slow = slow
        }
        var text: String { lock.withLock { content as String } }
        func select(_ part: String) { lock.withLock { range = content.range(of: part) } }
        var isAllowed: Bool { allowed }
        var isSecureInput: Bool { false }
        func isRunning(_ app: FrontApp) -> Bool { true }
        func declares(_ app: FrontApp) -> SelectionRules.Block? { nil }
        func focused(in app: FrontApp) -> SelectionHandle? { lock.withLock { reads += 1 }; return SelectionHandle("field") }
        func field(_ element: SelectionHandle) -> SelectionField? { SelectionField(role: "AXTextArea") }
        func selectedRange(in element: SelectionHandle) -> NSRange? { lock.withLock { range } }
        func selectedText(in element: SelectionHandle) -> String? {
            slow?.wait()
            return lock.withLock { content.substring(with: range) }
        }
        func text(in range: NSRange, of element: SelectionHandle) -> String? { lock.withLock { NSMaxRange(range) <= content.length ? content.substring(with: range) : nil } }
        func isFormatted(_ range: NSRange, of element: SelectionHandle) -> Bool { false }
        func takesText(_ element: SelectionHandle) -> Bool { takes }
        func select(_ range: NSRange, in element: SelectionHandle) -> Bool { lock.withLock { self.range = range }; return true }
        func insert(_ text: String, into element: SelectionHandle) -> Bool {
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
        await online(check)
        words(check)
        return failures == 0 ? 0 : 1
    }

    // MARK: From the shortcut to Undo

    private static let sentence = "Leider verschiebt sich die Lieferung um ungefähr zwei Wochen nach hinten."
    private static let page = "Guten Tag,\n\(sentence)\nViele Grüße"
    private static let short = "Die Lieferung kommt zwei Wochen später."
    private static let mail = FrontApp(name: "Example Editor", bundleID: "test.pippa.editor", pid: 4711)

    private static func until(_ done: () -> Bool) async {
        for _ in 0..<200 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    private static func selection(_ check: (Bool, String) -> Void) async {
        let settings = SettingsModel.shared, chat = ChatModel.shared, model = IslandSelection.shared
        let saved = (settings.inferenceSettings, settings.activeDestination, model.desk, model.front)
        settings.showForSnapshot(InferenceSettings())
        SetupModel.shared.showForSnapshot(.ready(adoptedFrom: nil))
        var started: [(id: String, text: String, outgoing: PiSession.Outgoing)] = []
        chat.startForCheck = { started.append(($0, $1, $2)) }
        defer {
            settings.showForSnapshot(saved.0, destination: saved.1)
            (model.desk, model.front) = (saved.2, saved.3)
            model.show(.nothing)
            chat.startForCheck = nil
            chat.showSample([], current: nil, answering: false)
        }
        var front: pid_t = mail.pid
        model.front = { front }

        /// The shortcut on the selected sentence, one of the buttons, and the AI's answer.
        func ask(_ field: Field, _ task: SelectionTask, answer: String?) async -> ChatMessage? {
            chat.showSample([], current: nil, answering: false)
            chat.composer = ShareComposer()
            started = []
            model.show(.nothing)
            model.desk = SelectionDesk(field)
            model.begin(mail)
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
        model.desk = SelectionDesk(field)
        model.begin(mail)
        await until { model.offered != nil }
        check(model.offered?.text == sentence && model.appName == mail.name && started.isEmpty, "⌥Space offers the selected text, and nothing goes to an AI yet")
        chat.draft = "und freundlicher"
        model.run(.shorten)
        let sent = started.first.map { if case .local(let prompt) = $0.outgoing { prompt } else { "" } } ?? ""
        check(started.count == 1 && sent.hasPrefix(IslandSelection.words(.shorten) + "\n\nund freundlicher") && sent.contains(">>>\n" + sentence + "\n<<<end")
              && sent.contains(mail.name) && !sent.contains("Guten Tag") && started.first?.text.contains(sentence) == false && chat.composer.isEmpty && model.reading == .nothing,
              "Shorten sends the person's words and only the selection, marked as data, and empties the field")

        let written = "Gern, hier ist sie:\n\n```draft\n\(short)\n```\n\nPasst das so?"
        if let reply = await ask(field, .shorten, answer: written), let id = started.first?.id, let text = model.text(in: reply, of: id) {
            check(text == short, "the island offers only the finished text, without the AI's words around it")
            front = 1
            model.replace(with: text)
            check(model.note == .problem(.changed) && field.text == page, "with another app in front Replace changes nothing and says so")
            front = mail.pid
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
            check(model.note == .undone(app: mail.name) && field.text == page, "Undo puts the old text back")
        } else {
            check(false, "a finished text is offered for Replace")
        }

        field.select(sentence)
        if let reply = await ask(field, .explain, answer: "Die Lieferung dauert länger."), let id = started.first?.id {
            check(model.text(in: reply, of: id) == nil, "an explanation is never offered for Replace")
            model.replace(with: "x")
            check(field.text == page && model.note == nil, "nor written if something asks for it")
        }
        if let reply = await ask(field, .shorten, answer: written), let id = started.first?.id {
            model.begin(mail)
            await until { Island.shared.freshAnswer == reply.id || model.offered != nil }
            // The island is closed in this check: `showAnswer` leaves it alone, and the text is not offered as new either.
            check(model.offered == nil && model.isAbout(id), "⌥Space on the same selection goes back to its answer instead of starting over")
        }

        // Try Again asks about the same text.
        let quote = SelectedQuote(SelectedText(app: mail, element: SelectionHandle("field"), text: sentence, range: nil, placing: .notAllowed), task: .shorten)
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
        model.desk = SelectionDesk(slow)
        model.begin(mail)
        model.end()
        gate.signal()
        try? await Task.sleep(for: .milliseconds(150))
        check(model.reading == .nothing, "an app that answers after the island closed puts nothing into the next opening")
        for (id, name) in [("com.apple.Terminal", "Terminal"), ("com.1password.1password", "1Password"), ("com.apple.ScreenSharing", "Screen Sharing")] {
            let closed = Field(page, selecting: sentence)
            model.desk = SelectionDesk(closed)
            model.begin(FrontApp(name: name, bundleID: id, pid: 7))
            let refused: Bool = if case .refused = model.reading { true } else { false }
            check(refused && closed.reads == 0, "\(name) is not even asked which field has the keyboard")
        }
        let locked = Field(page, selecting: sentence)
        locked.allowed = false
        model.desk = SelectionDesk(locked)
        model.begin(mail)
        check(model.reading == .needsAccess && locked.reads == 0, "without the permission nothing is asked, and the island only offers it")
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
        let quote = SelectedQuote(SelectedText(app: mail, element: SelectionHandle("field"), text: sentence, range: nil, placing: .notAllowed), task: .shorten)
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
    }

    // MARK: The closed island

    private static let titles = ["Vertrauliches Gespräch mit Dr. Beispiel", "Kündigung-Beispiel.pdf", "Suche nach Scheidungsanwalt"]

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
                text("Set up my AI", "App"), text("Your file is ready", "Island"), text("Pippa is ready", "App")]
    }

    private static func words(_ check: (Bool, String) -> Void) {
        let chat = ChatModel.shared
        let event = IslandEvent(id: "e", title: titles[0], start: Date().addingTimeInterval(600), end: Date().addingTimeInterval(4_000), place: titles[0])
        let activities: [IslandActivity] = [.dragged, .question, .listening, .event(event, minutes: 10), .event(event, minutes: 0), .answer, .ended(failed: true), .ended(failed: false),
                                            .conversion, .download(1), .preparing, .setup, .file(URL(fileURLWithPath: "/tmp/" + titles[1])), .ready]
        var answer = ChatMessage(role: .assistant, text: "")
        answer.steps = [ChatStep(id: "1", label: titles[2], done: false)]
        chat.showSample([Conversation(id: "w", title: "", updated: Date(), messages: [ChatMessage(role: .user, text: "x"), answer])], current: "w", answering: true)
        defer { chat.showSample([], current: nil, answering: false) }
        let closed = activities.map { IslandStatus.words(for: $0, chat: chat, names: false).label }
        let named = activities.map { IslandStatus.words(for: $0, chat: chat, names: true).label }
        check(closed.allSatisfy { label in !titles.contains { label.contains($0) } } && titles.allSatisfy { title in named.contains { $0.contains(title) } },
              "the closed island names no event, file or search unless the person allowed names")
        let running = Bundle.module.preferredLocalizations.first ?? "en"
        let known = Set(labels(running))
        check(closed.allSatisfy(known.contains), "every label of the closed island is measured below: \(closed.filter { !known.contains($0) })")
        for language in ["en", "de"] {
            let all = labels(language)
            let wide = all.filter { label in
                let status = IslandStatus(tone: .notice("calendar"), label: label)
                return status.wingWidth > IslandGeometry.wingWidth.upperBound || status.capsuleWidth > IslandGeometry.capsuleMaxWidth
            }
            check(all.count == 19 && !all.contains("") && wide.isEmpty, "every label fits the wing and the capsule in \(language): \(wide)")
        }
    }
}
