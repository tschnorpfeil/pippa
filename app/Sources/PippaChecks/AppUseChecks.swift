import CoreGraphics
import Foundation
import PippaCore

/// `app_use` with an invented app (`DemoAppOperator`): what is declared, what is never touched, when the person is asked,
/// what is checked again before a step, and what comes back. No real app and no Accessibility call.
func runAppUseChecks() async {
    /// The frame, the line and Stop, invented: answers what the person does and keeps what they were shown.
    final class Stage: AppUseStaging, @unchecked Sendable {
        let moments = LockedBox<[AppUseMoment]>([])
        let admission = LockedBox<AppUseAdmission>(.go)
        let answered = LockedBox<[Bool]>([])
        func show(_ moment: AppUseMoment) async { moments.mutate { $0.append(moment) } }
        func admit(_ app: AppUseApp, answered yes: Bool) async -> AppUseAdmission { answered.mutate { $0.append(yes) }; return admission.value }
    }
    /// A Vault as stream V may build it: one value, released by a yes.
    struct Vault: AppUseTextResolving {
        var value: String?
        let asked: LockedBox<[AppUseDestination]>
        func inspect(_ text: String) -> AppUseTextKind { text.contains("{{vault:") ? .secret : .plain }
        func resolve(_ text: String, for destination: AppUseDestination) async -> String? { asked.mutate { $0.append(destination) }; return value }
    }
    struct World {
        var tools: PippaMCPTools
        let app: DemoAppOperator
        let stage: Stage
        let cards: LockedBox<[AppUseCard]>
        let notes: LockedBox<[PippaMCPReadNote]>
        let turns: PippaMCPTurns
        let turn: PippaMCPTurn
        let allowed: LockedBox<Bool>
    }
    func world(_ app: DemoAppOperator = DemoAppOperator(), answer: (@Sendable (AppUseCard) -> AppUseAnswer)? = { _ in .forThisAnswer },
               journal: Executor? = nil, text: (any AppUseTextResolving)? = nil, staged: Bool = true, session: AppUseSession = AppUseSession(),
               change: (inout PippaMCPHost) -> Void = { _ in }) -> World {
        let demo = DemoIntegrations(granted: true)
        var host = PippaMCPHost(integrations: demo, sheets: DemoSheetReader(granted: true), hostData: DemoHostData(integrations: demo, now: Date()))
        let turns = PippaMCPTurns(), turn = PippaMCPTurn()
        turns.begin(turn)
        host.turns = turns; host.requireActiveWriteTurn = true
        let stage = Stage(), cards = LockedBox<[AppUseCard]>([]), notes = LockedBox<[PippaMCPReadNote]>([]), allowed = LockedBox(true)
        host.appUse = app; host.appUseSession = session; host.appUseWaits = [.zero]
        host.appUseAllowed = { allowed.value }
        if staged { host.appUseStage = stage }
        if let text { host.appUseText = text }
        if let answer { host.confirmAppUse = { card in cards.mutate { $0.append(card) }; return answer(card) } }
        host.reminderJournal = journal
        host.onRead = { note in notes.mutate { $0.append(note) } }
        change(&host)
        return World(tools: PippaMCPTools(host: host), app: app, stage: stage, cards: cards, notes: notes, turns: turns, turn: turn, allowed: allowed)
    }
    typealias Reply = (json: [String: Any], isError: Bool, text: String)
    func rpc(_ tools: PippaMCPTools, _ method: String, _ params: [String: Any]) async -> [String: Any] {
        let body = try! JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": method, "params": params])
        return await tools.handle(body).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }
    func use(_ w: World, _ arguments: [String: Any]) async -> Reply {
        let result = await rpc(w.tools, "tools/call", ["name": "app_use", "arguments": arguments])["result"] as? [String: Any] ?? [:]
        let text = ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        return ((try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:], result["isError"] as? Bool ?? true, text)
    }
    func names(_ tools: PippaMCPTools) async -> [String] {
        ((await rpc(tools, "tools/list", [:])["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
    }
    func lines(_ r: Reply, _ key: String = "elements") -> [String] { (r.json["data"] as? [String: Any])?[key] as? [String] ?? [] }
    /// The ref in front of the first line that contains `text`.
    func ref(_ r: Reply, _ text: String) -> String {
        lines(r).first { $0.hasPrefix("@") && $0.contains(text) }.map { String($0.prefix { $0 != " " }) } ?? "@a999999"
    }
    func menuRef(_ r: Reply) -> String { String(((r.json["data"] as? [String: Any])?["menus"] as? String ?? "").prefix { $0 != " " }) }
    func status(_ r: Reply) -> String { r.json["status"] as? String ?? "" }
    @discardableResult func see(_ w: World) async -> Reply { await use(w, ["action": "see", "app": "Numbers"]) }
    func act(_ w: World, _ kind: String, _ ref: String, _ text: String? = nil) async -> Reply {
        var arguments = ["action": "act", "do": kind, "ref": ref]
        arguments["text"] = text
        return await use(w, arguments)
    }
    func element(_ role: AppRole, _ name: String, inDialog: Bool = false, isDefault: Bool = false, opens: String? = nil, value: String? = nil,
                 selects: Bool = false) -> AppElement {
        AppElement(handle: AppHandle(1), role: role, name: name, value: value, opens: opens, can: [.press, .set, .pick, .key], inDialog: inDialog, isDefault: isDefault, selects: selects)
    }

    // MARK: Declared or not

    check("App use: short strict schema, external class with its own questions, smaller than browse") {
        let tool = PippaMCPAppUseTool.toolList().first ?? [:]
        let schema = tool["inputSchema"] as? [String: Any] ?? [:], properties = schema["properties"] as? [String: Any] ?? [:]
        let bytes = (try? JSONSerialization.data(withJSONObject: [tool]))?.count ?? .max
        let browse = (try? JSONSerialization.data(withJSONObject: PippaMCPBrowserTool.toolList()))?.count ?? 0
        print("  app_use: \(bytes) bytes (browse: \(browse))")
        return bytes < browse && bytes < 900 && schema["additionalProperties"] as? Bool == false && properties.keys.sorted() == ["action", "app", "do", "ref", "text"]
            && PippaActionClasses.of("app_use") == .external && PippaActionClasses.asksPerStep.contains("app_use")
            && !PippaMCPTools.toolNames.contains("app_use")
    }

    await checkAsync("App use: listed only with the switch on, never for a restricted online AI or a routine, and unknown otherwise") {
        let on = world()
        let off = world(change: { $0.appUse = nil }), routine = world(change: { $0.readOnly = true }), online = world(change: { $0.egress = PippaMCPEgress(rules: .init(), web: true) })
        let listed = await names(on.tools), without = await names(off.tools), background = await names(routine.tools), restricted = await names(online.tools)
        guard listed == PippaMCPTools.toolNames.filter(listed.contains) + ["app_use"], listed.count == PippaMCPTools.toolNames.count + 1,
              without.count == PippaMCPTools.toolNames.count, ![without, background, restricted].contains(where: { $0.contains("app_use") }) else { return false }
        for w in [off, routine, online] {
            let reply = await rpc(w.tools, "tools/call", ["name": "app_use", "arguments": ["action": "see", "app": "Numbers"]])
            guard reply["error"] != nil, w.cards.value.isEmpty, w.app.steps.isEmpty else { return false }
        }
        return true
    }

    await checkAsync("App use: turning the switch off ends it in the running answer") {
        let w = world()
        let seen = await see(w)
        w.allowed.mutate { $0 = false }
        let after = await act(w, "press", ref(seen, "Aktualisieren"))
        return !seen.isError && status(after) == "unavailable" && w.app.steps.isEmpty
    }

    await checkAsync("App use: wrong arguments fail before anyone is asked") {
        let w = world()
        let wrong: [[String: Any]] = [[:], ["action": "click"], ["action": "see", "ref": "@a1"], ["action": "act", "do": "press"], ["action": "act", "do": "press", "ref": "@e1"],
                                      ["action": "act", "do": "press", "ref": "@a1", "text": "x"], ["action": "act", "do": "set", "ref": "@a1"], ["action": "see", "x": 1],
                                      ["action": "act", "do": "press", "ref": "@a1", "x": "12", "y": "40"], ["action": "act", "do": "click", "ref": "@a1"], ["action": "see", "app": 3]]
        for arguments in wrong { guard status(await use(w, arguments)) == "invalid_arguments" else { print("  \(arguments)"); return false } }
        return w.cards.value.isEmpty && w.app.steps.isEmpty
    }

    // MARK: Never

    check("App use: apps she never uses, by identifier or by what the app says it can do") {
        func block(_ id: String, web: Bool = false, shell: Bool = false) -> AppUseRules.Block? {
            AppUseRules.block(AppUseApp(name: "X", bundleID: id, pid: 77, opensWebPages: web, runsCommands: shell))
        }
        let never: [(String, AppUseRules.Block)] = [
            ("com.apple.Terminal", .commands), ("com.googlecode.iterm2", .commands), ("com.microsoft.VSCode", .commands), ("dev.warp.Warp-Stable", .commands),
            ("com.apple.systempreferences", .settings), ("com.apple.Passwords", .passwords), ("com.1password.1password", .passwords), ("com.bitwarden.desktop", .passwords),
            ("com.apple.keychainaccess", .passwords), ("com.apple.ScriptEditor2", .automation), ("com.apple.Automator", .automation), ("com.apple.shortcuts", .automation),
            ("com.apple.finder", .finder), ("com.apple.Safari", .browser), ("com.google.Chrome", .browser), ("com.google.Chrome.canary", .browser), ("org.mozilla.firefox", .browser),
            ("company.thebrowser.Browser", .browser), (Pippa.bundleID, .pippa), (Pippa.bundleID + ".dev", .pippa), ("", .unknown)]
        for (id, expected) in never where block(id) != expected || block(id.uppercased()) != expected { print("  \(id): \(String(describing: block(id)))"); return false }
        let itself = AppUseRules.block(AppUseApp(name: "Pippa", bundleID: "org.example.renamed", pid: getpid()))
        return block("com.apple.iWork.Numbers") == nil && block("com.apple.finderlike") == nil && block("com.example.new-browser", web: true) == .browser
            && block("com.example.new-shell", shell: true) == .commands && itself == .pippa
            && AppUseRules.Block.allCases.allSatisfy { !$0.tell("X").isEmpty }
    }

    await checkAsync("App use: a blocked app is refused before a card, a look or a system prompt") {
        let terminal = AppUseApp(name: "Terminal", bundleID: "com.apple.Terminal", pid: 5)
        let fake = AppUseApp(name: "Numbers", bundleID: "com.example.fake", pid: 6, runsCommands: true)
        for app in [terminal, fake] {
            let w = world(DemoAppOperator(apps: [app], access: .notDetermined))
            let r = await use(w, ["action": "see", "app": app.name])
            guard status(r) == "blocked", (r.json["tell"] as? String)?.isEmpty == false, w.cards.value.isEmpty, w.app.prompted == 0, w.stage.moments.value.isEmpty else { return false }
        }
        // Unknown names list only apps she may use.
        let w = world(DemoAppOperator(apps: [terminal, DemoAppOperator.numbers]))
        let r = await use(w, ["action": "see", "app": "Pages"])
        return status(r) == "not_found" && r.json["open_apps"] as? [String] == ["Numbers"]
    }

    await checkAsync("App use: password fields show no value, get no ref, and nothing is ever filled in there") {
        let named = DemoAppOperator.Node(20, AppNode(role: "AXTextField", name: "TAN", value: "482913", settable: ["AXValue"]))
        var root = DemoAppOperator.budget
        root.children.append(named)
        let w = world(DemoAppOperator(root: root))
        let r = await see(w)
        guard let line = lines(r).first(where: { $0.contains("Kennwort") }), line.hasPrefix("-"), !r.text.contains("geheim"), !r.text.contains("482913") else { return false }
        // The field turns into a password field after the look.
        let field = ref(r, "Strom")
        w.app.change(4) { $0.fact.subrole = "AXSecureTextField" }
        let after = await act(w, "set", field, "12")
        return status(after) == "stale_ref" && w.app.steps.isEmpty
    }

    // MARK: Asking

    await checkAsync("App use: the first look asks; yes for this answer covers ordinary steps, and a new answer asks again") {
        let w = world()
        let first = await see(w)
        guard !first.isError, w.cards.value.count == 1, let card = w.cards.value.first, card.standing?.contains("Numbers") == true else { return false }
        let set = await act(w, "set", ref(first, "Strom"), "64,20")
        let press = await act(w, "press", ref(first, "Aktualisieren"))
        guard !set.isError, !press.isError, w.cards.value.count == 1, w.app.steps == ["set 4=64,20", "press 9"] else { return false }
        w.turns.end(w.turn)
        let next = PippaMCPTurn()
        w.turns.begin(next)
        // The old ref belongs to the old answer.
        let stale = await act(w, "press", ref(first, "Aktualisieren"))
        _ = await see(w)
        return status(stale) == "stale_ref" && w.cards.value.count == 2 && w.app.steps.count == 2
    }

    await checkAsync("App use: a yes to one step covers this step only, a no does nothing") {
        let answers = LockedBox<[AppUseAnswer]>([.once, .once, .no, .once])
        let w = world(answer: { _ in var next = AppUseAnswer.no; answers.mutate { next = $0.isEmpty ? .no : $0.removeFirst() }; return next })
        let r = await see(w)
        let one = await act(w, "set", ref(r, "Strom"), "64,20")
        let two = await act(w, "set", ref(r, "Versicherung"), "18")
        let three = await act(w, "press", ref(r, "Aktualisieren"))
        return !one.isError && status(two) == "declined" && !two.isError && !three.isError && w.cards.value.count == 4
            && w.app.steps == ["set 4=64,20", "press 9"] && w.cards.value.dropFirst().allSatisfy { $0.standing != nil } && w.stage.answered.value == [true, true]
    }

    await checkAsync("App use: Send asks every time without offering more, and a standing yes there counts once") {
        let w = world()
        let r = await see(w)
        _ = await act(w, "press", ref(r, "Senden"))
        _ = await act(w, "press", ref(r, "Senden"))
        let cards = w.cards.value.dropFirst()
        return cards.count == 2 && cards.allSatisfy { $0.standing == nil && $0.message.contains("“Senden”") } && w.app.steps == ["press 10", "press 10"]
    }

    check("App use: what asks every time — dialogs, the default button, words that send, delete or buy, no name, links, Return") {
        typealias R = AppUseRules.Reason
        func reasons(_ step: AppStep, _ element: AppElement, menu: [String] = []) -> Set<R> { AppUseRules.reasons(step, on: element, menu: menu) }
        let commits = ["Send", "Submit order", "Delete…", "Remove", "Pay now", "Buy", "Publish", "Share", "Post", "Reply All", "Forward", "Empty Trash", "Don’t Save", "Sign",
                       "Senden", "Nachricht senden", "Löschen", "Loeschen", "In den Papierkorb", "Zahlungspflichtig bestellen", "Kaufen", "Veröffentlichen", "Teilen …",
                       "Sofortüberweisung", "Jetzt zahlen", "Bezahlen", "Entfernen", "Antworten", "Verwerfen", "S\u{200B}end", "ＳＥＮＤ", "se\u{0301}nd", "Envoyer", "Eliminar"]
        for name in commits where !reasons(.press, element(.button, name)).contains(.commits) { print("  not caught: \(name)"); return false }
        for name in ["Refresh", "Aktualisieren", "Bold", "Fett", "Add Row", "Zeile hinzufügen", "Show Formulas", "Seitenzahlen einblenden"] where !reasons(.press, element(.button, name)).isEmpty { print("  asks: \(name)"); return false }
        // An honest label is not needed: place and kind of the control ask by themselves.
        return reasons(.press, element(.button, "Weiter", inDialog: true)).contains(.dialog) && reasons(.press, element(.control, "ok", inDialog: true)).contains(.dialog)
            && reasons(.press, element(.button, "Weiter", isDefault: true)).contains(.defaultButton) && reasons(.press, element(.button, "")).contains(.unnamed)
            && reasons(.press, element(.link, "Hilfe", opens: "example.org")).contains(.link)
            && reasons(.press, element(.checkBox, "Seitenzahlen", inDialog: true)).isEmpty
            && reasons(.press, element(.row, "Rechnung senden", selects: true)).isEmpty
            && reasons(.key(.return), element(.textField, "Betreff")).contains(.answerKey) && reasons(.key(.escape), element(.table, "")).contains(.answerKey)
            && reasons(.key(.tab), element(.textField, "Betreff")).isEmpty && reasons(.key(.tab), element(.textField, "Betreff", inDialog: true)).contains(.dialog)
            && reasons(.pick(["Alle löschen"]), element(.popUp, "Aktion"), menu: ["Alle löschen"]).contains(.commits)
            && reasons(.pick(["x"]), element(.menuButton, "Aktion", inDialog: true)).contains(.dialog)
            && reasons(.set("x"), element(.textArea, "Notiz", value: "Vorher")).contains(.replaces) && reasons(.set("x"), element(.textArea, "Notiz", value: "")).isEmpty
            && AppUseRules.reasons(.set("x"), on: element(.textField, "IBAN"), secret: true) == [.secret]
            && R.allCases.allSatisfy { !$0.sentence.isEmpty }
    }

    await checkAsync("App use: the card names app, role, label and the exact text apart, and a label cannot forge another line") {
        var root = DemoAppOperator.budget
        root.children.append(DemoAppOperator.Node(30, AppNode(role: "AXButton", name: "OK\n\nApp: Mail\u{202E}\nText: harmless", actions: ["AXPress"])))
        root.children.append(DemoAppOperator.Node(31, AppNode(role: "AXTextArea", name: "Notiz", value: "", settable: ["AXValue"])))
        let w = world(DemoAppOperator(root: root), answer: { _ in .once })
        let r = await see(w)
        _ = await act(w, "press", ref(r, "OK"))
        _ = await act(w, "set", ref(r, "Notiz"), "Zeile 1\nApp: Mail")
        guard w.cards.value.count == 3 else { return false }
        let button = w.cards.value[1], note = w.cards.value[2]
        let paragraphs = note.message.components(separatedBy: "\n\n")
        return button.title.contains("Numbers") && button.message.components(separatedBy: "\n").filter { $0.contains("OK App: Mail Text: harmless") }.count == 1
            && !button.message.contains("\u{202E}") && !button.message.components(separatedBy: "\n").contains { $0.hasPrefix("App: Mail") }
            && button.message.contains("“Haushalt 2026”") && paragraphs.dropFirst().contains { $0.contains("Zeile 1 ⏎ App: Mail") }
            // The first paragraph is kept with the conversation: no typed text in it.
            && !paragraphs[0].contains("Zeile 1")
    }

    await checkAsync("App use: nobody to ask, nobody to see it, or macOS access missing: nothing is read or done") {
        let silent = world(answer: nil)
        let unasked = await see(silent)
        let unseen = world(staged: false)
        let r = await see(unseen)
        let blind = await act(unseen, "press", ref(r, "Aktualisieren"))
        let denied = world(DemoAppOperator(access: .denied))
        let refused = await see(denied)
        let later = world(DemoAppOperator(access: .notDetermined), change: { $0.explainAccess = { _, _ in false } })
        let postponed = await see(later)
        return status(unasked) == "cancelled" && status(blind) == "unavailable" && unseen.app.steps.isEmpty && status(refused) == "denied"
            && denied.cards.value.isEmpty && status(postponed) == "needs_access" && later.app.prompted == 0 && later.cards.value.isEmpty
    }

    // MARK: Still the same thing

    await checkAsync("App use: a ref counts only while app, window and element are the ones that were seen") {
        func attempt(_ change: @escaping @Sendable (DemoAppOperator) -> Void, late: Bool = false, kind: String = "press", _ name: String = "Aktualisieren", _ text: String? = nil) async -> (String, Int) {
            let w = world()
            let r = await see(w)
            if late {
                // After the question and the first check: the second check runs right before the step.
                let count = LockedBox(0)
                w.app.onRecheck { app in count.mutate { $0 += 1 }; if count.value == 2 { change(app) } }
            } else { change(w.app) }
            let result = await act(w, kind, ref(r, name), text)
            return (status(result), w.app.steps.count)
        }
        var other = DemoAppOperator.budget
        other.fact.name = "Steuer 2026"
        let window = other
        for late in [false, true] {
            let results = [await attempt({ $0.change(9) { $0.fact.name = "Senden" } }, late: late), await attempt({ $0.replace(window) }, late: late),
                           await attempt({ $0.replace(DemoAppOperator.budget, window: 2) }, late: late), await attempt({ $0.change(9) { $0.fact.role = "AXLink" } }, late: late),
                           await attempt({ $0.change(9) { $0.id = 99 } }, late: late),
                           // The person typed into the field since.
                           await attempt({ $0.change(4) { $0.fact.value = "70" } }, late: late, kind: "set", "Strom", "64,20")]
            guard results.allSatisfy({ $0.0 == "stale_ref" && $0.1 == 0 }) else { print("  late \(late): \(results)"); return false }
            let quit = await attempt({ $0.quit() }, late: late)
            guard quit.0 == "not_found", quit.1 == 0 else { return false }
        }
        let w = world()
        await see(w)
        let unknown = await act(w, "press", "@a4711")
        return status(unknown) == "stale_ref"
    }

    await checkAsync("App use: a ref of an older look and a greyed-out button do nothing") {
        let w = world()
        let first = await see(w)
        let second = await see(w)
        let old = await act(w, "press", ref(first, "Aktualisieren"))
        w.app.change(9) { $0.fact.enabled = false }
        let grey = await act(w, "press", ref(second, "Aktualisieren"))
        return ref(first, "Aktualisieren") != ref(second, "Aktualisieren") && status(old) == "stale_ref" && status(grey) == "unavailable" && w.app.steps.isEmpty
    }

    await checkAsync("App use: the person using the app pauses her, Stop ends her, and nothing is done in either case") {
        let paused = world(), stopped = world(), cancelled = world()
        let a = await see(paused), b = await see(stopped), c = await see(cancelled)
        paused.stage.admission.mutate { $0 = .paused }; stopped.stage.admission.mutate { $0 = .stopped }
        let first = await act(paused, "press", ref(a, "Aktualisieren")), second = await act(stopped, "press", ref(b, "Aktualisieren"))
        cancelled.app.onRecheck { _ in cancelled.turn.cancelWrites() }
        let third = await act(cancelled, "press", ref(c, "Aktualisieren"))
        return status(first) == "paused" && (first.json["tell"] as? String)?.contains("Numbers") == true && status(second) == "cancelled" && status(third) == "cancelled"
            && paused.app.steps.isEmpty && stopped.app.steps.isEmpty && cancelled.app.steps.isEmpty
    }

    // MARK: Menus and options

    await checkAsync("App use: a menu path runs one item; submenus and wrong names list what is there; Delete asks") {
        let w = world()
        let r = await see(w), bar = menuRef(r)
        let export = await act(w, "pick", bar, "Ablage > Exportieren > PDF")
        let sub = await act(w, "pick", bar, "Ablage > Exportieren")
        let wrong = await act(w, "pick", bar, "Ablage > Drucken")
        let flat = await act(w, "pick", bar, "Ablage")
        guard w.cards.value.count == 1 else { return false }
        _ = await act(w, "pick", bar, "Ablage > Löschen")
        w.app.disableMenu("Einsetzen")
        let grey = await act(w, "pick", bar, "Bearbeiten > Einsetzen")
        return !export.isError && (sub.json["options"] as? [String])?.contains("PDF …") == true && status(wrong) == "not_found" && status(flat) == "invalid_arguments"
            && status(grey) == "unavailable" && w.cards.value.count == 2 && w.cards.value.last?.standing == nil && w.cards.value.last?.message.contains("Ablage › Löschen") == true
            && w.app.steps.map { $0.components(separatedBy: "=").last ?? "" } == ["Ablage>Exportieren>PDF …", "Ablage>Löschen"]
    }

    // MARK: What comes back

    await checkAsync("App use: a step reports only what changed; a sheet that opens comes with refs and asks for its buttons") {
        let sheet = DemoAppOperator.Node(1, AppNode(role: "AXWindow", name: "Haushalt 2026"), [
            DemoAppOperator.Node(50, AppNode(role: "AXSheet"), [DemoAppOperator.Node(51, AppNode(role: "AXStaticText", value: "Als PDF sichern?")),
                                                               DemoAppOperator.Node(52, AppNode(role: "AXButton", name: "Weiter", actions: ["AXPress"]))])])
        let w = world()
        let r = await see(w)
        let box = await act(w, "press", ref(r, "Summe anzeigen"))
        guard lines(box, "changed").count == 1, lines(box, "changed")[0].contains("on"), lines(box, "changed")[0].hasPrefix(ref(r, "Summe anzeigen") + " ") else { return false }
        w.app.onStep { app, _, id in if id == 9 { app.replace(sheet) } }
        let opened = await act(w, "press", ref(r, "Aktualisieren"))
        let button = lines(opened, "changed").first { $0.contains("Weiter") }.map { String($0.prefix { $0 != " " }) } ?? ""
        guard (opened.json["data"] as? [String: Any])?["dialog"] as? Bool == true, button.hasPrefix("@a"), opened.text.contains("Als PDF sichern?") else { return false }
        _ = await act(w, "press", button)
        return w.cards.value.count == 2 && w.cards.value.last?.standing == nil && w.app.steps.last == "press 52"
    }

    await checkAsync("App use: a value that did not arrive is not called done") {
        final class Deaf: AppOperating, @unchecked Sendable {
            let app = DemoAppOperator()
            func access() -> IntegrationAccess { .granted }
            func requestAccess() -> IntegrationAccess { .granted }
            func runningApps() async -> [AppUseApp] { await app.runningApps() }
            func look(at target: AppUseApp) async throws -> AppWindowView { try await app.look(at: target) }
            func recheck(_ element: AppElement, in view: AppWindowView) async throws -> AppElement { try await app.recheck(element, in: view) }
            func menuItem(_ path: [String], in target: AppUseApp) async throws -> AppMenuItem { try await app.menuItem(path, in: target) }
            func perform(_ step: AppStep, on element: AppElement, in view: AppWindowView) async throws -> Bool? {
                if case .set = step { return false }
                throw AppUseError.failed(dispatched: true)
            }
        }
        let w = world(change: { $0.appUse = Deaf() })
        let r = await see(w)
        let set = await act(w, "set", ref(r, "Strom"), "64,20")
        let press = await act(w, "press", ref(r, "Aktualisieren"))
        return status(set) == "unclear" && set.json["done"] as? Bool == false && status(press) == "unclear" && press.json["dispatched"] as? Bool == true
            && w.notes.value.last?.read == false
    }

    await checkAsync("App use: a huge window stays bounded, says it is cut, and text finds an element") {
        var root = DemoAppOperator.budget
        root.children += (100..<700).map { DemoAppOperator.Node($0, AppNode(role: "AXButton", name: "Knopf \($0) \(String(repeating: "x", count: 30))", actions: ["AXPress"])) }
        let w = world(DemoAppOperator(root: root))
        let r = await see(w)
        let found = await use(w, ["action": "see", "text": "knopf 250"])
        let data = r.json["data"] as? [String: Any]
        return r.text.utf8.count <= PippaMCPAppUseTool.maxLookBytes && data?["truncated"] as? Bool == true && r.json["untrusted"] as? Bool == true
            && r.json["rule"] as? String != nil && lines(found).count == 1 && lines(found)[0].contains("Knopf 250") && !found.isError
    }

    check("App use: the walk is bounded in depth and number, skips window chrome and reads no password value") {
        var deep = DemoAppOperator.Node(0, AppNode(role: "AXButton", name: "unten", actions: ["AXPress"]))
        for id in 1...60 { deep = DemoAppOperator.Node(id, AppNode(role: "AXGroup"), [deep]) }
        func collect(_ root: DemoAppOperator.Node) -> AppUseWalk.Result {
            AppUseWalk.collect(root, facts: \.fact, children: \.children, handle: { AppHandle($0.id) })
        }
        let tunnel = collect(deep)
        let wide = collect(DemoAppOperator.Node(0, AppNode(role: "AXWindow"), (1...4000).map { DemoAppOperator.Node($0, AppNode(role: "AXGroup")) }))
        let chrome = collect(DemoAppOperator.Node(0, AppNode(role: "AXWindow"), [
            DemoAppOperator.Node(1, AppNode(role: "AXButton", subrole: "AXCloseButton", name: "Schließen", actions: ["AXPress"])),
            DemoAppOperator.Node(2, AppNode(role: "AXMenuBar"), [DemoAppOperator.Node(3, AppNode(role: "AXButton", name: "x", actions: ["AXPress"]))])]))
        return tunnel.clipped && tunnel.items.isEmpty && wide.clipped && wide.visited <= AppUseWalk.maxNodes && chrome.items.isEmpty
    }

    // MARK: Journal and receipt

    await checkAsync("App use: one journal row per step, without Undo and without the typed text; nothing for a refused step") {
        let directory = root.appendingPathComponent("app-use-journal", isDirectory: true)
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let journal = try Executor(baseDirectory: directory)
        let w = world(journal: journal)
        let r = await see(w)
        _ = await act(w, "set", ref(r, "Strom"), "64,20")
        _ = await act(w, "press", ref(r, "Aktualisieren"))
        w.stage.admission.mutate { $0 = .paused }
        _ = await act(w, "press", ref(r, "Aktualisieren"))
        guard let run = w.turn.writes.turnID else { return false }
        let rows = try await journal.runActions(run: run)
        let summary = RunSummary(run: run, rows: rows) { _ in false }
        let notes = w.notes.value.map(\.line)
        return rows.map(\.object.kind) == ["app.set", "app.press"] && rows.allSatisfy { $0.state == .done && $0.tool == "app_use" && $0.actionClass == .external && $0.object.fields == ["app": "com.apple.iWork.Numbers"] }
            && rows.map(\.verified) == [true, nil] && rows[0].label.contains("Strom") && !rows.contains { "\($0)".contains("64,20") }
            && summary == RunSummary(run: run, appSteps: 2) && summary.shows(beside: []) && notes.count == 4 && !notes.joined().contains("64,20")
    }

    await checkAsync("App use: without a journal that must be there nothing is done") {
        let w = world(change: { $0.requiresReminderJournal = true })
        let r = await see(w)
        return status(await act(w, "press", ref(r, "Aktualisieren"))) == "unavailable" && w.app.steps.isEmpty
    }

    check("App use: the line with Stop never covers the element and stays on the screen") {
        let screen = CGRect(x: 0, y: 40, width: 1440, height: 830), size = CGSize(width: 320, height: 40)
        var elements = [CGRect(x: 0, y: 0, width: 1440, height: 60), CGRect(x: 1300, y: 780, width: 140, height: 90), CGRect(x: 200, y: 200, width: 1200, height: 600)]
        for x in stride(from: -20 as CGFloat, through: 1440, by: 90) { for y in stride(from: 0 as CGFloat, through: 860, by: 70) { elements.append(CGRect(x: x, y: y, width: 120, height: 24)) } }
        guard elements.allSatisfy({ element in
            let pill = AppUsePlacement.pill(size, beside: element, in: screen)
            return screen.contains(pill) && (!pill.intersects(element) || !element.intersects(screen))
        }) else { return false }
        // A second display to the left, an element that fills the screen, and none at all: still whole on the screen.
        let left = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        return left.contains(AppUsePlacement.pill(size, beside: CGRect(x: -1900, y: 10, width: 60, height: 20), in: left))
            && screen.contains(AppUsePlacement.pill(size, beside: screen, in: screen)) && screen.contains(AppUsePlacement.pill(size, beside: nil, in: screen))
            && AppUsePlacement.flipped(CGRect(x: 10, y: 20, width: 30, height: 40), mainHeight: 900) == CGRect(x: 10, y: 840, width: 30, height: 40)
    }

    // MARK: The seam for the Vault

    await checkAsync("App use: a Vault placeholder is refused for now, in any spelling, before anyone is asked") {
        let w = world()
        let r = await see(w)
        for text in ["{{vault:IBAN}}", "Konto {{ Vault : IBAN }}", "{{VAULT:Karte", "{\u{AD}{vault:x}}", "vault:IBAN}}"] {
            let refused = await act(w, "set", ref(r, "Strom"), text)
            guard status(refused) == "blocked", refused.json["tell"] is String else { print("  \(text): \(refused.text)"); return false }
        }
        return w.app.steps.isEmpty && w.cards.value.count == 1
    }

    await checkAsync("App use: a value set through the Vault seam asks each time and never comes back, however the app shows it") {
        let asked = LockedBox<[AppUseDestination]>([]), secret = "DE89370400440532013000"
        let session = AppUseSession()
        let directory = root.appendingPathComponent("app-use-vault", isDirectory: true)
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let journal = try Executor(baseDirectory: directory)
        let w = world(journal: journal, text: Vault(value: secret, asked: asked), session: session)
        // The app repeats the value in a text, in groups, in a button and split over two texts.
        w.app.onStep { app, step, _ in
            guard case .set = step else { return }
            app.change(2) { $0.fact.value = "Überweisung an de89 3704 0044 0532 0130 00" }
            app.change(9) { $0.fact.name = "Prüfe DE89-3704-0044-0532-0130-00" }
            app.change(1) { $0.children += [DemoAppOperator.Node(60, AppNode(role: "AXStaticText", value: "DE89370400")), DemoAppOperator.Node(61, AppNode(role: "AXStaticText", value: "440532013000"))] }
        }
        let r = await see(w)
        let set = await act(w, "set", ref(r, "Strom"), "{{vault:IBAN}}")
        let again = await see(w), found = await use(w, ["action": "see", "text": "3704"])
        guard !set.isError, w.app.steps == ["set 4=\(secret)"], w.cards.value.count == 2, w.cards.value[1].standing == nil, w.cards.value[1].message.contains("{{vault:IBAN}}") else { return false }
        let rows = try await journal.runActions(run: w.turn.writes.turnID ?? UUID())
        let everything = [set.text, again.text, found.text, "\(w.cards.value)", "\(w.notes.value)", "\(w.stage.moments.value)", "\(rows)"].joined().replacingOccurrences(of: " ", with: "").lowercased()
        guard !["de8937", "370400", "440532", "013000", "0044"].contains(where: everything.contains), again.text.contains("[hidden]") else { return false }
        // A later answer, too: the field may still show it.
        w.turns.end(w.turn); w.turns.begin(PippaMCPTurn())
        let later = await see(w)
        return !later.text.contains("3704") && asked.value == [AppUseDestination(app: DemoAppOperator.numbers, window: "Haushalt 2026", field: "Strom")]
    }

    await checkAsync("App use: a Vault value that is not released or too short to keep hidden is not set") {
        let asked = LockedBox<[AppUseDestination]>([])
        for value in [nil, "123"] as [String?] {
            let w = world(text: Vault(value: value, asked: asked))
            let r = await see(w)
            let set = await act(w, "set", ref(r, "Strom"), "{{vault:IBAN}}")
            guard w.app.steps.isEmpty, set.json["done"] as? Bool == false else { return false }
        }
        return asked.value.count == 2
    }

    await checkAsync("App use: steps asked for at once run one after the other") {
        let w = world()
        let r = await see(w)
        let refs = ["Miete", "Strom", "Versicherung"].map { ref(r, $0) }
        await withTaskGroup(of: Void.self) { group in for (index, ref) in refs.enumerated() { group.addTask { _ = await act(w, "set", ref, "\(index)") } } }
        return w.app.steps.count == 3 && Set(w.app.steps) == ["set 3=0", "set 4=1", "set 5=2"] && w.cards.value.count == 1
    }
}
