import Foundation
import PiRPC
import PippaCore

/// A turn another one takes the place of, an edited question or the same one asked again: what stays, what Pi is told
/// once more, and what an answer's words may never do by themselves.
extension AnswerChecks {
    static func replacing(_ check: (Bool, String) -> Void) async {
        await askingAgain(check)
        await askingAgainOnline(check)
        await toldAgain(check)
        await afterStop(check)
        await elsewhere(check)
        await openedFromTheIsland(check)
        await undoing(check)
        await stillInReminders(check)
        await newestSession(check)
        await onlyThroughReview(check)
    }

    private static func home(_ name: String) -> Home { Home(Pippa.supportDirectory.deletingLastPathComponent().appendingPathComponent("replacing-" + name, isDirectory: true)) }

    private static func show(_ messages: [ChatMessage], in chat: ChatModel) {
        chat.conversations = [Conversation(id: "edit", title: "Bearbeitet", updated: Date(), messages: messages)]
        chat.currentID = "edit"
        chat.save("edit")
        chat.store.flush()
    }

    private static func askingAgain(_ check: (Bool, String) -> Void) async {
        let home = home("again"), chat = await home.chat(), old = [asked("Frage", 60), answered("Gute Antwort")]
        let file = home.sessions.appendingPathComponent("2026_edit.jsonl")
        for stops in [false, true] {
            let whole = session(old, id: "edit", to: file)
            show(old, in: chat)
            var waiting: [String] = [], known = true
            chat.piSender = { _, _, _ in
                chat.store.flush()
                (waiting, known) = (home.saved("edit"), home.text(file).contains("Gute Antwort"))
                if stops { chat.stop() } else { throw PiSession.Failure.model("Kaputt") }
            }
            chat.retry()
            await ended(chat)
            chat.store.flush()
            check(waiting == shape(old) && !known && chat.current?.messages == old && home.saved("edit") == shape(old) && home.text(file) == whole && chat.composer.isEmpty && (chat.problem == "Kaputt") != stops,
                  "Ask Again that \(stops ? "is stopped" : "fails") before a word: the old answer was on disk all the time and is back, here and in Pi's session (\(waiting), \(shape(chat.current?.messages)), \(home.saved("edit")))")
            chat.problem = nil
        }
        // Older versions left the replaced question in Pi's session.
        let first = asked("Geheime Frage", 60), second = asked("Geheime Frage", 30)
        session([first, answered("Alt A"), second, answered("Alt B")], id: "edit", to: file)
        show([second, answered("Alt B")], in: chat)
        chat.piSender = { _, _, emit in emit(.textDelta("Neu")) }
        chat.edit(second); chat.draft = "Andere Frage"; chat.send()
        await ended(chat)
        chat.store.flush()
        check(!home.text(file).contains("Geheime Frage"), "a question asked again with an older version and then edited: Pi has forgotten both of them")
    }

    private static func askingAgainOnline(_ check: (Bool, String) -> Void) async {
        let settings = SettingsModel.shared, saved = (settings.inferenceSettings, settings.activeDestination), home = home("online"), chat = await home.chat()
        defer { settings.showForSnapshot(saved.0, destination: saved.1) }
        /// Reviews open no window here.
        func open(_ act: () -> Void) { chat.startForCheck = { _, _, _ in }; act(); chat.startForCheck = nil }
        var question = asked("Was steht drin?", 60)
        question.files = ["/tmp/made-up.txt"]
        let old = [question, answered("Gute Antwort")]
        show(old, in: chat)
        settings.showForSnapshot(KeyboardChecks.online)
        chat.draft = "Entwurf"
        open { chat.retry() }
        let opened = chat.review != nil
        chat.dismissReview()
        chat.save("edit"); chat.store.flush()
        check(opened && chat.current?.messages == old && home.saved("edit") == shape(old) && chat.editScope?.index == 0, "Ask Again for an online AI, cancelled in the review: the old answer is still there, and the question waits as an edit (\(opened), \(shape(chat.current?.messages)))")
        chat.cancelEdit()
        check(chat.draft == "Entwurf", "and what stood in the message field is back after it (“\(chat.draft)”)")

        // Approved, failed, approved once more.
        chat.newConversation()
        chat.composer = ShareComposer(text: "Was heißt das?", context: QuestionContext(quotes: ["Eine Textstelle"]))
        chat.piSender = { _, _, _ in throw PiSession.Failure.model("Kaputt") }
        open { chat.send() }
        chat.approveReview()
        await ended(chat)
        let failed = shape(chat.current?.messages)
        chat.piSender = { _, _, emit in emit(.textDelta("Gut.")) }
        open { chat.retry() }
        chat.approveReview()
        await ended(chat)
        check(failed == ["Was heißt das?", "!"] && shape(chat.current?.messages) == ["Was heißt das?", "Gut."] && chat.composer.isEmpty, "an approved question that failed and then went out: its words are not in the message field once more (\(failed), \(shape(chat.current?.messages)), “\(chat.draft)”)")
    }

    private static func toldAgain(_ check: (Bool, String) -> Void) async {
        let chat = await home("told").chat(), answer = answered("Hier:\n\n- [ ] Zählerstand ablesen\n- [ ] Miete zahlen")
        show([asked("Liste?", 60), answer], in: chat)
        chat.tick(0, done: true, in: answer.id)
        chat.undoneNotes["edit"] = ["Reminder Rechnung"]
        var told: [[Bool]] = []
        chat.piSender = { question, _, emit in
            if case .local(let prompt) = question.outgoing { told.append(["changed your answer in place", "pressed Undo"].map(prompt.contains)) }
            emit(.textDelta("Antwort"))
        }
        chat.draft = "Mach weiter"; chat.send()
        await ended(chat)
        if let question = chat.current?.messages.last(where: { $0.role == .user }) { chat.edit(question); chat.draft = "Mach kürzer"; chat.send() }
        await ended(chat)
        chat.retry(confirmed: true)
        await ended(chat)
        chat.draft = "Und jetzt?"; chat.send()
        await ended(chat)
        check(told == [[true, true], [true, true], [true, true], [false, false]], "a tick and an Undo are told again when the question that told Pi of them is edited or asked again, and not after that (\(told))")
    }

    private static func afterStop(_ check: (Bool, String) -> Void) async {
        let chat = await home("stop").chat(), old = [asked("Alt", 60), answered("Alte Antwort"), asked("Alt 2", 30), answered("Alte Antwort 2")]
        show(old, in: chat)
        chat.piSender = { _, _, emit in chat.stop(); emit(.textDelta("Ein")) }
        chat.edit(old[0]); chat.draft = "Neu"; chat.send()
        await ended(chat)
        check(chat.current?.messages == old, "Stop before the first word, with one word still on its way: the old turns are back (\(shape(chat.current?.messages)))")
        // A word of an answer that has ended, while the next one is starting.
        var late: ((PiRPCEvent) -> Void)?
        chat.piSender = { _, _, emit in late = emit; emit(.textDelta("Eins")) }
        chat.composer = ShareComposer(text: "Frage eins"); chat.send()
        await ended(chat)
        chat.piSender = { _, _, emit in late?(.textDelta("Spät")); emit(.textDelta("Zwei")) }
        chat.draft = "Frage zwei"; chat.send()
        await ended(chat)
        check(shape(chat.current?.messages).suffix(4) == ["Frage eins", "Eins", "Frage zwei", "Zwei"], "a word of an answer that has ended is in no other one (\(shape(chat.current?.messages).suffix(4)))")
    }

    /// An edit that waited for another answer goes out while the person is in another conversation.
    private static func elsewhere(_ check: (Bool, String) -> Void) async {
        for fails in [false, true] {
            let chat = await home("elsewhere-\(fails)").chat(), old = [asked("Alt", 60), answered("Alte Antwort")]
            chat.conversations = [Conversation(id: "a", title: "A", updated: Date(), messages: old), Conversation(id: "b", title: "B", updated: Date(), messages: [asked("x", 9), answered("y")])]
            chat.currentID = "a"
            chat.draft = "Mein langer Entwurf"
            chat.edit(old[0]); chat.draft = "Neue Frage"
            var waits = true, asks: [String] = []
            chat.piSender = { question, _, emit in
                asks.append(question.conversation)
                if fails, question.conversation == "a" { throw PiSession.Failure.model("Kaputt") }
                emit(.textDelta("ok"))
                while waits { try? await Task.sleep(for: .milliseconds(5)) }
            }
            chat.select("b"); chat.draft = "B fragt"; chat.send()
            for _ in 0..<200 where asks.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
            chat.select("a"); chat.send()
            let queued = chat.queuedHere != nil
            chat.select("b")
            waits = false
            for _ in 0..<400 where asks.count < 2 || chat.isAnswering { try? await Task.sleep(for: .milliseconds(5)) }
            let here = chat.problem
            chat.select("a")
            let field = chat.draft, scope = chat.editScope?.index, problem = chat.problem
            if fails { chat.cancelEdit() }
            check(queued && asks == ["b", "a"] && here == nil && chat.draft == "Mein langer Entwurf" && (!fails || field == "Neue Frage" && scope == 0 && problem == "Kaputt" && chat.current?.messages == old),
                  "a waiting edit that \(fails ? "fails" : "goes out") while the person is elsewhere keeps what stood in the field before (“\(field)”, “\(chat.draft)”, \(problem ?? "-"))")
        }
    }

    /// The island opens another conversation while an edit waits in this one.
    private static func openedFromTheIsland(_ check: (Bool, String) -> Void) async {
        let chat = await home("island").chat(), old = [asked("Alt", 60), answered("Alte Antwort")]
        chat.conversations = [Conversation(id: "a", title: "A", updated: Date(), messages: old), Conversation(id: "b", title: "B", updated: Date(), messages: [asked("x", 9), answered("y")])]
        chat.currentID = "a"
        chat.draft = "Mein langer Entwurf"
        chat.edit(old[0]); chat.draft = "Neue Frage"
        chat.select("b", carryingIslandDraft: true)
        let there = (chat.draft, chat.editing)
        chat.select("a", carryingIslandDraft: true)
        let edit = (chat.draft, chat.editScope?.index)
        chat.cancelEdit()
        check(there == ("", nil) && edit == ("Neue Frage", 0) && chat.draft == "Mein langer Entwurf", "opening another conversation from the island leaves an edit and what stood there before it in its own (“\(there.0)”, “\(edit.0)”, “\(chat.draft)”)")
    }

    /// Asked again while Undo still runs: what it undid stays undone, also when the old answer comes back.
    private static func undoing(_ check: (Bool, String) -> Void) async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pippa-undo-again-\(UUID().uuidString)", isDirectory: true), base = PippaMCPService.baseHost
        defer { try? FileManager.default.removeItem(at: folder); PippaMCPService.baseHost = base }
        guard let journal = try? Executor(baseDirectory: folder) else { return check(false, "a run journal opens in a temporary folder") }
        PippaMCPService.baseHost = {
            var host = PippaMCPHost.demo()
            host.reminderJournal = journal
            host.runRecipes["check.kind"] = { _ in try? await Task.sleep(for: .milliseconds(200)); return .undone }
            return host
        }
        let run = UUID()
        let rows = (try? await journal.planRunActions(run: run, [RunActionDraft(tool: "move_files", object: RunObject(kind: "check.kind", fields: [:]), label: "Brief.pdf")], dispatched: true)) ?? []
        _ = try? await journal.completeRunActions(rows.map { RunActionResult(id: $0.id, verified: true) })
        let chat = await home("undoing").chat()
        var answer = answered("Verschoben.")
        answer.run = RunSummary(run: run, changes: 1, checked: 1, undoable: 1)
        show([asked("Verschieb den Brief", 60), answer], in: chat)
        chat.piSender = { _, _, _ in
            while !chat.undoing.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
            throw PiSession.Failure.model("Kaputt")
        }
        chat.undoRun(in: answer.id)
        let runs = !chat.undoing.isEmpty
        chat.retry(confirmed: true)
        await ended(chat)
        chat.store.flush()
        let now = chat.current?.messages.last
        check(runs && now?.id == answer.id && now?.run?.undone == 1 && now?.run?.undoable == 0, "Ask Again during Undo: the old answer that comes back says that its change was undone (\(String(describing: now?.run)))")
    }

    private static func stillInReminders(_ check: (Bool, String) -> Void) async {
        let chat = ChatModel.shared, pi = chat.piSender, deadline = deadlineForTurns
        Snapshots.reset()
        defer { chat.piSender = pi; chat.composer = ShareComposer(); chat.offeredSteps = nil; Snapshots.reset() }
        for name in [nil, "Rechnung (fällig Mo., 15. Nov.)"] {
            var letter = answered("Du musst die Rechnung bis zum \(deadline) zahlen."), made = answered("Erledigt.")
            letter.checkedDates = [deadline]
            made.receipts = name.map { [PippaMCPWriteReceipt(action: "reminderAdd", outcome: "done", name: $0)] } ?? []
            let old = [asked("Was steht im Brief?", 90), letter, asked("Erinnere mich", 60), made]
            chat.showSample([Conversation(id: "check", title: "Check", updated: Date(), messages: old)], current: "check", answering: false)
            chat.piSender = { _, _, emit in
                emit(.toolStarted(id: "1", name: "read_document", arguments: "{}"))
                emit(.toolEnded(id: "1", name: "read_document", isError: false, result: "Zahlbar bis zum \(deadline)"))
                emit(.textDelta("Du musst die Rechnung bis zum \(deadline) zahlen."))
            }
            chat.edit(old[2]); chat.draft = "Bis wann noch mal?"; chat.send()
            await ended(chat)
            let offered = chat.current?.messages.last.map { chat.nextSteps(under: $0.id).filter { $0.kind == .reminder }.map(\.title) } ?? []
            check(offered.isEmpty == (name != nil), name == nil ? "after an edit a deadline offers a reminder as before (\(offered))" : "a reminder made in a turn that was replaced since is still in Reminders, so it is not offered again (\(offered))")
        }
    }

    /// Which of Pi's sessions the next launch goes on with: never one older than what the window shows.
    private static func newestSession(_ check: (Bool, String) -> Void) async {
        let home = home("full"), chat = await home.chat(), old = [asked("Alte Frage", 60), answered("Alte Antwort")], files = FileManager.default
        let file = home.sessions.appendingPathComponent("2026_edit.jsonl")
        session(old, id: "edit", to: file)
        show(old, in: chat)
        chat.piSender = { _, _, emit in
            // The disk refuses just the save that would let the old session go.
            try? files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: home.conversations.path)
            emit(.textDelta("Zwei"))
            chat.store.flush()
            try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: home.conversations.path)
            session([asked("Frage zwei", 0), answered("Zwei")], id: "edit", to: file)
        }
        chat.edit(old[0]); chat.draft = "Frage zwei"; chat.send()
        await ended(chat)
        chat.piSender = { _, _, emit in session([asked("Frage drei", 0), answered("Drei")], id: "edit", to: file); emit(.textDelta("Drei")) }
        if let second = chat.current?.messages.first { chat.edit(second); chat.draft = "Frage drei"; chat.send() }
        await ended(chat)
        chat.store.flush()
        let next = await home.launch()
        check(shape(next.conversations.first?.messages) == ["Frage drei", "Drei"] && home.text(file).contains("Frage drei") && !home.text(file).contains("Alte Frage") && home.names(home.held).isEmpty,
              "one save failed, then another edit, then a new launch: Pi goes on with the turn that is shown (\(shape(next.conversations.first?.messages)))")

        // The old session could not be moved back, and the conversation went on without it.
        let apart = Self.home("apart"), again = await apart.chat(), current = apart.sessions.appendingPathComponent("2027_edit.jsonl")
        session(old, id: "edit", to: apart.sessions.appendingPathComponent("2026_edit.jsonl"))
        show(old, in: again)
        _ = await again.store.holdSessions(of: "edit", before: old[0].id, asked: old[0].asked!, text: old[0].text, shownBefore: 0)
        try? await Task.sleep(for: .milliseconds(20))
        let since = [asked("Danach", 0), answered("Neueres")]
        session(since, id: "edit", to: current)
        show(old + since, in: again)
        _ = await apart.launch()
        check(apart.text(current).contains("Neueres") && !apart.names(apart.sessions).contains("2026_edit.jsonl") && apart.names(apart.bin) == ["2026_edit.jsonl"],
              "a session kept aside from before later questions does not take their place; it is in the Trash (\(apart.names(apart.sessions)), \(apart.names(apart.bin)))")
    }

    /// What a step takes from a letter goes along as a chip, so an online AI chosen after the click gets it only through the review.
    private static func onlyThroughReview(_ check: (Bool, String) -> Void) async {
        let settings = SettingsModel.shared, saved = (settings.inferenceSettings, settings.activeDestination), chat = ChatModel.shared, pi = chat.piSender
        Snapshots.reset()
        defer { chat.piSender = pi; settings.showForSnapshot(saved.0, destination: saved.1); Snapshots.reset() }
        for asksAgain in [false, true] {
            settings.showForSnapshot(InferenceSettings())
            var letter = answered("Du musst die Nachzahlung an Frau Beispiel bis zum \(deadlineForTurns) überweisen.")
            letter.checkedDates = [deadlineForTurns]
            chat.showSample([Conversation(id: "check", title: "Check", updated: Date(), messages: [asked("Was steht im Brief?", 90), letter])], current: "check", answering: false)
            chat.offerNextSteps(in: "check")
            var sent: [PiSession.Outgoing] = []
            chat.piSender = { question, _, emit in sent.append(question.outgoing); emit(.textDelta("Erledigt.")) }
            if let step = chat.nextSteps(under: letter.id).first { chat.take(step) }
            let words = chat.draft, chips = chat.along.quotes
            if asksAgain { chat.send(); await ended(chat); sent = [] }
            settings.showForSnapshot(KeyboardChecks.online)
            chat.startForCheck = { sent.append($2) }
            if asksAgain { chat.retry() } else { chat.send() }
            check(!words.contains("Beispiel") && words.contains(deadlineForTurns) && chips == [letter.text] && sent.isEmpty && chat.review?.plan.pieces.contains { $0.text.contains("Frau Beispiel") } == true,
                  "a reminder step, then \(asksAgain ? "Ask Again" : "Send") with an online AI chosen since: the letter's sentence is a chip and goes only through the review (“\(words)”, \(chips), sent \(sent))")
            chat.startForCheck = nil; chat.dismissReview(); chat.composer = ShareComposer(); chat.problem = nil; chat.offeredSteps = nil
        }
    }
}
