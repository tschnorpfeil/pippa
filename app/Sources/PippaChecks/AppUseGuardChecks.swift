import CoreGraphics
import Foundation
import PiRPC
import PippaCore

/// One check per guard of `app_use`, each with everything else in order: taking out that one guard turns that one check
/// red. The guards of the system layer itself need a real window: scripts/check-app-use.sh.
func runAppUseGuardChecks() async {
    typealias Node = DemoAppOperator.Node
    typealias Reason = AppUseRules.Reason
    typealias World = AppUseWorld
    func element(_ role: AppRole, _ name: String, value: String? = nil, inDialog: Bool = false, isDefault: Bool = false, opens: String? = nil, selects: Bool = false) -> AppElement {
        AppElement(handle: AppHandle(1), role: role, name: name, value: value, opens: opens, inDialog: inDialog, isDefault: isDefault, selects: selects)
    }
    func item(_ path: [String], _ identity: String = "") -> AppMenuItem { AppMenuItem(handle: AppHandle(2), path: path, identity: identity, enabled: true) }
    func reasons(_ step: AppStep, _ element: AppElement, _ menu: AppMenuItem? = nil, asked: [String] = []) -> Set<Reason> { AppUseRules.reasons(step, on: element, menu: menu, asked: asked) }
    let bar = AppElement(handle: AppHandle(3), role: .menuBar, name: "", can: [.pick])

    // MARK: 1. What the yes for the answer covers

    await checkAsync("App use guard: after a yes for the answer every ordinary button still asks, whatever it is called") {
        let labels = ["Arrow Up Circle", "Ablehnen", "Move to Bin", "Make Payment", "Auszahlen", "Stornieren", "Corbeille", "Удалить", "削除", "OK", "Aktualisieren", "Copy to Server", "Next Payment", "Undo Send", "Weiter"]
        var root = DemoAppOperator.budget
        root.children += labels.enumerated().map { World.button(200 + $0.offset, $0.element) }
        let w = World(DemoAppOperator(root: root)), r = await w.see()
        for (index, name) in labels.enumerated() {
            await w.act("press", r.ref("button “\(name)”"))
            guard w.stepCards.count == index + 1, w.stepCards[index].standing == nil, w.stepCards[index].message.contains("“\(name)”") else { print("  ran without a card: \(name)"); return false }
        }
        return w.app.steps.count == labels.count
    }
    check("App use guard: checkboxes, options, menu buttons, sliders, unknown controls and rows with an action of their own ask") {
        let asks: [(AppStep, AppElement)] = [(.press, element(.checkBox, "Seitenzahlen")), (.press, element(.radioButton, "Hoch")), (.pick(["x"]), element(.menuButton, "Aktion")),
                                             (.set("3"), element(.slider, "Menge")), (.press, element(.control, "Kopieren")), (.press, element(.row, "Entwurf")), (.press, element(.cell, "Entwurf"))]
        return asks.allSatisfy { step, element in
            let found = reasons(step, element) == [.command]
            if !found { print("  \(step) on \(element.role)") }
            return found
        }
    }
    check("App use guard: every key asks, also those that only move") {
        AppKey.allCases.allSatisfy { reasons(.key($0), element(.textField, "Betreff")) == [.key] }
    }
    check("App use guard: menu commands ask, except the few harmless ones by their whole name") {
        let asks = [["Ablage", "Sichern"], ["Bearbeiten", "Einsetzen"], ["Bearbeiten", "Kopieren nach …"], ["Edit", "Copy to Server"], ["Edit", "Undo Typing"], ["Edit", "Undo & Send"], ["X", "Next ✉️"]]
        let free = [["Edit", "Copy"], ["Edit", "Select All"], ["Bearbeiten", "Kopieren"], ["Bearbeiten", "Alles auswählen"], ["Bearbeiten", "Suchen …"], ["Darstellung", "Vergrößern"], ["View", "Zoom In"], ["Go", "Next Page"], ["Edit", "Undo"]]
        let undo = reasons(.pick([]), bar, item(["Edit", "Undo Typing"], "undo:")).isEmpty && reasons(.pick([]), bar, item(["Bearbeiten", "Eingabe rückgängig machen"], "undo:")).isEmpty
        // A command that calls itself "undo:" but says something else on the card.
        let lies = reasons(.pick([]), bar, item(["Edit", "Archive"], "undo:")).contains(.command)
        return undo && lies && asks.allSatisfy { reasons(.pick([]), bar, item($0)).contains(.command) } && free.allSatisfy { reasons(.pick([]), bar, item($0)).isEmpty }
    }
    check("App use guard: filling in, choosing, scrolling, unfolding and harmless buttons are covered, and nothing asks there") {
        let free: [(AppStep, AppElement)] = [(.set("1"), element(.textField, "Strom")), (.set("1"), element(.searchField, "Suche")), (.set("1"), element(.comboBox, "Ort")), (.set("1"), element(.cell, "Betrag")),
                                             (.set("1"), element(.textArea, "Notiz", value: "")), (.press, element(.row, "Rechnung senden", selects: true)), (.press, element(.tab, "Allgemein")),
                                             (.press, element(.disclosure, "Details")), (.pick(["PDF"]), element(.popUp, "Format")), (.scroll(down: true), element(.scrollArea, "")), (.press, element(.button, "Next")),
                                             (.press, element(.button, "Nächste Seite")), (.set("1"), element(.textField, "An", inDialog: true)), (.pick(["PDF"]), element(.popUp, "Format", inDialog: true))]
        return free.allSatisfy { step, element in
            let found = reasons(step, element)
            if !found.isEmpty { print("  asks: \(step) on \(element.role) \(found)") }
            return found.isEmpty
        }
    }
    await checkAsync("App use guard: what has no name asks and the card says so, also when its name is only invisible characters") {
        let named: [(AppStep, AppRole)] = [(.set("1"), .textField), (.set("1"), .cell), (.press, .tab), (.press, .disclosure), (.press, .button), (.pick(["x"]), .popUp), (.pick(["x"]), .menuButton)]
        guard named.allSatisfy({ reasons($0, element($1, "")).contains(.unnamed) }), reasons(.press, element(.row, "", selects: true)).contains(.unnamed) else { return false }
        var root = DemoAppOperator.budget
        root.children.append(Node(30, AppNode(role: "AXTextField", name: "\u{3164}\u{2800}\u{FE0F}\u{200B}", value: "", settable: ["AXValue"])))
        let w = World(DemoAppOperator(root: root)), r = await w.see()
        await w.act("set", r.elements.first { $0.hasSuffix("text field = “”") }.map { String($0.prefix { $0 != " " }) } ?? "", "1")
        return w.stepCards.count == 1 && w.stepCards[0].message.contains(Reason.unnamed.sentence) && w.app.steps == ["set 30=1"]
    }
    await checkAsync("App use guard: sheets, alerts, modal windows and popovers are dialogs, and there even a harmless name asks") {
        for (role, subrole, modal) in [("AXSheet", nil, false), ("AXPopover", nil, false), ("AXGroup", "AXApplicationAlert", false), ("AXGroup", nil, true)] as [(String, String?, Bool)] {
            let w = World(DemoAppOperator(root: World.window([Node(40, AppNode(role: role, subrole: subrole, modal: modal), [World.button(41, "Next")])])))
            let r = await w.see()
            await w.act("press", r.ref("Next"))
            guard r.data["dialog"] as? Bool == true, w.stepCards.count == 1, w.stepCards[0].message.contains(Reason.dialog.sentence) else { print("  no dialog: \(role) \(subrole ?? "")"); return false }
        }
        return true
    }
    check("App use guard: the button that Return presses asks, also under a harmless name") { reasons(.press, element(.button, "Next", isDefault: true)) == [.defaultButton] }
    check("App use guard: a link that leaves the app asks and says that it opens a page") {
        reasons(.press, element(.button, "Next", opens: "example.org")) == [.link] && reasons(.press, element(.link, "Hilfe", opens: "example.org")).contains(.link)
            && reasons(.press, element(.link, "Hilfe")).contains(.command)
    }
    check("App use guard: longer text that is there already is not replaced without asking") {
        reasons(.set("x"), element(.textArea, "Notiz", value: "Vorher")) == [.replaces] && reasons(.set("x"), element(.textArea, "Notiz")) == [.replaces]
    }
    check("App use guard: the word list only adds: a stronger warning, and a question for an option it knows") {
        let words = ["Send", "Delete…", "Pay now", "Reply All", "Don’t Save", "Senden", "Loeschen", "Zahlungspflichtig bestellen", "Sofortüberweisung", "Antworten", "S\u{200B}end", "ＳＥＮＤ", "se\u{0301}nd", "Envoyer"]
        return words.allSatisfy { reasons(.press, element(.button, $0)) == [.command, .commits] } && reasons(.pick(["Alle löschen"]), element(.popUp, "Aktion"), asked: ["Alle löschen"]) == [.commits]
            && reasons(.pick([]), bar, item(["Senden", "Kopieren"])) == [.commits] && reasons(.press, element(.row, "Rechnung senden", selects: true)).isEmpty
    }
    await checkAsync("App use guard: a card that asks every time gives one plain sentence why, the strongest") {
        let w = World(), r = await w.see()
        await w.act("press", r.ref("Aktualisieren")); await w.act("press", r.ref("Senden"))
        let given = w.stepCards.map { card in Reason.allCases.filter { card.message.contains($0.sentence) } }
        return given == [[.command], [.commits]] && Set(Reason.allCases.map(\.sentence)).count == Reason.allCases.count
    }
    await checkAsync("App use guard: a yes for one app is none for another") {
        let pages = AppUseApp(name: "Pages", bundleID: "com.apple.iWork.Pages", pid: 4343)
        let w = World(DemoAppOperator(apps: [DemoAppOperator.numbers, pages]))
        await w.see()
        let other = await w.use(["action": "see", "app": "Pages"])
        await w.act("set", other.ref("Strom"), "1")
        return w.cards.value.count == 2 && w.cards.value[1].title.contains("Pages")
    }

    await checkAsync("App use guard: a longer yes counts only where the card offered it") {
        let w = World(answer: { card in card.message.contains("“Senden”") ? .forThisAnswer : .once }), r = await w.see()
        await w.act("press", r.ref("Senden")); await w.act("set", r.ref("Strom"), "1")
        return w.stepCards.count == 2 && w.stepCards[0].standing == nil && w.stepCards[1].standing != nil
    }

    // MARK: 2. Menus

    await checkAsync("App use guard: after the yes only the exact path runs, never one that begins like it") {
        let app = DemoAppOperator(menus: ["Ablage": ["Löschen", "Löschen aller Notizen im Ordner"]])
        // The very item gets the longer name while the card is open.
        let w = World(app, answer: { card in if card.message.contains("Löschen") { app.replaceMenus(["Ablage": ["Löschen aller Notizen im Ordner"]]) }; return .once })
        let r = await w.see(), done = await w.act("pick", r.menuRef, "Ablage > Löschen")
        return w.stepCards.count == 1 && done.status == "stale_ref" && app.steps.isEmpty
    }
    await checkAsync("App use guard: after the yes the same title at another place in the menu does not run") {
        let app = DemoAppOperator(menus: ["Ablage": ["Löschen"]])
        let w = World(app, answer: { card in if card.message.contains("Löschen") { app.replaceMenus(["Ablage": ["Neu", "Löschen"]]) }; return .once })
        let r = await w.see(), done = await w.act("pick", r.menuRef, "Ablage > Löschen")
        return w.stepCards.count == 1 && done.status == "stale_ref" && app.steps.isEmpty
    }
    await checkAsync("App use guard: after the yes another command under the same title does not run") {
        let app = DemoAppOperator(menus: ["Ablage": ["Löschen"]])
        app.identify("Löschen", "deleteLine:")
        let w = World(app, answer: { card in if card.message.contains("Löschen") { app.identify("Löschen", "deleteAll:") }; return .once })
        let r = await w.see(), done = await w.act("pick", r.menuRef, "Ablage > Löschen")
        return w.stepCards.count == 1 && done.status == "stale_ref" && app.steps.isEmpty
    }
    await checkAsync("App use guard: two items by the same name are none, and nobody is asked about them") {
        let w = World(DemoAppOperator(menus: ["Ablage": ["Löschen", "Löschen …"]])), r = await w.see()
        let done = await w.act("pick", r.menuRef, "Ablage > Löschen")
        return done.status == "not_found" && w.stepCards.isEmpty && w.app.steps.isEmpty
    }

    // MARK: 3. What the card names is what is used

    await checkAsync("App use guard: the card says which row a button belongs to, and the button is not pressed beside another one") {
        let app = DemoAppOperator(root: World.rows(["Entwurf", "Rechnung"]))
        let w = World(app, answer: { card in if card.message.contains("Löschen") { app.replace(World.rows(["Steuererklärung 2025", "Entwurf"])) }; return .once })
        let r = await w.see(), done = await w.act("press", r.ref("button “Löschen”"))
        let message = w.stepCards.first?.message ?? ""
        return message.contains("“Entwurf”") && message.contains(AppPlaceSample.row(1, 2)) && done.status == "stale_ref" && app.steps.isEmpty
    }
    await checkAsync("App use guard: the card says whether a checkbox is on, and it is not turned the other way") {
        let app = DemoAppOperator()
        let w = World(app, answer: { card in if card.message.contains("Summe") { app.change(6) { $0.fact.value = "1" } }; return .once })
        let r = await w.see(), done = await w.act("press", r.ref("Summe anzeigen"))
        let off = w.stepCards.first?.message ?? ""
        await w.act("press", (await w.see()).ref("Summe anzeigen"))
        let on = w.stepCards.last?.message ?? ""
        return done.status == "stale_ref" && off != on && Set(off.components(separatedBy: "\n")).symmetricDifference(on.components(separatedBy: "\n")).count == 2 && app.steps == ["press 6"]
    }
    await checkAsync("App use guard: what stands beside an element comes from its row or a small group, never from the whole window") {
        let group = Node(50, AppNode(role: "AXGroup"), [World.text(51, "Entwurf"), World.button(52, "Löschen")])
        let large = Node(60, AppNode(role: "AXGroup"), (0..<8).map { World.text(61 + $0, "Text \($0)") } + [World.button(70, "Weiter")])
        let list = Node(80, AppNode(role: "AXGroup"), [Node(81, AppNode(role: "AXList"), [World.text(82, "Eintrag")]), World.button(83, "Neu")])
        let table = Node(90, AppNode(role: "AXTable", columns: ["Posten", "Betrag"]), [Node(91, AppNode(role: "AXRow", index: 4), [
            Node(92, AppNode(role: "AXCell"), [World.text(93, "Strom")]), Node(94, AppNode(role: "AXCell", value: "", settable: ["AXValue"]))])])
        let view = try await DemoAppOperator(root: World.window([group, large, list, table])).look(at: DemoAppOperator.numbers)
        func near(_ name: String) -> String? { view.elements.first { $0.name == name }?.near }
        // An empty cell is called what its column is called, so filling in a table does not ask for each cell.
        return near("Löschen") == "Entwurf" && near("Weiter") == "" && near("Neu") == "" && near("Betrag") == "Strom" && view.elements.first { $0.name == "Betrag" }?.place == AppPlace(row: 5, column: 2)
    }
    await checkAsync("App use guard: each thing that was seen and changed meanwhile makes the ref stale, before the card and after it") {
        func table(_ row: [Node], index: Int = 0, selected: Bool = false) -> Node { World.window([Node(300, AppNode(role: "AXTable", name: "Liste"), [Node(310, AppNode(role: "AXRow", selected: selected, settable: ["AXSelected"], index: index), row)])]) }
        let next = World.button(41, "Next")
        func sheet(_ inside: Bool) -> Node { World.window(inside ? [Node(40, AppNode(role: "AXSheet"), [next])] : [next]) }
        func link(_ url: String) -> Node { World.window([Node(41, AppNode(role: "AXLink", name: "Next", actions: ["AXPress"], url: URL(string: url)))]) }
        func long(_ end: String) -> Node { World.window([Node(41, AppNode(role: "AXTextArea", name: "Next", value: String(repeating: "a", count: 4100) + end, settable: ["AXValue"]))]) }
        func typing(_ settable: Set<String>) -> Node { World.window([Node(41, AppNode(role: "AXTextField", name: "Next", value: "", settable: settable))]) }
        func box(_ value: String) -> Node { World.window([Node(41, AppNode(role: "AXCheckBox", name: "Next", value: value, actions: ["AXPress"]))]) }
        func button(_ change: (inout Node) -> Void) -> Node { var node = next; change(&node); return World.window([node]) }
        // One difference each, and none of them a new reason to ask: only the comparison itself can catch it.
        let cases: [(String, Node, Node, String, String?, Int?, Int?)] = [
            ("name", button { _ in }, button { $0.fact.name = "Previous" }, "press", nil, nil, nil),
            ("role", button { _ in }, button { $0.fact.role = "AXCheckBox" }, "press", nil, nil, nil),
            ("identity", button { _ in }, button { $0.id = 42 }, "press", nil, nil, nil),
            ("no longer in the dialog", sheet(true), sheet(false), "press", nil, nil, nil),
            ("no longer the main button", sheet(false), sheet(false), "press", nil, 41, nil),
            ("another address", link("https://a.example"), link("https://b.example"), "press", nil, nil, nil),
            ("the row's text", table([World.text(311, "Entwurf"), next]), table([World.text(311, "Steuer"), next]), "press", nil, nil, nil),
            ("the place", table([next]), table([next], index: 3), "press", nil, nil, nil),
            ("on or off", box("0"), box("1"), "press", nil, nil, nil),
            ("the text behind what is shown", long("b"), long("c"), "set", "neu", nil, nil),
            ("no longer takes a key", typing(["AXValue", "AXFocused"]), typing(["AXValue"]), "key", "tab", nil, nil),
        ]
        for late in [false, true] {
            for (what, before, after, kind, text, defaultBefore, defaultAfter) in cases {
                let app = DemoAppOperator(root: before, defaultID: defaultBefore), looks = LockedBox(0)
                let w = World(app, answer: { _ in .once }), r = await w.see()
                app.onRecheck { app in looks.mutate { $0 += 1 }; if looks.value == (late ? 2 : 1) { app.replace(after, defaultID: defaultAfter) } }
                let done = await w.act(kind, r.ref("Next"), text)
                guard done.status == "stale_ref", app.steps.isEmpty, w.stepCards.count == (late ? 1 : 0) else { print("  \(late ? "after" : "before") the card: \(what) → \(done.status) \(app.steps)"); return false }
            }
            // A row that was selected meanwhile; whether pressing it selects or does something of its own.
            for own in [false, true] {
                let what = own ? "an action of its own" : "selected"
                let app = DemoAppOperator(root: World.rows(["Entwurf"])), looks = LockedBox(0)
                let w = World(app, answer: { _ in .once }), r = await w.see()
                app.onRecheck { app in looks.mutate { $0 += 1 }; if looks.value == (late ? 2 : 1) { app.change(310) { if own { $0.fact.actions = ["AXPress"] } else { $0.fact.selected = true } } } }
                let done = await w.act("press", r.ref("row “Entwurf”"))
                guard done.status == "stale_ref", app.steps.isEmpty else { print("  row: \(what) → \(done.status) \(app.steps)"); return false }
            }
        }
        return true
    }
    await checkAsync("App use guard: an app that is on the never list by now, or another one in its place, gets no step") {
        let blocked = World(), a = await blocked.see()
        var shell = DemoAppOperator.numbers
        shell.declares = .commands
        blocked.app.replaceApps([shell])
        let first = await blocked.act("set", a.ref("Strom"), "1")
        let other = World(), b = await other.see()
        other.app.replaceApps([AppUseApp(name: "Numbers", bundleID: "com.example.other", pid: DemoAppOperator.numbers.pid)])
        let second = await other.act("set", b.ref("Strom"), "1")
        return first.status == "blocked" && second.status == "not_found" && blocked.app.steps.isEmpty && other.app.steps.isEmpty
    }

    // MARK: 4. Apps she never uses

    check("App use guard: stores, other computers' screens, virtual machines, password managers and the Mac's own tools are never used") {
        let never: [(AppUseRules.Block, [String])] = [
            (.store, ["com.apple.AppStore", "com.setapp.DesktopClient", "com.valvesoftware.steam", "com.epicgames.EpicGamesLauncher"]),
            (.remote, ["com.apple.ScreenSharing", "com.apple.ScreenContinuity", "com.apple.RemoteDesktop", "com.teamviewer.TeamViewer", "com.philandro.anydesk", "com.microsoft.rdc.macos",
                       "com.parallels.desktop.console", "com.vmware.fusion", "com.utmapp.UTM", "org.virtualbox.app.VirtualBox"]),
            (.passwords, ["com.hicknhacksoftware.MacPass", "org.keepassxc.keepassxc", "com.markmcguill.strongbox.mac", "com.dashlane.dashlanephonefinal", "com.keepassium.mac"]),
            (.settings, ["com.apple.ActivityMonitor", "com.apple.DiskUtility", "com.apple.MigrateAssistant", "com.apple.installer"])]
        for (expected, ids) in never { for id in ids where AppUseRules.block(AppUseApp(name: "X", bundleID: id, pid: 77)) != expected { print("  \(id)"); return false } }
        return true
    }
    check("App use guard: an app no list knows is told by what its bundle says it is") {
        func plist(schemes: [String] = [], files: [String] = [], role: String = "Editor", category: String? = nil) -> [String: Any] {
            var info: [String: Any] = ["CFBundleURLTypes": [["CFBundleURLSchemes": schemes]], "CFBundleDocumentTypes": [["CFBundleTypeExtensions": files, "CFBundleTypeRole": role]]]
            info["LSApplicationCategoryType"] = category
            return info
        }
        let signs: [(AppUseRules.Block, AppUseRules.Bundle)] = [
            (.passwords, .init(extensions: ["com.apple.authentication-services-credential-provider-ui"])), (.passwords, .init(info: plist(schemes: ["otpauth"]))), (.passwords, .init(info: plist(files: ["kdbx"]))),
            (.remote, .init(info: plist(schemes: ["VNC"]))), (.remote, .init(info: plist(files: ["rdp"]))), (.remote, .init(entitlements: ["com.apple.security.virtualization"])), (.remote, .init(entitlements: ["com.apple.security.hypervisor"])),
            (.commands, .init(info: plist(role: "Shell"))), (.commands, .init(info: plist(schemes: ["ssh"]))), (.commands, .init(info: plist(category: "public.app-category.developer-tools"))),
            (.settings, .init(path: "/System/Applications/Utilities/New Tool.app")), (.settings, .init(path: "/System/Library/CoreServices/Installer.app")), (.browser, .init(info: plist(schemes: ["https"])))]
        for (expected, bundle) in signs where AppUseRules.declared(bundle) != expected { print("  \(expected) \(bundle)"); return false }
        return AppUseRules.declared(.init(path: "/Applications/Numbers.app", info: plist(schemes: ["numbers"], files: ["numbers", "csv"], category: "public.app-category.productivity"), extensions: ["com.apple.quicklook.preview"], entitlements: ["com.apple.security.app-sandbox"])) == nil
    }

    // MARK: 5. Stop and pause inside a step

    await checkAsync("App use guard: Stop, a pause, the switch or the end of the answer count right before the action, inside the step") {
        func attempt(_ change: @escaping @Sendable (World) -> Void) async -> (AppUseReply, [String], [RunAction]) {
            let directory = root.appendingPathComponent("app-use-stop-\(UUID().uuidString)", isDirectory: true)
            try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let journal = try? Executor(baseDirectory: directory)
            let w = World(journal: journal), r = await w.see()
            w.app.onAction { _ in change(w) }
            let done = await w.act("set", r.ref("Strom"), "1")
            return (done, w.app.steps, (try? await journal?.runActions(run: w.turn.writes.turnID ?? UUID())) ?? [])
        }
        let paused = await attempt { w in w.stage.gate.mutate { $0 = .paused } }, stopped = await attempt { w in w.stage.gate.mutate { $0 = .stopped } }
        let off = await attempt { w in w.allowed.mutate { $0 = false } }, ended = await attempt { w in w.turn.cancelWrites() }
        return paused.0.status == "paused" && !paused.0.tell.isEmpty && stopped.0.status == "cancelled" && off.0.status == "unavailable" && ended.0.status == "cancelled"
            && [paused, stopped, off, ended].allSatisfy { $0.1.isEmpty && !$0.2.contains { $0.state == .done } }
    }
    check("App use guard: a menu that had to be opened is asked again before the option is pressed, and closed when the answer is no") {
        final class Menu: @unchecked Sendable { var shown = false, log: [String] = [] }
        func choose(_ option: String, go answers: [Bool], shows: Bool = true, isOpen: Bool = false, enabled: Bool = true) -> (String, [String]) {
            let menu = Menu()
            menu.shown = isOpen
            var answers = answers[...]
            let choice = AppUseChoice<String>(options: { menu.shown ? [("PDF …", enabled, "pdf"), ("PDF für alle senden", true, "all")] : [] },
                                              open: { menu.log.append("open"); menu.shown = shows }, settle: { menu.log.append("wait") }, press: { menu.log.append("press \($0)") },
                                              close: { menu.log.append("close"); menu.shown = false }, go: { answers.popFirst() ?? false })
            do { return (try choice.choose(option), menu.log) } catch { return ("\(error)", menu.log) }
        }
        let fine = choose("pdf", go: [true, true]), early = choose("pdf", go: [false]), late = choose("pdf", go: [true, false])
        let open = choose("pdf", go: [true], isOpen: true), part = choose("PDF für", go: [true, true]), grey = choose("pdf", go: [true, true], enabled: false)
        return fine == ("PDF …", ["open", "wait", "press pdf"]) && early == ("interrupted", []) && late == ("interrupted", ["open", "wait", "close"]) && open.1 == ["press pdf"]
            && part.0.hasPrefix("noSuchItem") && part.1 == ["open", "wait", "close"] && grey.0.hasPrefix("noSuchItem") && grey.1 == ["open", "wait", "close"]
            // 6. It was pressed and no menu came: nobody says that nothing was done.
            && choose("pdf", go: [true, true], shows: false) == ("unclear", ["open", "wait"])
    }

    // MARK: 6. After a press

    await checkAsync("App use guard: pressed and no menu came is unclear, also when something changed, and no ref counts after it") {
        let w = World(), r = await w.see()
        w.app.hideMenu(of: 7)
        w.app.onAction { app in app.change(2) { $0.fact.value = "Gesendet" } }
        let done = await w.act("pick", r.ref("Währung"), "Dollar"), again = await w.act("pick", r.ref("Währung"), "Dollar"), look = await w.use(["action": "see"])
        return done.status == "unclear" && done.json["done"] as? Bool == false && done.json["dispatched"] as? Bool == true && done.text.contains("Gesendet") && !done.text.contains("Nothing was done")
            && !done.changed.contains { $0.hasPrefix("@") } && again.status == "stale_ref" && !look.isError && w.app.steps.count == 1
    }

    // MARK: 8. The text of a step

    await checkAsync("App use guard: text the card cannot show is refused before anyone is asked") {
        let w = World(answer: { _ in .once }), r = await w.see()
        let hidden = ["Hallo" + String(repeating: "\u{200D}", count: 50_000), "Hallo\u{AD}", "a\u{200C}b", "1\u{200D}2", "Ha\u{FE0F}llo", "a\u{E0100}", "x\u{3164}", "x\u{115F}", "x\u{2800}y", "a\u{034F}b", "\u{E0041}a",
                      "a\u{202E}b", "a\u{7}b", "e" + String(repeating: "\u{0301}", count: 5), "\u{200D}", "\u{1F469}\u{200D}"]
        for text in hidden { let done = await w.act("set", r.ref("Strom"), text); guard done.status == "invalid_arguments" else { print("  \(text.unicodeScalars.map { String($0.value, radix: 16) }.prefix(6))"); return false } }
        let long = await w.act("set", r.ref("Strom"), String(repeating: "ä", count: 2001)), fits = await w.act("set", r.ref("Strom"), String(repeating: "ä", count: 2000))
        guard long.status == "invalid_arguments", !fits.isError, w.app.steps.count == 1, w.stepCards.count == 1 else { return false }
        for text in ["👩‍👩‍👧 ❤️ 👍🏽", "می‌خواهم", "क्‍ष", "Zürich, 12 €", "e\u{0301}"] { let done = await w.act("set", (await w.see()).ref("Strom"), text); guard !done.isError else { print("  refused: \(text)"); return false } }
        return true
    }
    await checkAsync("App use guard: spaces, tabs and lines nobody would notice stand on the card as signs") {
        let w = World(DemoAppOperator(root: World.window([Node(41, AppNode(role: "AXTextArea", name: "Notiz", value: "", settable: ["AXValue"]))])), answer: { _ in .once }), r = await w.see()
        await w.act("set", r.ref("Notiz"), " Hallo Welt\t   \u{A0}x\nEnde ")
        return w.stepCards.first?.message.contains("␣Hallo Welt⇥␣␣␣␣x ⏎ Ende␣") == true
    }

    // MARK: 9. Statuses the brake and the receipt know

    check("App use guard: every status app_use returns before a step is a no-effect status for the receipt and for pippa-assist") {
        let checkout = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard let tool = try? String(contentsOf: checkout.appendingPathComponent("app/Sources/PippaCore/MCP/PippaMCPAppUse.swift"), encoding: .utf8),
              let assist = try? String(contentsOf: checkout.appendingPathComponent("runtime/pippa-tools/pippa-assist.ts"), encoding: .utf8),
              let open = assist.range(of: "const NATIVE_NO_EFFECT = new Set(["), let close = assist.range(of: "]);", range: open.upperBound..<assist.endIndex),
              let literal = try? NSRegularExpression(pattern: #"(?:refused\([a-z]+, |notDone\()"([a-z_]+)""#) else { return false }
        let listed = String(assist[open.upperBound..<close.lowerBound])
        let own = Set(literal.matches(in: tool, range: NSRange(tool.startIndex..., in: tool)).compactMap { Range($0.range(at: 1), in: tool).map { String(tool[$0]) } })
        let missing = own.union(["not_dispatched", "needs_access", "denied"]).filter { status in
            let text = String(decoding: try! JSONSerialization.data(withJSONObject: ["done": false, "status": status, "dispatched": false]), as: UTF8.self)
            return !listed.contains("\"\(status)\"") || PiTurnReceipt.classify(tool: "mcp__pippa__app_use", isError: true, result: ["content": [["type": "text", "text": text]]]) != .blocked
        }
        if !missing.isEmpty { print("  not in both no-effect lists: \(missing.sorted())") }
        return own.isSuperset(of: ["paused", "handoff_required", "stale_ref", "blocked"]) && missing.isEmpty
    }

    // MARK: The script for a real window

    await checkAsync("App use guard: the script for the real test app runs through with its invented twin") { await runAppUseScript(InventedTestApp(), quiet: true) == 0 }

    // MARK: 10. The frame

    check("App use guard: the frame goes where its window goes, and goes away with it") {
        let app = DemoAppOperator.numbers, place = CGRect(x: 420, y: 240, width: 180, height: 22)
        let window = AppUseWindow(number: 7, pid: app.pid, bounds: CGRect(x: 100, y: 100, width: 800, height: 600)), other = AppUseWindow(number: 8, pid: 99, bounds: CGRect(x: 400, y: 200, width: 300, height: 300))
        let pill = AppUseWindow(number: 9, pid: 1, layer: 25, bounds: other.bounds)
        func at(_ x: CGFloat, _ y: CGFloat, width: CGFloat = 800) -> AppUseWindow { AppUseWindow(number: 7, pid: app.pid, bounds: CGRect(x: x, y: y, width: width, height: 600)) }
        guard let anchor = AppUseAnchor(place, of: app, in: [other, window]) else { return false }
        return anchor.place(in: [window, other]) == place && anchor.place(in: [at(150, 90)]) == place.offsetBy(dx: 50, dy: -10)
            && anchor.place(in: []) == nil && anchor.place(in: [other, window]) == nil && anchor.place(in: [pill, window], except: [9]) == place && anchor.place(in: [at(100, 100, width: 700)]) == nil
            && AppUseAnchor(place, of: app, in: [other]) == nil && AppUseAnchor(place, of: app, in: [at(700, 500)]) == nil
    }
}

/// The card's words for a place, without repeating them in each check.
enum AppPlaceSample {
    static func row(_ row: Int, _ column: Int) -> String { AppPlace(row: row, column: column).title }
}
