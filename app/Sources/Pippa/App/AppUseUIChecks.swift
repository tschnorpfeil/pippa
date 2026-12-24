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
        check(AppUseWords.accessibilityWhy(on: false) == T("Reads text in the open app when you ask. Never clicks, types, or reads passwords.", table: "Settings")
              && AppUseWords.accessibilityWhy(on: true) != AppUseWords.accessibilityWhy(on: false)
              && AppUseWords.permissionsFooter(on: true) != AppUseWords.permissionsFooter(on: false),
              "\"Never clicks, types\" stays for people who leave the switch off and goes for those who turn it on")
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
        let card = AppUseCard(title: "Fill in?", message: "Text field: “Strom”\n\nText: 64,20", decline: "No", allow: "Once", standing: "Allow in Numbers for this answer")
        var single = card
        single.standing = nil
        func answer(_ card: AppUseCard, _ response: PiUIResponse) async -> (AppUseAnswer, PiUIRequest?) {
            let asked = Task { await AppUseWiring.confirm(card, asksForAccess: true) }
            for _ in 0..<50 where approvals.questions.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
            let request = approvals.questions.first?.request
            if let id = approvals.questions.first?.id { approvals.answer(id, response) }
            return (await asked.value, request)
        }
        let yes = await answer(card, .confirmed(true)), no = await answer(card, .confirmed(false)), long = await answer(card, .value("Allow in Numbers for this answer"))
        let gone = await answer(card, .cancelled), forged = await answer(single, .value("Allow in Numbers for this answer"))
        let given: [AppUseAnswer] = [yes.0, no.0, long.0, gone.0, forged.0]
        let offered = [yes.1, forged.1].map { $0.flatMap(Confirmations.standingLabel) }
        check(given == [.once, .no, .forThisAnswer, .no, .no] && offered == [card.standing, nil],
              "the card answers no, once or for this answer; the longer yes only where the card offers it")
        let alert = NSAlert()
        if let request = yes.1 {
            _ = Confirmations.addConfirmButtons(alert, request)
            check(alert.buttons.first?.title == "No" && alert.buttons.first?.keyEquivalent == "\r" && alert.buttons.dropFirst().allSatisfy { $0.keyEquivalent.isEmpty },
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
        overlay.show(AppUseMoment(phase: .looking, app: app))
        let free = await overlay.admit(app, answered: false)
        overlay.personUsesApp()
        let waits = Task { await overlay.admit(app, answered: false) }
        try? await Task.sleep(for: .milliseconds(30))
        let paused = overlay.paused
        overlay.proceed()
        let went = await waits.value
        overlay.personUsesApp()
        let answered = await overlay.admit(app, answered: true)
        overlay.personUsesApp()
        let stops = Task { await overlay.admit(app, answered: false) }
        try? await Task.sleep(for: .milliseconds(30))
        overlay.end()
        let stopped = await stops.value
        check(free == .go && paused && went == .go && answered == .go && stopped == .stopped && overlay.moment == nil && !overlay.paused,
              "the person's own hand in the app pauses her until Continue; a yes to the step counts as one; the end of the answer stops her")
        overlay.isAnswering = { false }
        overlay.show(AppUseMoment(phase: .acting, app: app))
        let late = await overlay.admit(app, answered: true)
        check(late == .stopped && overlay.moment == nil, "outside a running answer nothing is shown and no step starts")
        let frame = AppUseOverlayPanel(AppUseFrame(), clicks: false), line = AppUseOverlayPanel(AppUsePill(presenter: overlay), clicks: true)
        check([frame, line].allSatisfy { !$0.canBecomeKey && !$0.canBecomeMain && $0.styleMask.contains(.nonactivatingPanel) } && frame.ignoresMouseEvents && !line.ignoresMouseEvents,
              "the frame lets clicks through, and neither window can take the keyboard")
        let typed = AppUseWords.sentence(.init(phase: .acting, app: app, kind: .set, role: .textField, label: "Strom"), paused: false)
        check(typed.contains("Strom") && AppUseWords.sentence(.init(phase: .done, app: app), paused: true).contains("Numbers"), "the line names the field she fills in, and says that she waits")
        return failures == 0 ? 0 : 1
    }
}
