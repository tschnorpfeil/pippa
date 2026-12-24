import AppKit
import PiRPC
import PippaCore
import SwiftUI

/// Also run by `Pippa --check-approvals`: a running answer in the real chat window, off screen. Its text grows at the
/// end only, the reader's place is theirs, and nothing is missing when the answer ends or nobody was looking.
@MainActor
enum AnswerChecks {
    static func run() async -> Int32 {
        var failures: Int32 = 0
        func check(_ ok: Bool, _ name: String) {
            print("\(ok ? "PASS" : "FAIL") answer: \(name)")
            if !ok { failures += 1 }
        }
        defer { AnswerFlow.showsEverywhere = false; Snapshots.reset() }
        await arriving(check)
        await hidden(check)
        await ending(check)
        await resting(check)
        await nextSteps(check)
        await selection(check)
        await editing(check)
        await reading(check)
        return failures == 0 ? 0 : 1
    }

    /// Reminders that live in memory, with the list and the read-back the journal asks for.
    private final class MadeUpReminders: HostWriting, @unchecked Sendable {
        let demo = DemoIntegrations(granted: true)
        func addEvent(_ event: NewCalendarEvent) async throws -> HostWrite { throw PippaError.notAvailable }
        func addReminder(_ reminder: NewReminder) async throws -> HostWrite { throw PippaError.notAvailable }
        func reminderTarget(for reminder: NewReminder) async throws -> NativeReminderTarget { .init(identifier: "made-up", title: "Made up") }
        func addReminder(_ reminder: NewReminder, target: NativeReminderTarget, marker: URL) async throws -> HostWrite {
            var write = try await demo.addReminder(reminder)
            write.containerIdentifier = target.identifier; write.container = target.title
            return write
        }
        func lookupReminder(marker: URL, target: NativeReminderTarget, identifier: String?) async -> NativeReminderLookup { .unavailable }
        func readBack(_ item: CreatedItem) async -> CreatedItemReadBack {
            guard case .found(let title, let start, let end, _, let fingerprint) = await demo.readBack(item) else { return .gone }
            return .found(title: title, start: start, end: end, container: "made-up", fingerprint: fingerprint)
        }
    }

    /// The chat window with one question and the answer to it.
    @MainActor
    final class Stage {
        let window: NSWindow
        let chat = ChatModel.shared
        /// The real Pi, back when the stage closes.
        private let pi = ChatModel.shared.piSender

        init(_ messages: [ChatMessage], answering: Bool, width: CGFloat = 1000, height: CGFloat = 700) {
            Snapshots.reset()
            chat.showSample([Conversation(id: "check", title: "Check", updated: Date(), messages: messages)], current: "check",
                            answering: answering, writing: answering)
            window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: width, height: height),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            // Without animations: with the display off macOS never finishes one.
            window.contentView = NSHostingView(rootView: ChatView(chat: chat, setup: .shared).transaction {
                $0.animation = nil
                $0.disablesAnimations = true
            })
            window.setContentSize(NSSize(width: width, height: height))
            window.orderFrontRegardless()
        }

        func close() { window.orderOut(nil); window.contentView = nil; Approvals.shared.dismiss("chat"); chat.piSender = pi }

        func views<V: NSView>(_ type: V.Type = V.self, in root: NSView? = nil) -> [V] {
            guard let root = root ?? window.contentView?.superview else { return [] }
            return ((root as? V).map { [$0] } ?? []) + root.subviews.flatMap { views(type, in: $0) }
        }

        var texts: [AnswerTextView] { views(AnswerTextView.self) }
        var text: String { texts.map(\.string).joined(separator: "\n") }
        var scroll: NSScrollView? { views(AnswerBodyView.self).first?.enclosingScrollView }
        var top: CGFloat { scroll?.contentView.bounds.minY ?? -1 }
        /// How much of the conversation is below the window.
        var below: CGFloat {
            guard let scroll, let document = scroll.documentView else { return -1 }
            return document.frame.height + scroll.contentInsets.bottom - scroll.contentView.bounds.maxY
        }

        func type(_ words: String) { chat.apply(.textDelta(words), in: "check") }

        func wait(_ seconds: Double = 0.4) async { try? await Task.sleep(for: .seconds(seconds)); window.contentView?.layoutSubtreeIfNeeded() }

        func holds(_ expected: () -> Bool) async -> Bool {
            for _ in 0..<60 {
                if expected() { return true }
                try? await Task.sleep(for: .milliseconds(50))
                window.contentView?.layoutSubtreeIfNeeded()
            }
            return expected()
        }

        /// The person's own scrolling: the wheel tells SwiftUI that someone scrolls; off screen, where no display
        /// drives it, the way itself is made here.
        func scrollUp(_ distance: CGFloat) {
            guard let scroll, let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0),
                  let event = NSEvent(cgEvent: wheel) else { return }
            scroll.scrollWheel(with: event)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: scroll.contentView.bounds.minY - distance))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    private static let sentence = "Die Hausverwaltung nennt eine Nachzahlung von **184,37 €**, zahlbar innerhalb von vier Wochen nach dem Zugang der Abrechnung. "

    private static func arriving(_ check: (Bool, String) -> Void) async {
        AnswerFlow.showsEverywhere = true
        let stage = Stage([ChatMessage(role: .user, text: "Was steht in der Abrechnung?"), ChatMessage(role: .assistant, text: "")], answering: true)
        defer { stage.close() }
        await stage.wait(1.2)
        var redraws = 0
        ChatView.redrawnForCheck = { redraws += 1 }
        defer { ChatView.redrawnForCheck = nil }
        for _ in 0..<10 { stage.type(sentence); await stage.wait(0.05) }
        check(await stage.holds { stage.text.contains("184,37") && !stage.text.contains("*") }, "words arrive styled")
        check(redraws <= 1, "new words do not redraw the window (\(redraws) times for 10 pieces)")

        // A long answer: the end stays in view.
        let glidesBefore = PageGlide.started
        for _ in 0..<24 { stage.type("\n\n" + sentence + sentence); await stage.wait(0.03) }
        await stage.wait(0.8)
        let glides = PageGlide.started - glidesBefore
        check(stage.top > 200 && stage.below <= 1, "at the end, a running answer moves on with its words (\(Int(stage.top)) down, \(Int(stage.below)) below)")
        check(Theme.reduceMotion || (3...12).contains(glides), "it moves on page by page, not with every line (\(glides) times)")

        if let page = stage.scroll?.documentView?.layer, let root = stage.window.contentView?.layer {
            // Down the page and a layer moved by a positive distance are the same direction: it glides up from below.
            let start = page.convert(CGPoint(x: 0, y: 100), to: root), further = page.convert(CGPoint(x: 0, y: 110), to: root)
            CATransaction.begin(); CATransaction.setDisableActions(true)
            page.position.y += 10
            let moved = page.convert(CGPoint(x: 0, y: 100), to: root)
            page.position.y -= 10
            CATransaction.commit()
            check(abs((moved.y - start.y) - (further.y - start.y)) < 0.01 && moved.y != start.y, "the page glides up from below")
        }

        // A selection stays while more comes in, and it spans paragraphs.
        guard let first = stage.texts.first else { return check(false, "the answer is one text") }
        first.setSelectedRange(NSRange(location: 10, length: 1500))
        let selected = first.selectedText
        check(stage.texts.count == 1 && selected.contains("\n"), "a selection runs across paragraphs")
        stage.scrollUp(120)
        await stage.wait(0.3)
        check(stage.below > 60, "the wheel scrolls up at once (\(Int(stage.below)) above the end)")
        // A step she takes meanwhile draws the conversation anew.
        stage.chat.apply(.toolStarted(id: "s1", name: "calendar_read", arguments: "{}", parent: nil), in: "check")
        await stage.wait(0.3)
        check(stage.below > 60, "a new step does not bring the end back")
        let place = stage.top, height = stage.scroll?.documentView?.frame.height ?? 0
        for _ in 0..<12 { stage.type("\n\n" + sentence + sentence); await stage.wait(0.05) }
        await stage.wait(0.8)
        check((stage.scroll?.documentView?.frame.height ?? 0) > height + 200 && abs(stage.top - place) < 1,
              "scrolled up, the text stays where it is while more comes in (\(Int(place)) → \(Int(stage.top)))")
        check(first.selectedText == selected, "the selection stays while more comes in")

        // The end: everything is there, nothing moves.
        stage.type(" Und das ist der letzte Satz")
        let whole = MarkdownBlock.parse(stage.chat.current?.messages.last?.text ?? "").count
        stage.chat.showEndForCheck()
        await stage.wait(0.1)
        check(stage.text.hasSuffix("Und das ist der letzte Satz") && whole > 20, "when the answer ends, all of it is there")
        await stage.wait(0.5)
        check(abs(stage.top - place) < 1, "when the answer ends, the text does not move (\(Int(place)) → \(Int(stage.top)))")
    }

    private static func hidden(_ check: (Bool, String) -> Void) async {
        // Off screen macOS calls the window hidden, as behind another one.
        AnswerFlow.showsEverywhere = false
        let stage = Stage([ChatMessage(role: .user, text: "Was steht in der Abrechnung?"), ChatMessage(role: .assistant, text: "")], answering: true)
        defer { stage.close() }
        await stage.wait(1.0)
        check(!stage.window.occlusionState.contains(.visible), "a window off screen counts as hidden")
        stage.type(String(repeating: sentence, count: 4))
        await stage.wait(0.7)
        stage.type(String(repeating: sentence, count: 4))
        AnswerFlow.showsEverywhere = true
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: stage.window)
        let shown = stage.text.components(separatedBy: "184,37").count - 1
        check(shown == 8, "back in sight, all that came in meanwhile is there at once (\(shown) of 8)")
        stage.type(" [Quelle](https://example.org/lang")
        await stage.wait(0.6)
        check(stage.text.hasSuffix("Quelle") && !stage.text.contains("example.org"), "an address being typed is not shown")
        stage.chat.showEndForCheck()
        await stage.wait(0.1)
        check(stage.text.contains("[Quelle](https://example.org/lang"), "stopped in the middle, the text is what came in")
    }

    /// Next year: a day that is not over yet.
    private static let deadline = "15. November \(Calendar.current.component(.year, from: Date()) + 1)"
    private static let question = ChatMessage(role: .user, text: "Was steht in der Abrechnung?")

    /// An answer that names a deadline Pippa read, below enough text to scroll.
    private static func ended(paragraphs: Int = 1) -> ChatMessage {
        var answer = ChatMessage(role: .assistant, text: (0..<paragraphs).map { _ in sentence + sentence }.joined(separator: "\n\n")
            + "\n\n- Du musst den Betrag bis zum \(deadline) überweisen.\n- Einwände sind **zwölf Monate** lang möglich.")
        answer.checkedDates = [deadline]
        answer.duration = 4
        return answer
    }

    /// From the first step to the summary, with the row, the words, the actions and the next steps: nothing moves.
    private static func ending(_ check: (Bool, String) -> Void) async {
        for step in [true, false] {
            let stage = Stage([question, ended()], answering: false)
            let chat = stage.chat
            defer { chat.composer = ShareComposer(); chat.offeredSteps = nil; stage.close() }
            await stage.wait(0.6)
            func place() -> CGFloat? { stage.texts.last.map { $0.convert($0.bounds, to: nil).maxY.rounded() } }
            var during: CGFloat?
            chat.piSender = { _, _, emit in
                if step { emit(.toolStarted(id: "t1", name: "calendar_read", arguments: "{}", parent: nil)); await stage.wait(0.3) }
                emit(.textDelta(sentence + "Zahlbar ist das bis zum \(deadline)."))
                await stage.wait(1.2)
                during = place()
            }
            chat.draft = "Und jetzt?"
            chat.send()
            _ = await stage.holds { !chat.isAnswering && during != nil }
            await stage.wait(0.1)
            let first = place()
            await stage.wait(0.8)
            check(during != nil && first == during && place() == during, "when an answer \(step ? "with a step" : "without steps") ends, its words stay where they are (\(during ?? -1) → \(place() ?? -1))")
        }
    }

    /// While Pippa waits for the person, the window waits too: nothing is laid out again and again.
    private static func resting(_ check: (Bool, String) -> Void) async {
        for (name, message) in [("nothing", nil), ("a question", "Pippa möchte im Web suchen."), ("a long mail", String(repeating: "Punkt: Zählerstände ablesen und Fotos machen.\n", count: 30))] as [(String, String?)] {
            // Taller than the window: only then is there an end to follow.
            let stage = Stage([question, ended(), question, ended(), question, ended(), question, ChatMessage(role: .assistant, text: "")],
                              answering: true)
            await stage.wait(0.5)
            let request = PiUIRequest(id: "rest", method: "confirm", title: "Darf Pippa das?", message: message ?? "")
            if message != nil { Task { _ = await Approvals.shared.ask(request) } }
            func isAtEnd() -> Bool { stage.top > 100 && stage.below < 1 }
            let questions = message == nil ? 0 : 1
            let isReady = await stage.holds { Approvals.shared.questions.count == questions && isAtEnd() }
            check(isReady, "with \(name) to answer, the conversation is at its end (\(Approvals.shared.questions.count) questions, top \(Int(stage.top)), \(Int(stage.below)) below)")
            // What a new card still settles is no part of the rest.
            await stage.wait(1.5)
            var passes = 0
            let counter = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { _, _ in passes += 1 }
            CFRunLoopAddObserver(CFRunLoopGetMain(), counter, .commonModes)
            let before = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            try? await Task.sleep(for: .seconds(1.5))
            let busy = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - before) / 1.5e9 * 100
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), counter, .commonModes)
            check(isAtEnd() && busy < 10, "with \(name) to answer, the window is at rest there (\(Int(busy)) % of the main thread, \(passes) passes, \(Int(stage.below)) below)")
            Approvals.shared.cancelAll()
            stage.close()
        }
    }

    private static func nextSteps(_ check: (Bool, String) -> Void) async {
        let answer = ended()
        let stage = Stage([question, answer], answering: false)
        let chat = stage.chat
        defer { chat.startForCheck = nil; chat.draft = ""; chat.offeredSteps = nil; stage.close() }
        await stage.wait(0.8)
        chat.offerNextSteps(in: "check")
        await stage.wait(0.2)
        let offered = chat.nextSteps(under: answer.id), top = stage.texts.first.map { $0.convert($0.bounds, to: nil).maxY }
        check(offered.map(\.kind) == [.reminder], "a deadline under the latest answer offers a reminder")
        check(chat.nextSteps(under: question.id).isEmpty && chat.nextSteps(under: UUID()).isEmpty, "steps stand under the latest answer only")
        chat.draft = "Und"
        await stage.wait(0.2)
        check(chat.nextSteps(under: answer.id).isEmpty && stage.texts.first.map { $0.convert($0.bounds, to: nil).maxY } == top, "they leave when the person writes, and nothing moves")
        chat.draft = ""
        var sent: [String] = []
        chat.startForCheck = { _, text, _ in sent.append(text) }
        if let step = offered.first { chat.take(step) }
        check(sent.isEmpty && chat.draft.contains(deadline), "a step that changes something waits in the message field")
        chat.draft = ""
        var ownWords: [String] = []
        chat.onOwnWords = { ownWords.append($0) }
        defer { chat.onOwnWords = nil }
        chat.take(NextStep(kind: .chart, title: "Als Diagramm", action: .send("Zeig mir diese Tabelle als Diagramm.")))
        await stage.wait(0.3)
        check(sent == ["Zeig mir diese Tabelle als Diagramm."] && chat.draft.isEmpty, "a step that only reads is sent at once")
        check(ownWords == sent, "the words of a step count as Pippa's, not as a habit of the person's")
    }

    private static func selection(_ check: (Bool, String) -> Void) async {
        let savedBase = PippaMCPService.baseHost
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pippa-answer-checks-\(UUID().uuidString)")
        guard let journal = try? Executor(baseDirectory: folder) else { return check(false, "a journal opens in a temporary folder") }
        let reminders = MadeUpReminders()
        PippaMCPService.baseHost = { var host = PippaMCPHost.demo(); host.writer = reminders; host.integrations = reminders.demo; host.reminderJournal = journal; host.requiresReminderJournal = true; return host }
        defer { PippaMCPService.baseHost = savedBase; try? FileManager.default.removeItem(at: folder) }
        var answer = ended(paragraphs: 14)
        let run = RunSummary(run: UUID())
        answer.run = run
        let stage = Stage([question, answer], answering: false)
        let chat = stage.chat
        defer { AnswerSelectionBar.shared.hide(); chat.draft = ""; stage.close() }
        await stage.wait(1.0)
        guard let text = stage.texts.first, let root = stage.window.contentView else { return check(false, "the answer is one text") }
        var bar: SelectionBarHost? { stage.views(SelectionBarHost.self).first }
        func select(_ words: String) { stage.window.makeFirstResponder(text); text.setSelectedRange((text.string as NSString).range(of: words, options: .backwards)) }
        func frame(_ view: NSView, _ rect: NSRect) -> NSRect { root.convert(rect, from: view) }

        select("bis zum \(deadline)")
        let came = await stage.holds { bar != nil }
        guard came, let shown = bar, let lines = text.selectedLines else { return check(false, "a bar stands at the selection") }
        let place = frame(shown, shown.bounds), words = frame(text, lines.first)
        check(!place.intersects(words) && abs(place.midX - words.midX) < 200 && min(abs(place.maxY - words.minY), abs(place.minY - words.maxY)) < 12, "the bar stands beside the selection and covers none of it")
        let hit = root.hitTest(root.superview?.convert(NSPoint(x: place.midX, y: place.midY), from: root) ?? .zero)
        check(hit.map { $0 === shown || $0.isDescendant(of: shown) } ?? false, "the bar gets the click, not the text under it")
        check(stage.window.firstResponder === text, "the text keeps the keyboard")

        let narrow = SelectionBarHost.fitting(260, canRemind: true) { _ in }, wide = SelectionBarHost.fitting(900, canRemind: true) { _ in }
        check(narrow.frame.width <= 260 && narrow.frame.width < wide.frame.width && narrow.frame.height == wide.frame.height, "in a narrow window it has symbols (\(Int(wide.frame.width)) → \(Int(narrow.frame.width)))")

        // The page moves, the bar with it; out of sight it is not there.
        stage.scrollUp(40)
        await stage.wait(0.2)
        let place2 = frame(shown, shown.bounds), words2 = frame(text, lines.first)
        check(abs(words2.minY - words.minY) == 40 && abs((place2.minY - words2.minY) - (place.minY - words.minY)) < 1, "it moves with the text (\(Int(place.minY - words.minY)) → \(Int(place2.minY - words2.minY)))")
        stage.scrollUp(900)
        await stage.wait(0.2)
        check(shown.isHidden && text.selectedText == "bis zum \(deadline)", "it is not in the way when the selection is out of sight")

        // Esc puts it away, the selection stays; without a selection there is none.
        text.cancelOperation(nil)
        check(!AnswerSelectionBar.shared.isShown && !text.selectedText.isEmpty, "Esc puts the bar away and keeps the selection")
        select("zwölf Monate")
        let again = await stage.holds { AnswerSelectionBar.shared.isShown }
        text.setSelectedRange(NSRange(location: 0, length: 0))
        check(again && !AnswerSelectionBar.shared.isShown, "it goes with the selection")

        // The menu of a right click, and the Edit menu.
        select("zwölf Monate")
        let point = text.convert(NSPoint(x: text.selectedLines?.first.midX ?? 0, y: text.selectedLines?.first.midY ?? 0), to: nil)
        let click = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: stage.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        let menu = click.flatMap(text.menu(for:))
        let actions = menu?.items.compactMap(\.action) ?? []
        check(actions.starts(with: [#selector(AnswerTextView.askAboutSelection(_:)), #selector(AnswerTextView.addSelectionToReminders(_:))]) && actions.contains(#selector(NSText.copy(_:))) && !AnswerSelectionBar.shared.isShown,
              "a right click has the two steps on top of the system's own menu, without the bar")
        let edit = AnswerTextView.menuItems().filter { !$0.isSeparatorItem }
        let on = edit.allSatisfy(text.validateUserInterfaceItem)
        text.setSelectedRange(NSRange(location: 0, length: 0))
        check(edit.count == 2 && on && !edit.contains(where: text.validateUserInterfaceItem), "the Edit menu offers them while something is selected")

        // Copied: words and formatted text, never the chat's colours or tabs. Not on the person's own pasteboard.
        let pasteboard = NSPasteboard(name: .init("pippa-answer-checks"))
        text.setSelectedRange((text.string as NSString).range(of: "\t•\tEinwände sind zwölf Monate lang möglich."))
        pasteboard.declareTypes(text.writablePasteboardTypes, owner: nil)
        let wrote = text.writeSelection(to: pasteboard, types: text.writablePasteboardTypes)
        let rich = pasteboard.data(forType: .rtf).flatMap { NSAttributedString(rtf: $0, documentAttributes: nil) }
        let html = pasteboard.data(forType: .html).map { String(decoding: $0, as: UTF8.self) } ?? ""
        var bold = "", coloured = false
        rich?.enumerateAttributes(in: NSRange(location: 0, length: rich?.length ?? 0)) { attributes, range, _ in
            if (attributes[.font] as? NSFont)?.fontDescriptor.symbolicTraits.contains(.bold) == true { bold += (rich!.string as NSString).substring(with: range) }
            if attributes[.foregroundColor] != nil || attributes[.backgroundColor] != nil { coloured = true }
        }
        pasteboard.releaseGlobally()
        check(wrote && pasteboard.name.rawValue != NSPasteboard.general.name.rawValue && rich?.string.hasPrefix("• Einwände") == true && bold == "zwölf Monate" && !coloured && html.contains("<b>zwölf Monate</b>"),
              "a copied passage keeps its bold words and leaves the chat's colours behind (\(bold), \(coloured))")

        // Ask about this.
        chat.draft = "Vorweg"
        let focus = chat.composerFocus
        select("zwölf Monate")
        text.askAboutSelection(nil)
        check(chat.draft == "Vorweg\n\n> zwölf Monate\n\n" && chat.composerFocus == focus + 1, "asking about a passage quotes it below what was typed")
        chat.draft = ""

        // Add to Reminders, with its receipt and Undo.
        select("Du musst den Betrag bis zum \(deadline) überweisen.")
        text.addSelectionToReminders(nil)
        func receipts() -> [PippaMCPWriteReceipt] { chat.current?.messages.last?.receipts ?? [] }
        let added = await stage.holds { receipts().first?.outcome == "done" }
        if !added { print("  \(receipts()) \(chat.problem ?? "-")") }
        check(added && receipts().first?.name.contains("Du musst den Betrag") == true && receipts().first?.name.contains("15") == true && receipts().first?.canUndo == true, "a passage becomes a reminder with the day Pippa read, and can be undone")
        chat.undo(receiptAt: 0, in: answer.id)
        let undone = await stage.holds { receipts().first?.undo == "removed" }
        check(undone && chat.current?.messages.last?.run?.run == run.run, "its Undo takes it back and leaves the answer's own record alone")

        // Reminders says no: the person reads why, and no receipt claims anything.
        reminders.demo.set(.reminders, .denied)
        select("zwölf Monate")
        text.addSelectionToReminders(nil)
        let told = await stage.holds { chat.problem != nil }
        check(told && receipts().count == 1 && chat.problem?.contains("{") == false, "without access to Reminders she says so (\(chat.problem ?? "-"))")
        chat.problem = nil

        // Another conversation: nothing is left over.
        select("zwölf Monate")
        _ = await stage.holds { AnswerSelectionBar.shared.isShown }
        chat.showSample([Conversation(id: "other", title: "Other", updated: Date(), messages: [question])], current: "other", answering: false)
        let gone = await stage.holds { !AnswerSelectionBar.shared.isShown }
        check(gone, "in another conversation the bar is gone")
    }

    private static func editing(_ check: (Bool, String) -> Void) async {
        var first = ChatMessage(role: .user, text: "Was steht in der Abrechnung?"), second = ChatMessage(role: .user, text: "Und was heißt das?")
        first.asked = Date().addingTimeInterval(-120); second.asked = Date().addingTimeInterval(-60)
        var answer = ended(); answer.receipts = [PippaMCPWriteReceipt(action: "reminderAdd", outcome: "done", name: "Überweisen")]
        let old = [first, answer, second, ended()]
        let stage = Stage(old, answering: false)
        let chat = stage.chat
        defer { chat.composer = ShareComposer(); chat.problem = nil; stage.close() }
        // The session Pi would have for it, in the checks' own home.
        let folder = PiSession.sessionDirectory, stamp = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("2026_check.jsonl")
        let lines = ["{\"type\":\"session\",\"id\":\"check\"}"] + old.map { message in
            let date = (message.asked ?? Date().addingTimeInterval(-100)).addingTimeInterval(0.1).formatted(stamp)
            return "{\"type\":\"message\",\"timestamp\":\"\(date)\",\"message\":{\"role\":\"\(message.role.rawValue)\",\"content\":\"\(message.role == .user ? message.text : "Antwort")\"}}"
        }
        let whole = lines.joined(separator: "\n") + "\n"
        try? whole.write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        func session() -> String { (try? String(contentsOf: file, encoding: .utf8)) ?? "" }
        await stage.wait(0.6)

        chat.draft = "Etwas Angefangenes"
        // The keyboard is elsewhere: a field that gets it selects all of its text by itself.
        stage.window.makeFirstResponder(stage.texts.first)
        chat.edit(first)
        await stage.wait(0.3)
        let scope = chat.editScope
        check(scope == .init(index: 0, answers: 2, keepsChanges: true) && chat.draft == first.text && chat.current?.messages.count == 4, "editing a question says what sending replaces, and replaces nothing yet")
        func caret() -> NSRange? { (stage.window.firstResponder as? NSTextView).flatMap { $0.isEditable && $0.string == chat.draft ? $0.selectedRange() : nil } }
        let atEnd = await stage.holds { caret() == NSRange(location: (first.text as NSString).length, length: 0) }
        check(atEnd, "the keyboard is in the message field, after the last word (\(caret().map { "\($0)" } ?? "-"))")
        chat.cancelEdit()
        check(chat.editScope == nil && chat.draft == "Etwas Angefangenes" && chat.current?.messages == old, "cancelled, the message field is as it was")

        // Stopped before a word came: everything is back, and the new words are in the message field.
        chat.edit(second)
        chat.draft = "Und was heißt das für mich?"
        var during: (messages: Int, session: String)?
        chat.piSender = { _, _, _ in during = (chat.current?.messages.count ?? 0, session()); throw PiSession.Failure.model("Kaputt") }
        chat.send()
        _ = await stage.holds { !chat.isAnswering }
        check(during?.messages == 4 && during?.session.contains("Und was heißt das") == false && during?.session.contains("Was steht") == true, "sent, the old question and its answer are gone here and in Pi's session")
        check(chat.current?.messages == old && session() == whole && chat.draft == "Und was heißt das für mich?" && chat.editScope?.index == 2 && chat.problem == "Kaputt",
              "when no answer begins, the old one is back, also for Pi, and the new words wait in the message field")
        chat.cancelEdit()
        check(chat.draft == "Etwas Angefangenes", "what was typed before the edit is not lost on the way")

        // Answered: the new pair stands where the old one was.
        chat.problem = nil
        chat.edit(second)
        chat.draft = "Kürzer bitte"
        chat.piSender = { _, _, emit in emit(.textDelta("Du zahlst 184,37 €.")); throw PiSession.Failure.model("Verbindung weg") }
        chat.send()
        _ = await stage.holds { !chat.isAnswering }
        let now = chat.current?.messages ?? []
        check(now.count == 4 && now.prefix(2).elementsEqual(old.prefix(2)) && now[2].text == "Kürzer bitte" && now[3].text == "Du zahlst 184,37 €." && now[3].error != nil && !session().contains("Und was heißt das"),
              "once the answer has begun, it stands in the place of the old one")
        check(chat.draft == "Etwas Angefangenes" && chat.editScope == nil, "and what was typed before is back")

        // An ordinary question never replaces anything.
        chat.piSender = { _, _, emit in emit(.textDelta("Gern.")) }
        chat.draft = "Danke"
        chat.send()
        _ = await stage.holds { !chat.isAnswering }
        check(chat.current?.messages.count == 6, "a question that is no edit goes to the end")
        chat.edit(first)
        chat.sendFromIsland(following: "check")
        _ = await stage.holds { !chat.isAnswering }
        check(chat.current?.messages.count == 8, "Pippa Island, which shows no notice, replaces nothing")
        // Without the text from the other app "Kürze das" would ask about nothing.
        chat.composer = ShareComposer()
        let field = SelectedText(app: FrontApp(name: "Notizen", bundleID: "com.apple.Notes", pid: 1), element: SelectionHandle("field"), text: "Ein Satz.",
                                 range: nil, placing: .notAllowed)
        chat.update(first.id, in: "check") { $0.selection = SelectedQuote(field, task: .shorten) }
        if let about = chat.current?.messages.first(where: { $0.id == first.id }) { chat.edit(about) }
        check(chat.along.quotes == ["Ein Satz."] && chat.editScope?.index == 0 && chat.current?.messages.selection(quoted: "Ein Satz.")?.app == "Notizen",
              "a question about text from another app is edited with that text beside it, and its app stays known")
    }

    private final class SilentVoice: ReadingVoice {
        var read: [String] = [], language: String?, ended: (@MainActor () -> Void)?, stops = 0, speaks = true
        func read(_ parts: [String], language: String?, ended: @escaping @MainActor () -> Void) -> Bool {
            guard speaks else { return false }
            read = parts; self.language = language; self.ended = ended
            return true
        }
        func stop() { stops += 1 }
    }

    private static func reading(_ check: (Bool, String) -> Void) async {
        let reader = ReadAloud.shared, saved = reader.voice, voice = SilentVoice()
        reader.voice = voice
        let answer = ended()
        let stage = Stage([question, answer], answering: false)
        let chat = stage.chat
        defer { reader.stop(); reader.voice = saved; chat.problem = nil; stage.close() }
        await stage.wait(0.6)
        chat.readAloud(answer)
        check(reader.message == answer.id && voice.language == "de" && voice.read.contains { $0.contains("184,37 €") } && !voice.read.contains { $0.contains("*") }, "an answer is read in its language, without signs")
        chat.readAloud(answer)
        check(reader.message == nil && voice.stops == 1, "the same button stops it")
        chat.readAloud(answer)
        voice.ended?()
        check(reader.message == nil, "at the end the Stop button goes")
        chat.readAloud(answer)
        await stage.wait(0.2)
        chat.showSample([Conversation(id: "other", title: "Other", updated: Date(), messages: [question])], current: "other", answering: false)
        let quiet = await stage.holds { reader.message == nil }
        check(quiet, "another conversation ends it")
        voice.speaks = false
        chat.readAloud(answer)
        check(reader.message == nil && chat.problem != nil, "without a voice for the language she says so")
        check(SystemReadingVoice.choice(for: "en") != .none && SystemReadingVoice.choice(for: "tlh") == .none, "the Mac's own voices are found by language")

        // The whole answer on a pasteboard that is not the person's.
        let pasteboard = NSPasteboard(name: .init("pippa-answer-checks"))
        defer { pasteboard.releaseGlobally() }
        AnswerCopy.put(answer.text, formatted: true, on: pasteboard)
        let rich = pasteboard.data(forType: .rtf) != nil && pasteboard.data(forType: .html) != nil, words = pasteboard.string(forType: .string) ?? ""
        AnswerCopy.put(answer.text, formatted: false, on: pasteboard)
        check(rich && words.contains("• Einwände sind zwölf Monate") && pasteboard.types?.contains(.rtf) == false && pasteboard.string(forType: .string) == words, "an answer is copied with formatting, or as plain words only")
    }
}
