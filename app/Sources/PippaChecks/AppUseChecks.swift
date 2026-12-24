import CoreGraphics
import Foundation
import PippaCore

/// `app_use` with an invented app (`DemoAppOperator`): what is declared, what is never touched, when the person is asked,
/// what is checked again before a step, and what comes back. No real app and no Accessibility call.
func runAppUseChecks() async {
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
        let on = AppUseWorld()
        let off = AppUseWorld(change: { $0.appUse = nil }), routine = AppUseWorld(change: { $0.readOnly = true }), online = AppUseWorld(change: { $0.egress = PippaMCPEgress(rules: .init(), web: true) })
        let listed = await on.names(), without = await off.names(), background = await routine.names(), restricted = await online.names()
        guard listed == PippaMCPTools.toolNames.filter(listed.contains) + ["app_use"], listed.count == PippaMCPTools.toolNames.count + 1,
              without.count == PippaMCPTools.toolNames.count, ![without, background, restricted].contains(where: { $0.contains("app_use") }) else { return false }
        for w in [off, routine, online] {
            let reply = await w.rpc("tools/call", ["name": "app_use", "arguments": ["action": "see", "app": "Numbers"]])
            guard reply["error"] != nil, w.cards.value.isEmpty, w.app.steps.isEmpty else { return false }
        }
        return true
    }

    await checkAsync("App use: turning the switch off ends it in the running answer") {
        let w = AppUseWorld()
        let seen = await w.see()
        w.allowed.mutate { $0 = false }
        let after = await w.act("press", seen.ref("Aktualisieren"))
        return !seen.isError && after.status == "unavailable" && w.app.steps.isEmpty
    }

    await checkAsync("App use: wrong arguments fail before anyone is asked") {
        let w = AppUseWorld()
        let wrong: [[String: Any]] = [[:], ["action": "click"], ["action": "see", "ref": "@a1"], ["action": "act", "do": "press"], ["action": "act", "do": "press", "ref": "@e1"],
                                      ["action": "act", "do": "press", "ref": "@a1", "text": "x"], ["action": "act", "do": "set", "ref": "@a1"], ["action": "see", "x": 1],
                                      ["action": "act", "do": "press", "ref": "@a1", "x": "12", "y": "40"], ["action": "act", "do": "click", "ref": "@a1"], ["action": "see", "app": 3]]
        for arguments in wrong { guard await w.use(arguments).status == "invalid_arguments" else { print("  \(arguments)"); return false } }
        return w.cards.value.isEmpty && w.app.steps.isEmpty
    }

    // MARK: Never

    check("App use: apps she never uses, by identifier or by what the app says it can do") {
        func block(_ id: String, declares: AppUseRules.Block? = nil) -> AppUseRules.Block? {
            AppUseRules.block(AppUseApp(name: "X", bundleID: id, pid: 77, declares: declares))
        }
        let never: [(String, AppUseRules.Block)] = [
            ("com.apple.Terminal", .commands), ("com.googlecode.iterm2", .commands), ("com.microsoft.VSCode", .commands), ("dev.warp.Warp-Stable", .commands),
            ("com.apple.systempreferences", .settings), ("com.apple.Passwords", .passwords), ("com.1password.1password", .passwords), ("com.bitwarden.desktop", .passwords),
            ("com.apple.keychainaccess", .passwords), ("com.apple.ScriptEditor2", .automation), ("com.apple.Automator", .automation), ("com.apple.shortcuts", .automation),
            ("com.apple.finder", .finder), ("com.apple.Safari", .browser), ("com.google.Chrome", .browser), ("com.google.Chrome.canary", .browser), ("org.mozilla.firefox", .browser),
            ("company.thebrowser.Browser", .browser), (Pippa.bundleID, .pippa), (Pippa.bundleID + ".dev", .pippa), ("", .unknown)]
        for (id, expected) in never where block(id) != expected || block(id.uppercased()) != expected { print("  \(id): \(String(describing: block(id)))"); return false }
        let itself = AppUseRules.block(AppUseApp(name: "Pippa", bundleID: "org.example.renamed", pid: getpid()))
        return block("com.apple.iWork.Numbers") == nil && block("com.apple.finderlike") == nil && block("com.example.new-browser", declares: .browser) == .browser
            && itself == .pippa
            && AppUseRules.Block.allCases.allSatisfy { !$0.tell("X").isEmpty }
    }

    await checkAsync("App use: a blocked app is refused before a card, a look or a system prompt") {
        let terminal = AppUseApp(name: "Terminal", bundleID: "com.apple.Terminal", pid: 5)
        let fake = AppUseApp(name: "Numbers", bundleID: "com.example.fake", pid: 6, declares: .commands)
        for app in [terminal, fake] {
            let w = AppUseWorld(DemoAppOperator(apps: [app], access: .notDetermined))
            let r = await w.use(["action": "see", "app": app.name])
            guard r.status == "blocked", (r.json["tell"] as? String)?.isEmpty == false, w.cards.value.isEmpty, w.app.prompted == 0, w.stage.moments.value.isEmpty else { return false }
        }
        // Unknown names list only apps she may use.
        let w = AppUseWorld(DemoAppOperator(apps: [terminal, DemoAppOperator.numbers]))
        let r = await w.use(["action": "see", "app": "Pages"])
        return r.status == "not_found" && r.json["open_apps"] as? [String] == ["Numbers"]
    }

    await checkAsync("App use: password fields show no value, get no ref, and nothing is ever filled in there") {
        let named = DemoAppOperator.Node(20, AppNode(role: "AXTextField", name: "TAN", value: "482913", settable: ["AXValue"]))
        var root = DemoAppOperator.budget
        root.children.append(named)
        let w = AppUseWorld(DemoAppOperator(root: root))
        let r = await w.see()
        guard let line = r.elements.first(where: { $0.contains("Kennwort") }), line.hasPrefix("-"), !r.text.contains("geheim"), !r.text.contains("482913") else { return false }
        // The field turns into a password field after the look.
        let field = r.ref("Strom")
        w.app.change(4) { $0.fact.subrole = "AXSecureTextField" }
        let after = await w.act("set", field, "12")
        return after.status == "stale_ref" && w.app.steps.isEmpty
    }

    // MARK: Asking

    await checkAsync("App use: the first look asks; yes for this answer covers ordinary steps, and a new answer asks again") {
        let w = AppUseWorld()
        let first = await w.see()
        guard !first.isError, w.cards.value.count == 1, let card = w.cards.value.first, card.standing?.contains("Numbers") == true else { return false }
        let set = await w.act("set", first.ref("Strom"), "64,20")
        let pick = await w.act("pick", first.ref("Währung"), "Dollar")
        guard !set.isError, !pick.isError, w.cards.value.count == 2, w.app.steps == ["set 4=64,20", "pick 7=Dollar"] else { return false }
        w.turns.end(w.turn)
        let next = PippaMCPTurn()
        w.turns.begin(next)
        // The old ref belongs to the old answer.
        let stale = await w.act("set", first.ref("Strom"), "1")
        _ = await w.see()
        return stale.status == "stale_ref" && w.cards.value.count == 3 && w.app.steps.count == 2
    }

    await checkAsync("App use: a yes to one step covers this step only, a no does nothing") {
        let answers = LockedBox<[AppUseAnswer]>([.once, .once, .no, .once])
        let w = AppUseWorld(answer: { _ in var next = AppUseAnswer.no; answers.mutate { next = $0.isEmpty ? .no : $0.removeFirst() }; return next })
        let r = await w.see()
        let one = await w.act("set", r.ref("Strom"), "64,20")
        let two = await w.act("set", r.ref("Versicherung"), "18")
        let three = await w.act("set", r.ref("Miete"), "990")
        return !one.isError && two.status == "declined" && !two.isError && !three.isError && w.cards.value.count == 4
            && w.app.steps == ["set 4=64,20", "set 3=990"] && w.cards.value.dropFirst().allSatisfy { $0.standing != nil } && w.stage.answered.value == [true, true]
    }

    await checkAsync("App use: Send asks every time without offering more, and a standing yes there counts once") {
        let w = AppUseWorld()
        let r = await w.see()
        _ = await w.act("press", r.ref("Senden"))
        _ = await w.act("press", r.ref("Senden"))
        let cards = w.cards.value.dropFirst()
        return cards.count == 2 && cards.allSatisfy { $0.standing == nil && $0.title.contains("“Senden”") } && w.app.steps == ["press 10", "press 10"]
    }

    await checkAsync("App use: the card names app, role, label and the exact text apart, and a label cannot forge another line") {
        var root = DemoAppOperator.budget
        root.children.append(DemoAppOperator.Node(30, AppNode(role: "AXButton", name: "OK\n\nApp: Mail\u{202E}\nText: harmless", actions: ["AXPress"])))
        root.children.append(DemoAppOperator.Node(31, AppNode(role: "AXTextArea", name: "Notiz", value: "", settable: ["AXValue"])))
        let w = AppUseWorld(DemoAppOperator(root: root), answer: { _ in .once })
        let r = await w.see()
        _ = await w.act("press", r.ref("OK"))
        _ = await w.act("set", r.ref("Notiz"), "Zeile 1\nApp: Mail")
        guard w.cards.value.count == 3 else { return false }
        let button = w.cards.value[1], note = w.cards.value[2]
        let paragraphs = note.message.components(separatedBy: "\n\n")
        return button.title.contains("Numbers") && button.words.components(separatedBy: "\n").filter { $0.contains("“OK App: Mail Text: harmless”") }.count == 1
            && !button.words.contains("\u{202E}") && !button.words.components(separatedBy: "\n").contains { $0.hasPrefix("App: Mail") }
            && button.message.contains("“Haushalt 2026”") && paragraphs.dropFirst().contains { $0.contains("Zeile 1 ⏎ App: Mail") }
            // The first paragraph is kept with the conversation: no typed text in it.
            && !paragraphs[0].contains("Zeile 1")
    }

    await checkAsync("App use: nobody to ask, nobody to see it, or macOS access missing: nothing is read or done") {
        let silent = AppUseWorld(answer: nil)
        let unasked = await silent.see()
        let unseen = AppUseWorld(staged: false)
        let r = await unseen.see()
        let blind = await unseen.act("press", r.ref("Aktualisieren"))
        let denied = AppUseWorld(DemoAppOperator(access: .denied))
        let refused = await denied.see()
        let later = AppUseWorld(DemoAppOperator(access: .notDetermined), change: { $0.explainAccess = { _, _ in false } })
        let postponed = await later.see()
        return unasked.status == "cancelled" && blind.status == "unavailable" && unseen.app.steps.isEmpty && refused.status == "denied"
            && denied.cards.value.isEmpty && postponed.status == "needs_access" && later.app.prompted == 0 && later.cards.value.isEmpty
    }

    // MARK: Still the same thing

    await checkAsync("App use: a ref counts only while app, window and element are the ones that were seen") {
        func attempt(_ change: @escaping @Sendable (DemoAppOperator) -> Void, late: Bool = false, kind: String = "press", _ name: String = "Aktualisieren", _ text: String? = nil) async -> (String, Int) {
            let w = AppUseWorld()
            let r = await w.see()
            if late {
                // After the question and the first check: the second check runs right before the step.
                let count = LockedBox(0)
                w.app.onRecheck { app in count.mutate { $0 += 1 }; if count.value == 2 { change(app) } }
            } else { change(w.app) }
            let result = await w.act(kind, r.ref(name), text)
            return (result.status, w.app.steps.count)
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
        let w = AppUseWorld()
        await w.see()
        let unknown = await w.act("press", "@a4711")
        return unknown.status == "stale_ref"
    }

    await checkAsync("App use: a ref of an older look and a greyed-out button do nothing") {
        let w = AppUseWorld()
        let first = await w.see()
        let second = await w.see()
        let old = await w.act("press", first.ref("Aktualisieren"))
        w.app.change(9) { $0.fact.enabled = false }
        let grey = await w.act("press", second.ref("Aktualisieren"))
        return first.ref("Aktualisieren") != second.ref("Aktualisieren") && old.status == "stale_ref" && grey.status == "unavailable" && w.app.steps.isEmpty
    }

    await checkAsync("App use: the person using the app pauses her, Stop ends her, and nothing is done in either case") {
        let paused = AppUseWorld(), stopped = AppUseWorld(), cancelled = AppUseWorld()
        let a = await paused.see(), b = await stopped.see(), c = await cancelled.see()
        paused.stage.admission.mutate { $0 = .paused }; stopped.stage.admission.mutate { $0 = .stopped }
        let first = await paused.act("press", a.ref("Aktualisieren")), second = await stopped.act("press", b.ref("Aktualisieren"))
        cancelled.app.onRecheck { _ in cancelled.turn.cancelWrites() }
        let third = await cancelled.act("press", c.ref("Aktualisieren"))
        return first.status == "paused" && (first.json["tell"] as? String)?.contains("Numbers") == true && second.status == "cancelled" && third.status == "cancelled"
            && paused.app.steps.isEmpty && stopped.app.steps.isEmpty && cancelled.app.steps.isEmpty
    }

    // MARK: Menus and options

    await checkAsync("App use: a menu path runs one item and asks; submenus and wrong names list what is there and ask nothing") {
        let w = AppUseWorld()
        let r = await w.see(), bar = r.menuRef
        let export = await w.act("pick", bar, "Ablage > Exportieren > PDF")
        guard w.stepCards.count == 1, w.stepCards[0].message.contains("Ablage › Exportieren › PDF …") else { return false }
        let sub = await w.act("pick", bar, "Ablage > Exportieren")
        let wrong = await w.act("pick", bar, "Ablage > Drucken")
        let flat = await w.act("pick", bar, "Ablage")
        w.app.disableMenu("Einsetzen")
        let grey = await w.act("pick", bar, "Bearbeiten > Einsetzen")
        guard w.stepCards.count == 1 else { return false }
        _ = await w.act("pick", bar, "Ablage > Löschen")
        return !export.isError && (sub.json["options"] as? [String])?.contains("PDF …") == true && wrong.status == "not_found" && flat.status == "invalid_arguments"
            && grey.status == "unavailable" && w.stepCards.count == 2 && w.stepCards.allSatisfy { $0.standing == nil } && w.stepCards[1].message.contains("Ablage › Löschen")
            && w.app.steps.map { $0.components(separatedBy: "=").last ?? "" } == ["Ablage>Exportieren>PDF …", "Ablage>Löschen"]
    }

    // MARK: What comes back

    await checkAsync("App use: a step reports only what changed; a sheet that opens comes with refs and asks for its buttons") {
        let sheet = DemoAppOperator.Node(1, AppNode(role: "AXWindow", name: "Haushalt 2026"), [
            DemoAppOperator.Node(50, AppNode(role: "AXSheet"), [DemoAppOperator.Node(51, AppNode(role: "AXStaticText", value: "Als PDF sichern?")),
                                                               DemoAppOperator.Node(52, AppNode(role: "AXButton", name: "Weiter", actions: ["AXPress"]))])])
        let w = AppUseWorld()
        let r = await w.see()
        let box = await w.act("press", r.ref("Summe anzeigen"))
        guard box.changed.count == 1, box.changed[0].contains("on"), box.changed[0].hasPrefix(r.ref("Summe anzeigen") + " ") else { return false }
        w.app.onStep { app, _, id in if id == 9 { app.replace(sheet) } }
        let opened = await w.act("press", r.ref("Aktualisieren"))
        let button = opened.changed.first { $0.contains("Weiter") }.map { String($0.prefix { $0 != " " }) } ?? ""
        guard (opened.json["data"] as? [String: Any])?["dialog"] as? Bool == true, button.hasPrefix("@a"), opened.text.contains("Als PDF sichern?") else { return false }
        _ = await w.act("press", button)
        return w.stepCards.count == 3 && w.stepCards.allSatisfy { $0.standing == nil } && w.app.steps.last == "press 52"
    }

    await checkAsync("App use: a value that did not arrive, and an app that stops answering, are not called done") {
        let w = AppUseWorld(change: { $0.appUse = AppUseDeafApp() })
        let r = await w.see()
        let set = await w.act("set", r.ref("Strom"), "64,20")
        let next = await w.see()
        let press = await w.act("press", next.ref("Aktualisieren"))
        return set.status == "unclear" && set.json["done"] as? Bool == false && press.status == "unclear" && press.json["dispatched"] as? Bool == true
            && w.notes.value.last?.read == false
    }

    await checkAsync("App use: a huge window stays bounded, says it is cut, and text finds an element") {
        var root = DemoAppOperator.budget
        root.children += (100..<700).map { DemoAppOperator.Node($0, AppNode(role: "AXButton", name: "Knopf \($0) \(String(repeating: "x", count: 30))", actions: ["AXPress"])) }
        let w = AppUseWorld(DemoAppOperator(root: root))
        let r = await w.see()
        let found = await w.use(["action": "see", "text": "knopf 250"])
        let data = r.json["data"] as? [String: Any]
        return r.text.utf8.count <= PippaMCPAppUseTool.maxLookBytes && data?["truncated"] as? Bool == true && r.json["untrusted"] as? Bool == true
            && r.json["rule"] as? String != nil && found.elements.count == 1 && found.elements[0].contains("Knopf 250") && !found.isError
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
        let w = AppUseWorld(journal: journal)
        let r = await w.see()
        _ = await w.act("set", r.ref("Strom"), "64,20")
        _ = await w.act("press", r.ref("Aktualisieren"))
        w.stage.admission.mutate { $0 = .paused }
        _ = await w.act("press", r.ref("Aktualisieren"))
        guard let run = w.turn.writes.turnID else { return false }
        let rows = try await journal.runActions(run: run)
        let summary = RunSummary(run: run, rows: rows) { _ in false }
        let notes = w.notes.value.map(\.line)
        return rows.map(\.object.kind) == ["app.set", "app.press"] && rows.allSatisfy { $0.state == .done && $0.tool == "app_use" && $0.actionClass == .external && $0.object.fields == ["app": "com.apple.iWork.Numbers"] }
            && rows.map(\.verified) == [true, nil] && rows[0].label.contains("Strom") && !rows.contains { "\($0)".contains("64,20") }
            && summary == RunSummary(run: run, appSteps: 2) && summary.shows(beside: []) && notes.count == 4 && !notes.joined().contains("64,20")
    }

    await checkAsync("App use: Undo of an answer that changed a file, an entry and another app takes the file and the entry back once; in the app she undoes only her own steps") {
        let directory = root.appendingPathComponent("app-use-undo", isDirectory: true)
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let journal = try Executor(baseDirectory: directory), writer = RunProbeWriter()
        let app = DemoAppOperator(menus: ["Bearbeiten": ["Widerrufen"]])
        app.identify("Widerrufen", "undo:")
        var host = PippaMCPHost.demo()
        let w = AppUseWorld(app, journal: journal, change: { $0.writer = writer; $0.integrations = writer.demo; $0.requiresReminderJournal = true; host = $0 })
        guard let run = w.turn.writes.turnID else { return false }
        let file = directory.appendingPathComponent("Einkauf.txt")
        func edit(_ number: Int, from old: String, to new: String) async throws {
            let copy = directory.appendingPathComponent("copy\(number)")
            try Data(old.utf8).write(to: copy); try Data(new.utf8).write(to: file)
            let change = ["tool": "edit", "changes": [["kind": "restore", "file": file.path, "copy": copy.path]]] as [String: Any]
            try await journal.recordFileChanges(run: run, entry: String(decoding: JSONSerialization.data(withJSONObject: change), as: UTF8.self))
        }
        func undoInApp() async -> Int { let before = w.stepCards.count; await w.act("pick", (await w.see()).menuRef, "Bearbeiten > Widerrufen"); return w.stepCards.count - before }
        // The file twice, the app in between, then the entry: as they come in one answer.
        try await edit(1, from: "Milch", to: "Milch, Brot")
        await w.act("set", (await w.see()).ref("Strom"), "64,20")
        try await edit(2, from: "Milch, Brot", to: "Milch, Brot, Eier")
        _ = await w.rpc("tools/call", ["name": "calendar_add", "arguments": ["title": "Einkaufen", "date": "tomorrow", "time": "09:00"]])
        // One step of hers in the app: one Undo there without a card. File and entry do not count.
        let cards = [await undoInApp(), await undoInApp()]
        func summary(_ host: PippaMCPHost) async throws -> RunSummary { RunSummary(run: run, rows: try await journal.runActions(run: run)) { host.runUndoRecipe($0) != nil } }
        let before = try await summary(host), report = try await host.undoRun(run), after = try await summary(host)
        let restored = try String(contentsOf: file, encoding: .utf8), steps = app.steps.count
        // What the person writes afterwards is not touched by a second press.
        try Data("Käse".utf8).write(to: file)
        let again = try await host.undoRun(run), kept = try String(contentsOf: file, encoding: .utf8)
        return cards == [0, 1] && before == RunSummary(run: run, changes: 2, checked: 2, undoable: 2, appSteps: 3)
            && report.undone.map(\.object.kind) == ["event", "file.restore"] && report.left.isEmpty && report.failed.isEmpty && restored == "Milch"
            && after == RunSummary(run: run, changes: 2, checked: 2, undone: 2, appSteps: 3) && steps == 3 && app.steps.count == 3
            && [again.undone, again.left, again.failed, again.unclear].allSatisfy(\.isEmpty) && kept == "Käse"
    }

    await checkAsync("App use: without a journal that must be there nothing is done") {
        let w = AppUseWorld(change: { $0.requiresReminderJournal = true })
        let r = await w.see()
        return await w.act("press", r.ref("Aktualisieren")).status == "unavailable" && w.app.steps.isEmpty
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
        let w = AppUseWorld()
        let r = await w.see()
        for text in ["{{vault:IBAN}}", "Konto {{ Vault : IBAN }}", "{{VAULT:Karte", "vault:IBAN}}"] {
            let refused = await w.act("set", r.ref("Strom"), text)
            guard refused.status == "blocked", refused.json["tell"] is String else { print("  \(text): \(refused.text)"); return false }
        }
        let hidden = await w.act("set", r.ref("Strom"), "{\u{AD}{vault:x}}")
        return hidden.isError && w.app.steps.isEmpty && w.cards.value.count == 1
    }

    await checkAsync("App use: no yes for the answer covers the Vault: it asks for every field, and its own yes opens nothing else") {
        let vault = AppUseTestVault(value: "DE89370400440532013000")
        // The longer yes covers a typed text. Two fields from the Vault are still two questions of the Vault.
        let w = AppUseWorld(text: vault), first = await w.see()
        await w.act("set", first.ref("Strom"), "990")
        for _ in 0..<2 { await w.act("set", (await w.see()).ref("Strom"), "{{vault:IBAN}}") }
        guard w.stepCards.isEmpty, w.app.steps.count == 3, vault.asked.value.count == 2 else { return false }
        // Only a look allowed: the Vault's yes is none for the next typed text.
        let look = AppUseWorld(answer: { _ in .once }, text: vault)
        await look.act("set", (await look.see()).ref("Strom"), "{{vault:IBAN}}")
        let before = look.stepCards.count
        await look.act("set", (await look.see()).ref("Strom"), "18")
        return vault.asked.value.count == 3 && before == 0 && look.stepCards.count == 1
    }
    await checkAsync("App use: a saved detail is asked for by the Vault's own card, typed as its value, and never comes back anywhere") {
        let secret = "DE89370400440532013000", vault = AppUseTestVault(value: secret), session = AppUseSession()
        let directory = root.appendingPathComponent("app-use-vault", isDirectory: true)
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let journal = try Executor(baseDirectory: directory)
        let w = AppUseWorld(DemoAppOperator(menus: ["Konto \(secret)": ["Öffnen \(secret)"]]), journal: journal, text: vault, session: session)
        // The app repeats the value wherever it can: a text, a button, a link's host, the row beside a button, the title.
        w.app.onStep { app, step, _ in
            guard case .set = step else { return }
            app.change(2) { $0.fact.value = "Überweisung an \(secret)" }
            app.change(9) { $0.fact.name = "Prüfe \(secret)" }
            app.change(1) { $0.children += [DemoAppOperator.Node(60, AppNode(role: "AXLink", name: "Mehr", actions: ["AXPress"], url: URL(string: "https://\(secret.lowercased()).example.org"))),
                                            DemoAppOperator.Node(61, AppNode(role: "AXGroup"), [AppUseWorld.text(62, secret), AppUseWorld.button(63, "Teilen")])] }
            app.change(1) { $0.fact.name = "Konto \(secret)" }
        }
        let r = await w.see()
        let set = await w.act("set", r.ref("Strom"), "{{vault:IBAN}}")
        // One card, the Vault's, although the person said yes for the whole answer.
        guard !set.isError, w.app.steps == ["set 4=\(secret)"], w.cards.value.count == 1, vault.asked.value == [AppUseDestination(app: DemoAppOperator.numbers, window: "Haushalt 2026", field: "Strom")] else { return false }
        let again = await w.see(), found = await w.use(["action": "see", "text": "3704"])
        // The masked window can still be used, and the cards for it show the mask.
        let press = await w.act("press", (await w.see()).ref("Prüfe")), beside = await w.act("press", (await w.see()).ref("Teilen")), link = await w.act("press", (await w.see()).ref("Mehr"))
        let bar = (await w.see()).menuRef, options = await w.act("pick", bar, "Konto \(secret) > Nichts"), menu = await w.act("pick", bar, "Konto \(secret) > Öffnen \(secret)")
        guard ![press, beside, link, menu].contains(where: \.isError), w.app.steps.count == 5, options.status == "not_found" else { return false }
        let rows = try await journal.runActions(run: w.turn.writes.turnID ?? UUID())
        w.turns.end(w.turn); w.turns.begin(PippaMCPTurn())
        let later = await w.see()
        let everything = [set, again, found, press, beside, link, options, menu, later].map(\.text).joined() + "\(w.cards.value) \(w.notes.value) \(w.stage.moments.value) \(rows)"
        return !everything.lowercased().contains(secret.dropFirst(2).prefix(9)) && again.text.contains("[IBAN]") && w.cards.value.contains { $0.title.contains("[IBAN]") } && w.cards.value.contains { $0.message.contains("[IBAN]") }
    }

    await checkAsync("App use: a saved detail that is not released is not typed, and the refusal is the Vault's") {
        let vault = AppUseTestVault(value: nil)
        let w = AppUseWorld(text: vault)
        let r = await w.see()
        let set = await w.act("set", r.ref("Strom"), "{{vault:IBAN}}")
        return w.app.steps.isEmpty && set.status == "cancelled" && set.tell == "Gesperrt." && vault.asked.value.count == 1
    }

    await checkAsync("App use: a window that cannot be cleaned is not passed on, neither by a look nor after a step") {
        let vault = AppUseTestVault(value: "DE89370400440532013000")
        let w = AppUseWorld(text: vault)
        let r = await w.see()
        w.app.onStep { app, _, _ in app.change(2) { $0.fact.value = "verstreut" } }
        let set = await w.act("set", r.ref("Strom"), "{{vault:IBAN}}")
        let look = await w.see()
        let old = await w.act("press", r.ref("Aktualisieren"))
        return set.json["withheld"] as? Bool == true && set.json["done"] as? Bool == true && set.data.isEmpty && look.status == "unavailable" && !look.tell.isEmpty
            && ![set.text, look.text].contains { $0.contains("verstreut") || $0.contains("Miete") } && old.status == "stale_ref"
    }

    await checkAsync("App use: steps asked for at once run one after the other") {
        let w = AppUseWorld()
        let r = await w.see()
        let refs = ["Miete", "Strom", "Versicherung"].map { r.ref($0) }
        await withTaskGroup(of: Void.self) { group in for (index, ref) in refs.enumerated() { group.addTask { _ = await w.act("set", ref, "\(index)") } } }
        return w.app.steps.count == 3 && Set(w.app.steps) == ["set 3=0", "set 4=1", "set 5=2"] && w.cards.value.count == 1
    }
}
