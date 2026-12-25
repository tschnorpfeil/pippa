import AppKit
import PiRPC
import PippaCore

/// Also run by `Pippa --check-approvals`: the app's side of `app_use` with the invented app. No window is shown, no event
/// is watched and no other app is asked anything.
@MainActor
enum AppUseUIChecks {
    static func run() async -> Int32 {
        var failures = 0
        func check(_ ok: Bool, _ name: String) {
            print("\(ok ? "PASS" : "FAIL") \(name)")
            if !ok { failures += 1 }
        }

        // The switch: off, also for settings saved before it existed, and part of the launch key.
        let old = try? JSONDecoder().decode(InferenceSettings.self, from: Data(#"{"policy":"localOnly"}"#.utf8))
        let saved = (try? JSONEncoder().encode(InferenceSettings(appUse: true))).flatMap { try? JSONDecoder().decode(InferenceSettings.self, from: $0) }
        check(old?.appUse == false && InferenceSettings().appUse == false && saved?.appUse == true, "using other apps is off until the person turns it on")
        let model = PiModelSelection(providerID: "fixture", modelID: "m", providerName: "Fixture")
        let recipient = ShareDestination(model, recipient: "account")
        func route(_ key: String) -> PiSession.LaunchRoute { PiSession.LaunchRoute(key: key) }
        let off = route("local").with(.init()), on = route("local").with(.init(), apps: true)
        let trusted = route("pi").online(recipient, .init(), rules: SourceSharing(), macAccess: .init(), apps: true)
        let restricted = route("pi").online(recipient, .init(), rules: SourceSharing(), apps: true)
        let unverified = route("pi").online(ShareDestination(model), .init(), rules: SourceSharing(), macAccess: .init(), apps: true)
        check(!off.capabilities.apps && on.capabilities.apps && trusted.capabilities.apps && !restricted.capabilities.apps && !unverified.capabilities.apps
              && on.key != off.key && restricted.key == route("pi").online(recipient, .init(), rules: SourceSharing()).key,
              "app_use goes to the AI on this Mac or an online AI with Mac access, and a changed switch starts Pi afresh")
        check(PippaMCPService.currentHost.appUse == nil, "the app's host has no app layer until a server starts for a Pi that may use apps")

        // The words.
        check(AppUseWords.accessibilityWhy(on: false) == T("Reads text in the open app when you ask. Changes selected text only when you press Replace. Never reads passwords.", table: "Settings")
              && AppUseWords.accessibilityWhy(on: true) != AppUseWords.accessibilityWhy(on: false)
              && AppUseWords.permissionsFooter(on: true) != AppUseWords.permissionsFooter(on: false),
              "what Pippa does with Accessibility is told anew only to people who turn the switch on")
        let labels = AppStepKind.allCases.map { AppUseWords.step(["action": "act", "do": $0.rawValue, "ref": "@a3", "text": "geheim 4711"], app: "Numbers") }
        check(Set(labels).count == labels.count && labels.allSatisfy { $0.contains("Numbers") && !$0.contains("4711") && !$0.contains("@a") }
              && AppUseWords.step(["action": "see", "app": "Numbers"], app: nil) == T("Looking at %@", table: "Computer", "Numbers")
              && !AppUseWords.step([:], app: nil).isEmpty,
              "each step has its own label with the app, never the typed text or a ref")
        let only = RunReceiptRow.title(RunSummary(run: UUID(), appSteps: 3)), mixed = RunReceiptRow.title(RunSummary(run: UUID(), changes: 1, checked: 1, undoable: 1, appSteps: 2, appUnclear: 1))
        check(only == T("%lld steps in other apps", table: "Computer", 3) && mixed.contains(T("1 change saved", table: "App"))
              && mixed.contains(T("%lld steps in other apps", table: "Computer", 2)) && mixed.contains(T("1 step needs checking", table: "Computer")),
              "steps in other apps are counted in the receipt, never called saved")

        // The question card: no, once, and for this answer.
        let approvals = Approvals.shared, presenter = "app-use-check"
        approvals.cancelAll()
        approvals.present(presenter)
        defer { approvals.dismiss(presenter) }
        let card = AppUseCard(title: "Fill in?", message: "Text field: “Strom”\n\nText: 64,20", allow: "Only Look", standing: "Allow in Numbers for This Answer")
        var single = card
        single.standing = nil
        func answer(_ card: AppUseCard, _ response: PiUIResponse) async -> (AppUseAnswer, PiUIRequest?) {
            let asked = Task { await AppUseWiring.confirm(card, asksForAccess: true) }
            for _ in 0..<50 where approvals.questions.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
            let request = approvals.questions.first?.request
            if let id = approvals.questions.first?.id { approvals.answer(id, response) }
            return (await asked.value, request)
        }
        let yes = await answer(card, .confirmed(true)), no = await answer(card, .confirmed(false)), long = await answer(card, .value("Allow in Numbers for This Answer"))
        let gone = await answer(card, .cancelled), forged = await answer(single, .value("Allow in Numbers for This Answer"))
        let given: [AppUseAnswer] = [yes.0, no.0, long.0, gone.0, forged.0]
        let offered = [yes.1, forged.1].map { $0.flatMap(Confirmations.standingLabel) }
        check(given == [.once, .no, .forThisAnswer, .no, .no] && offered == [card.standing, nil],
              "the card answers no, once or for this answer; the longer yes only where the card offers it")
        let alert = NSAlert()
        if let request = yes.1 {
            _ = Confirmations.addConfirmButtons(alert, request)
            check(alert.buttons.map(\.title).prefix(2) == [T("Don’t Allow", table: "App"), "Only Look"] && alert.buttons.first?.keyEquivalent == "\r" && alert.buttons.dropFirst().allSatisfy { $0.keyEquivalent.isEmpty },
                  "Return never allows a step, also in the alert")
            let record = AnsweredQuestion.from(.init(id: "q", request: request, conversationID: nil, asked: Date()), response: .value(card.standing ?? ""))
            check(record.detail == "Text field: “Strom”" && !(record.detail ?? "").contains("64,20"), "the conversation keeps which field was asked about, not the typed text")
        }
        let interaction = PiSession.shared.interaction
        final class Count: @unchecked Sendable { var value = 0 }
        let declined = Count()
        PiSession.shared.interaction = .headless { _ in declined.value += 1 }
        let headless = await AppUseWiring.confirm(card, asksForAccess: false)
        PiSession.shared.interaction = interaction
        check(headless == .no && declined.value == 1, "without a person at the Mac the answer is no")

        // The person first: their hand in the app pauses her, Continue and Stop are theirs.
        let overlay = AppUsePresenter.shared, app = DemoAppOperator.numbers
        overlay.end()
        overlay.isLive = false
        overlay.isAnswering = { true }
        defer { overlay.end(); overlay.isLive = true; overlay.isAnswering = { PippaMCPService.isTurnLive } }
        let gate = AppUsePresenter.gate
        overlay.show(AppUseMoment(phase: .looking, app: app))
        let before = gate.standing
        let free = await overlay.admit(app, answered: false)
        let open = gate.standing
        overlay.personUsesApp()
        let taken = gate.standing
        let waits = Task { await overlay.admit(app, answered: false) }
        try? await Task.sleep(for: .milliseconds(30))
        let paused = overlay.paused
        overlay.proceed()
        let went = await waits.value, again = gate.standing
        overlay.personUsesApp()
        let answered = await overlay.admit(app, answered: true)
        overlay.personUsesApp()
        let stops = Task { await overlay.admit(app, answered: false) }
        try? await Task.sleep(for: .milliseconds(30))
        overlay.end()
        let stopped = await stops.value
        check(free == .go && paused && went == .go && answered == .go && stopped == .stopped && overlay.moment == nil && !overlay.paused,
              "the person's own hand in the app pauses her until Continue; a yes to the step counts as one; the end of the answer stops her")
        check(before == .stopped && open == .go && taken == .paused && again == .go && gate.standing == .stopped,
              "a step under way is let through only between a yes and the person's own hand, Stop or the end")

        // The frame: with the app's window, and away with it.
        let place = CGRect(x: 420, y: 240, width: 180, height: 22), window = AppUseWindow(number: 7, pid: app.pid, bounds: CGRect(x: 100, y: 100, width: 800, height: 600))
        var shown = [window]
        overlay.windows = { shown }
        overlay.show(AppUseMoment(phase: .acting, app: app, kind: .set, label: "Strom", frame: place))
        let first = overlay.element
        shown[0].bounds.origin.x += 60
        overlay.follow()
        let moved = overlay.element
        shown = []
        overlay.follow()
        let closed = overlay.element
        shown = [AppUseWindow(number: 7, pid: app.pid, bounds: window.bounds.offsetBy(dx: 60, dy: 0))]
        overlay.follow()
        check(first == place && moved == place.offsetBy(dx: 60, dy: 0) && closed == nil && overlay.element == moved, "the frame goes with its window, goes away with it and comes back with it")
        overlay.end()
        overlay.windows = AppUseWindow.onScreen

        // The limit for steps: why she stopped, and Continue in the same session.
        let chat = ChatModel(), entry = #"{"v":1,"tool":"mcp__pippa__app_use","steps":60}"#, scope = PiSession.shared.answerScope
        defer { PiSession.shared.answerScope = scope }
        func stop(_ destination: String?, shared: [String]? = nil, entry: String) -> ChatMessage? {
            chat.replaceForSnapshot([Conversation(id: "s", title: "Haushalt", updated: Date(), messages: [
                ChatMessage(role: .user, text: "Trag alles ein", destination: destination, shared: shared), ChatMessage(role: .assistant, text: "12 Felder sind ausgefüllt.", destination: destination)])], current: "s", answering: true)
            chat.apply(.notice(entry, kind: "pippa-loop-stop"), in: "s")
            return chat.conversations.first?.messages.last
        }
        PiSession.shared.answerScope = "account-a"
        let local = stop(nil, entry: entry), localGoesOn = ChatModel.resumable(chat.conversations.first?.messages ?? [], now: Date(), scope: ChatModel.localScope)
        let online = stop("OpenAI", entry: entry), approved = stop("OpenAI", shared: ["Mail"], entry: entry), other = stop(nil, entry: #"{"v":1,"tool":"bash","searched":false,"files":[]}"#)
        check(local?.error?.contains("60") == true && localGoesOn && local?.stepLimit == 60 && local.map(chat.offersResume) == true && online?.resumeScope == "account-a"
              && approved?.error == nil && other?.error == nil && other?.resumeAfter == nil,
              "at the limit for steps the chat says why she stopped and offers Continue at once; other brakes stay as they were")
        // Continue after the switch was turned off: Pi has no tool to look with.
        check(ChatModel.stepResumePrompt(apps: true).contains(" see") && !ChatModel.stepResumePrompt(apps: false).contains(" see"), "Continue sends her back to the app only while the switch is on")

        // The line says what is true: gone while she uses another tool or writes, and what the person did meanwhile still counts.
        chat.replaceForSnapshot([Conversation(id: "s", title: "Haushalt", updated: Date(), messages: [ChatMessage(role: .user, text: "Trag alles ein"), ChatMessage(role: .assistant, text: "")])], current: "s", answering: true)
        func tool(_ name: String) { chat.apply(.toolStarted(id: name, name: "mcp__pippa__" + name, arguments: "{}"), in: "s") }
        overlay.show(AppUseMoment(phase: .acting, app: app))
        tool("browse")
        let during = overlay.moment != nil
        overlay.show(AppUseMoment(phase: .done, app: app))
        tool("app_use")
        let same = overlay.moment != nil
        tool("browse")
        let away = overlay.moment == nil
        overlay.personUsesApp()
        let quiet = overlay.moment == nil && overlay.paused
        overlay.show(AppUseMoment(phase: .looking, app: app))
        let look = Task { await overlay.admit(app, answered: false) }
        try? await Task.sleep(for: .milliseconds(30))
        let waiting = overlay.moment != nil && overlay.paused
        overlay.proceed()
        let looks = await look.value
        check(during && same && away && quiet && waiting && looks == .go, "the line stands while she uses the app, goes with another tool, and a pause outlives it")
        overlay.show(AppUseMoment(phase: .done, app: app))
        chat.apply(.textDelta("Ich"), in: "s")
        check(overlay.moment == nil, "the line goes as soon as she writes")

        // Esc is hers only in the app she uses, and only while the line stands there. Elsewhere it belongs to that app.
        var ended: [Bool] = []
        for (front, phase) in [(app.pid + 1, .acting), (app.pid, .acting), (app.pid, nil)] as [(pid_t, AppUseMoment.Phase?)] {
            overlay.end()
            overlay.frontmost = { front }
            overlay.show(AppUseMoment(phase: phase ?? .done, app: app))
            if phase == nil { overlay.rest() }
            _ = await overlay.admit(app, answered: true)
            overlay.observed(escape: true, key: true)
            ended.append(gate.standing == .stopped)
        }
        overlay.frontmost = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
        check(ended == [false, true, false], "Esc stops her only in the app she uses, and only while the line says so (\(ended))")
        overlay.end()

        // Replacing an answer with steps in other apps: said before, for an edit and for Ask Again.
        for steps in [nil, 2] {
            var answer = ChatMessage(role: .assistant, text: "Eingetragen."), question = ChatMessage(role: .user, text: "Trag alles ein")
            question.asked = Date()
            answer.run = RunSummary(run: UUID(), appSteps: steps)
            chat.replaceForSnapshot([Conversation(id: "s", title: "Haushalt", updated: Date(), messages: [question, answer])], current: "s", answering: false)
            chat.edit(question)
            let notice = chat.editScope.map(EditNotice.text) ?? ""
            chat.cancelEdit()
            chat.startForCheck = { _, _, _ in }
            let asks = chat.asksBeforeRetry(answer, in: "s")
            chat.startForCheck = nil
            check(notice.contains(AppUseWords.stays) == (steps != nil) && asks == (steps != nil) && chat.retryQuestion?.keepsSteps == (steps == nil ? nil : true) && chat.retryQuestion?.loses.isEmpty != false,
                  steps == nil ? "an answer without steps in other apps says nothing about them" : "before an edit or Ask Again replaces steps in other apps, Pippa says that they stay and may happen again")
            chat.retryQuestion = nil
        }

        await stoppedInAStep(chat, check)
        overlay.end()

        chat.replaceForSnapshot([], current: nil, answering: false)
        overlay.isAnswering = { false }
        overlay.show(AppUseMoment(phase: .acting, app: app))
        let late = await overlay.admit(app, answered: true)
        check(late == .stopped && overlay.moment == nil, "outside a running answer nothing is shown and no step starts")
        let frame = AppUseOverlayPanel(AppUseFrame(), clicks: false), line = AppUseOverlayPanel(AppUsePill(presenter: overlay), clicks: true)
        check([frame, line].allSatisfy { !$0.canBecomeKey && !$0.canBecomeMain && $0.styleMask.contains(.nonactivatingPanel) } && frame.ignoresMouseEvents && !line.ignoresMouseEvents,
              "the frame lets clicks through, and neither window can take the keyboard")
        let typed = AppUseWords.sentence(.init(phase: .acting, app: app, kind: .set, label: "Strom"), paused: false)
        check(typed.contains("Strom") && AppUseWords.sentence(.init(phase: .done, app: app), paused: true).contains("Numbers"), "the line names the field she fills in, and says that she waits")
        return failures == 0 ? 0 : 1
    }

    /// Stop does not wait for a step that already reached the other app. Its receipt says so only until the step is done.
    private static func stoppedInAStep(_ chat: ChatModel, _ check: (Bool, String) -> Void) async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pippa-app-use-stop-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        guard let journal = try? Executor(baseDirectory: folder) else { return check(false, "a run journal opens in a temporary folder") }
        let original = PippaMCPService.baseHost
        PippaMCPService.baseHost = { var host = PippaMCPHost.demo(); host.reminderJournal = journal; return host }
        defer { PippaMCPService.baseHost = original }
        let app = DemoAppOperator(), goesOn = DispatchSemaphore(value: 0)
        var host = PippaMCPService.currentHost
        host.appUse = app; host.appUseAllowed = { true }; host.appUseWaits = [.zero]; host.confirmAppUse = { _ in .forThisAnswer }
        app.onStep { _, _, _ in goesOn.wait() }
        let tools = host, sender = chat.piSender
        defer { chat.piSender = sender }
        chat.piSender = { _, _, _ in
            let turn = PippaMCPTurn()
            PippaMCPService.begin(turn)
            defer { PippaMCPService.end(turn) }
            let tool = PippaMCPAppUseTool(host: tools, context: PippaMCPTools(host: tools).captureRequest())
            let seen = await tool.call(["action": "see", "app": DemoAppOperator.numbers.name]).text
            let field = seen.components(separatedBy: "\"").first { $0.hasPrefix("@a") && $0.contains("Strom") }.map { String($0.prefix { $0 != " " }) } ?? ""
            Task.detached { _ = await tool.call(["action": "act", "do": "set", "ref": field, "text": "64,20"]) }
            for _ in 0..<200 where app.steps.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
            chat.stopActiveWork()
        }
        chat.draft = "Trag Strom ein"
        chat.send()
        for _ in 0..<400 where chat.isAnswering { try? await Task.sleep(for: .milliseconds(5)) }
        var steps: RunSummary? { chat.current?.messages.last?.run }
        let during = steps
        goesOn.signal()
        for _ in 0..<200 where steps?.appUnclear != nil { try? await Task.sleep(for: .milliseconds(5)) }
        check(during?.appSteps == 1 && during?.appUnclear == 1 && steps?.appSteps == 1 && steps?.appUnclear == nil,
              "a step under way when the person presses Stop needs checking only until it is done (\(during?.appUnclear ?? 0), \(steps?.appUnclear ?? 0))")
    }
}
