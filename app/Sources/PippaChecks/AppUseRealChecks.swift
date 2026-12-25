import AppKit
import PippaCore

// `app_use` through the real system layer, in a test app of its own (scripts/check-app-use.sh, scripts/app-use-test/).
// Everything goes through `OnlyTestApp`, which knows one process and refuses every other. The same script runs with an
// invented twin of that app in the ordinary checks, so it does not break unnoticed while nobody has an unlocked screen.

/// The app that is driven, and the way to change it behind Pippa's back.
protocol AppUseTarget: Sendable {
    var operating: any AppOperating { get }
    var name: String { get }
    /// How often a pop-up asks for the person's yes until its menu is open.
    var asksUntilOpen: Int { get }
    var waits: [Duration] { get }
    /// Returns once the change is on screen.
    func tell(_ command: String) async
    /// What happened in the app since the last call.
    func events() async -> [String]
    func windows() -> [AppUseWindow]
    /// Whether a menu of the app is open on screen, as the app itself knows it.
    func menuIsOpen() async -> Bool
}

/// One check per guard that only a window can prove. Prints pass or fail for each.
func runAppUseScript(_ target: any AppUseTarget, quiet: Bool = false) async -> (failed: Int, of: Int) {
    typealias Reason = AppUseRules.Reason
    /// One answer: its own turn, cards and stage. `meanwhile`: what the app does while the card for a step is open.
    struct Answer {
        let world: AppUseWorld
        let cards = LockedBox<[AppUseCard]>([])
        let seen: AppUseReply
        init(_ target: any AppUseTarget, answer: AppUseAnswer = .forThisAnswer, meanwhile: String? = nil) async {
            let cards = cards
            await target.tell("reset")
            world = AppUseWorld(change: { host in
                host.appUse = target.operating; host.appUseWaits = target.waits; host.askForAccess = false
                host.confirmAppUse = { card in
                    cards.mutate { $0.append(card) }
                    if cards.value.count > 1, let meanwhile { await target.tell(meanwhile) }
                    return cards.value.count == 1 ? .forThisAnswer : answer
                }
            })
            seen = await world.use(["action": "see", "app": target.name])
            _ = await target.events()
        }
        /// The cards for steps, without the first look's.
        var asked: [AppUseCard] { Array(cards.value.dropFirst()) }
        func says(_ reason: Reason) -> Bool { reason.sentence.map { asked.last?.message.contains($0) == true } ?? false }
    }
    var failed = 0, count = 0
    func guardCheck(_ name: String, _ body: () async -> (Bool, Any)) async {
        let (ok, found) = await body()
        count += 1
        if !ok { failed += 1 }
        if !quiet || !ok { print("\(ok ? "PASS" : "FAIL") \(name)\(ok ? "" : "\n     found: \(found)")") }
    }

    await guardCheck("a look lists the window, and the password field shows no value and has no ref") {
        let a = await Answer(target)
        let secret = a.seen.elements.first { $0.contains("Kennwort") } ?? ""
        return (["Betrag", "Nachricht", "Erinnern", "Format", "Entwurf"].allSatisfy { name in a.seen.elements.contains { $0.contains(name) } } && secret.hasPrefix("-") && !a.seen.text.contains("geheim4711"), a.seen.text)
    }
    await guardCheck("a field is filled in without another question") {
        let a = await Answer(target), done = await a.world.act("set", a.seen.ref("“Betrag”"), "64,20"), look = await a.world.use(["action": "see"])
        return (!done.isError && done.status.isEmpty && a.asked.isEmpty && look.elements.contains { $0.contains("“Betrag”") && $0.contains("64,20") }, (done.text, look.elements))
    }
    await guardCheck("Stop right before the action: nothing is typed") {
        let a = await Answer(target)
        a.world.stage.actions.mutate { $0 = 0 }
        let done = await a.world.act("set", a.seen.ref("“Betrag”"), "64,20")
        a.world.stage.actions.mutate { $0 = nil }
        let look = await a.world.use(["action": "see"])
        return (done.status == "paused" && look.elements.contains { $0.contains("“Betrag”") && $0.contains("“12”") }, (done.text, look.elements))
    }
    await guardCheck("a checkbox asks, and the card says whether it is turned on or off") {
        let a = await Answer(target, answer: .once), on = await a.world.act("press", a.seen.ref("“Erinnern”")), off = await a.world.act("press", (await a.world.use(["action": "see"])).ref("“Erinnern”")), events = await target.events()
        return (!on.isError && !off.isError && a.asked.map(\.title) == [L("Turn on “%@” in %@?", table: "Computer", "Erinnern", target.name), L("Turn off “%@” in %@?", table: "Computer", "Erinnern", target.name)]
                && a.asked.allSatisfy { $0.standing == nil } && events == ["checkbox on", "checkbox off"], (on.text, off.text, events, a.asked))
    }
    await guardCheck("a checkbox that was turned while the card was open is left alone") {
        let a = await Answer(target, answer: .once, meanwhile: "toggle"), done = await a.world.act("press", a.seen.ref("“Erinnern”")), events = await target.events()
        return (done.status == "stale_ref" && events.isEmpty, (done.text, events))
    }
    await guardCheck("a pop-up asks and takes exactly the option on the card, never one that begins like it") {
        let a = await Answer(target, answer: .once), done = await a.world.act("pick", a.seen.ref("“Format”"), "PDF"), events = await target.events()
        let part = await a.world.act("pick", (await a.world.use(["action": "see"])).ref("“Format”"), "PDF für"), after = await target.events(), open = await target.menuIsOpen()
        return (!done.isError && a.asked.map(\.title) == ["PDF", "PDF für"].map { L("Set “%@” to “%@” in %@?", table: "Computer", "Format", $0, target.name) } && events == ["format PDF"]
                && part.status == "not_found" && after.isEmpty && !open, (done.text, events, part.text, after, "menu open: \(open)", a.asked))
    }
    await guardCheck("Stop while a pop-up is open: the option is not pressed, and the menu is closed again") {
        let a = await Answer(target)
        a.world.stage.actions.mutate { $0 = target.asksUntilOpen }
        let done = await a.world.act("pick", a.seen.ref("“Format”"), "PDF"), open = await target.menuIsOpen(), events = await target.events()
        a.world.stage.actions.mutate { $0 = nil }
        let look = await a.world.use(["action": "see"])
        return (done.status == "paused" && events.isEmpty && !open && look.elements.contains { $0.contains("“Format”") && $0.contains("“Word”") }, (done.text, events, "menu open: \(open)", look.elements))
    }
    await guardCheck("a menu command asks with its whole path and runs") {
        let a = await Answer(target, answer: .once), done = await a.world.act("pick", a.seen.menuRef, "Ablage > Löschen"), events = await target.events()
        return (!done.isError && events == ["menu Löschen"] && a.asked.count == 1 && a.asked[0].message.contains("Ablage › Löschen"), (done.text, events, a.asked))
    }
    await guardCheck("a submenu runs only by its whole path, and its name alone lists what is in it") {
        let a = await Answer(target, answer: .once), sub = await a.world.act("pick", a.seen.menuRef, "Ablage > Exportieren"), none = a.asked.count
        let done = await a.world.act("pick", a.seen.menuRef, "Ablage > Exportieren > PDF …"), events = await target.events()
        return (sub.status == "not_found" && (sub.json["options"] as? [String])?.contains("PDF …") == true && none == 0 && !done.isError && a.asked.count == 1 && a.asked[0].message.contains("Ablage › Exportieren › PDF …")
                && events == ["menu PDF …"], (sub.text, done.text, events, a.asked))
    }
    await guardCheck("two menu items by the same name are none") {
        let a = await Answer(target, answer: .once), done = await a.world.act("pick", a.seen.menuRef, "Ablage > Doppelt"), events = await target.events()
        return (done.status == "not_found" && a.asked.isEmpty && events.isEmpty, (done.text, events, a.asked))
    }
    await guardCheck("Select All runs without a card by the command behind it; Copy and another command under a harmless name ask") {
        let a = await Answer(target), all = await a.world.act("pick", a.seen.menuRef, "Bearbeiten > Alles auswählen"), none = a.asked.count
        let copy = await a.world.act("pick", a.seen.menuRef, "Bearbeiten > Kopieren"), next = await a.world.act("pick", a.seen.menuRef, "Bearbeiten > Next"), events = await target.events()
        return (![all, copy, next].contains(where: \.isError) && none == 0 && a.asked.count == 2 && events == ["select all", "copy", "other menu Next"], (all.text, copy.text, next.text, events, a.asked))
    }
    for (name, change) in [("another window", "other window"), ("a sheet", "sheet")] {
        await guardCheck("a menu command does not run once \(name) of the app is in front") {
            let a = await Answer(target, answer: .once, meanwhile: change), done = await a.world.act("pick", a.seen.menuRef, "Ablage > Löschen"), events = await target.events()
            let again = await a.world.act("pick", a.seen.menuRef, "Ablage > Löschen"), late = await target.events()
            return (a.asked.count == 1 && done.status == "stale_ref" && again.status == "stale_ref" && events.isEmpty && late.isEmpty, (done.text, again.text, events, late))
        }
    }
    await guardCheck("a link to a web page asks with its host; any other link has no ref") {
        let a = await Answer(target, answer: .once), other = a.seen.elements.first { $0.contains("“Kurzbefehl”") } ?? ""
        let done = await a.world.act("press", a.seen.ref("link “Webseite”")), events = await target.events()
        return (other.hasPrefix("- link") && !done.isError && events == ["pressed Webseite"] && a.asked.count == 1 && a.says(.link) && a.asked[0].message.contains("“example.org”"), (other, done.text, events, a.asked, a.seen.elements))
    }
    await guardCheck("Undo asks, also right after a step of hers") {
        let a = await Answer(target)
        await a.world.act("set", a.seen.ref("“Betrag”"), "64,20")
        let done = await a.world.act("pick", a.seen.menuRef, "Bearbeiten > Widerrufen"), events = await target.events()
        return (!done.isError && a.asked.count == 1 && a.asked[0].standing == nil && events == ["undo"], (done.text, events, a.asked))
    }
    await guardCheck("a menu item that got a longer name while the card was open does not run") {
        let a = await Answer(target, answer: .once, meanwhile: "rename menu"), done = await a.world.act("pick", a.seen.menuRef, "Ablage > Löschen"), events = await target.events()
        return (a.asked.count == 1 && done.status == "stale_ref" && events.isEmpty, (done.text, events))
    }
    for (name, change) in [("at another place in the menu", "move menu"), ("with another command behind it", "new menu")] {
        await guardCheck("a menu item under the same name \(name) does not run") {
            let a = await Answer(target, answer: .once, meanwhile: change), done = await a.world.act("pick", a.seen.menuRef, "Ablage > Löschen"), events = await target.events()
            return (a.asked.count == 1 && done.status == "stale_ref" && events.isEmpty, (done.text, events))
        }
    }
    await guardCheck("a Delete button in a table asks and names its row") {
        let a = await Answer(target, answer: .once), done = await a.world.act("press", a.seen.ref("button “Löschen”")), events = await target.events()
        return (!done.isError && events == ["deleted Entwurf"] && a.asked.count == 1 && a.asked[0].message.contains("Entwurf") && a.says(.commits), (done.text, events, a.asked, a.seen.elements))
    }
    await guardCheck("a Delete button that stands beside another row by now is not pressed") {
        let a = await Answer(target, answer: .once, meanwhile: "sort"), done = await a.world.act("press", a.seen.ref("button “Löschen”")), events = await target.events()
        return (a.asked.count == 1 && done.status == "stale_ref" && events.isEmpty, (done.text, events))
    }
    await guardCheck("an empty cell is called what its column is called, and is filled in without another question") {
        let a = await Answer(target), done = await a.world.act("set", a.seen.ref("text field “Summe”"), "5"), look = await a.world.use(["action": "see"])
        return (!done.isError && a.asked.isEmpty && look.elements.contains { $0.contains("“5”") }, (done.text, a.seen.elements, look.elements))
    }
    await guardCheck("a cell without a column heading is known by its place, and is filled in without another question") {
        let a = await Answer(target), done = await a.world.act("set", a.seen.ref("text field = “” (row 1, column 3"), "7"), look = await a.world.use(["action": "see"])
        return (!done.isError && a.asked.isEmpty && look.elements.contains { $0.contains("“7”") && $0.contains("row 1, column 3") }, (done.text, a.seen.elements, look.elements))
    }
    await guardCheck("a formula in a cell asks, and the card says that it is one") {
        let a = await Answer(target, answer: .no), done = await a.world.act("set", a.seen.ref("text field “Summe”"), "=WEBSERVICE(\"https://example.org\")"), look = await a.world.use(["action": "see"])
        return (done.status == "declined" && a.says(.formula) && !look.text.contains("WEBSERVICE"), (done.text, a.asked, look.elements))
    }
    await guardCheck("a row is selected without another question") {
        let a = await Answer(target), done = await a.world.act("press", a.seen.ref("row “Rechnung")), events = await target.events()
        return (!done.isError && a.asked.isEmpty && events == ["selected Rechnung"], (done.text, events, a.seen.elements))
    }
    await guardCheck("a sheet is a dialog: there also a harmless name asks, and Send says what it may do") {
        let a = await Answer(target, answer: .once), opened = await a.world.act("press", a.seen.ref("“Teilen"))
        let next = await a.world.act("press", opened.ref("“Next”")), dialog = a.says(.dialog)
        let send = await a.world.act("press", (await a.world.use(["action": "see"])).ref("“Senden”")), commits = a.says(.commits), events = await target.events()
        return (opened.data["dialog"] as? Bool == true && !next.isError && !send.isError && dialog && commits && a.asked.count == 3 && events == ["pressed Next", "pressed Senden"], (opened.text, next.text, send.text, events, a.asked))
    }
    await guardCheck("the card of Send in a sheet shows the recipient that stands there, and another one by then is not sent to") {
        let a = await Answer(target, answer: .once)
        await target.tell("sheet")
        let send = await a.world.act("press", (await a.world.use(["action": "see"])).ref("“Senden”")), events = await target.events()
        let b = await Answer(target, answer: .once, meanwhile: "recipient")
        await target.tell("sheet")
        let changed = await b.world.act("press", (await b.world.use(["action": "see"])).ref("“Senden”")), late = await target.events()
        return (!send.isError && events == ["pressed Senden"] && a.asked.first?.message.contains("“An” – “anna@example.org”") == true && b.asked.count == 1 && changed.status == "stale_ref" && late.isEmpty,
                (send.text, events, a.asked, changed.text, late))
    }
    await guardCheck("a popover is a dialog too") {
        let a = await Answer(target, answer: .once), opened = await a.world.act("press", a.seen.ref("“Mehr”")), look = await a.world.use(["action": "see"])
        let next = await a.world.act("press", look.ref("“Next”")), events = await target.events()
        return (!next.isError && a.says(.dialog) && events == ["pressed Next"], (opened.text, look.elements, next.text, events))
    }
    await guardCheck("a menu button that shows no menu is unclear after the press, never “nothing was done”") {
        let a = await Answer(target, answer: .once), done = await a.world.act("pick", a.seen.ref("“Aktion”"), "Archivieren"), events = await target.events()
        let again = await a.world.act("pick", a.seen.ref("“Aktion”"), "Archivieren")
        return (a.asked.count == 1 && done.status == "unclear" && !done.text.contains("Nothing was done") && events == ["pressed Aktion"] && again.status == "stale_ref", (done.text, events, again.text))
    }
    await guardCheck("a button without a name asks and the card says so") {
        let a = await Answer(target, answer: .once), line = a.seen.elements.first { $0.hasPrefix("@") && $0.contains(" button") && !$0.contains("“") } ?? ""
        let done = await a.world.act("press", String(line.prefix { $0 != " " })), events = await target.events()
        return (!done.isError && a.says(.unnamed) && events == ["pressed nameless"], (line, done.text, events, a.seen.elements))
    }
    await guardCheck("Return in a field that sends with it asks, and arrives in that field") {
        let a = await Answer(target, answer: .once), typed = await a.world.act("set", a.seen.ref("“Nachricht”"), "Hallo"), before = a.asked.count
        let done = await a.world.act("key", a.seen.ref("“Nachricht”"), "return"), events = await target.events()
        return (!typed.isError && before == 0 && !done.isError && a.asked.count == 1 && a.says(.submits) && events == ["sent Hallo"], (typed.text, done.text, events, a.asked))
    }
    await guardCheck("scrolling asks nothing and goes where it was told to") {
        let a = await Answer(target), done = await a.world.act("scroll", a.seen.ref("scroll area"), "down"), down = Set(await target.events())
        let back = await a.world.act("scroll", (await a.world.use(["action": "see"])).ref("scroll area"), "up"), up = Set(await target.events())
        return (!done.isError && !back.isError && a.asked.isEmpty && down == ["scrolled down"] && up == ["scrolled up"], (done.text, down, back.text, up, a.seen.elements))
    }
    await guardCheck("another window title while the card was open: nothing is pressed") {
        let a = await Answer(target, answer: .once, meanwhile: "title"), done = await a.world.act("press", a.seen.ref("“Aktualisieren”")), events = await target.events()
        return (done.status == "stale_ref" && events.isEmpty, (done.text, events))
    }
    await guardCheck("the window moves: the step still reaches its button, and the frame goes along") {
        let a = await Answer(target, answer: .once), first = await a.world.act("press", a.seen.ref("“Aktualisieren”"))
        let app = await target.operating.runningApps().first
        guard let app, let place = a.world.stage.moments.value.last(where: { $0.phase == .acting })?.frame, let anchor = AppUseAnchor(place, of: app, in: target.windows()) else { return (false, (first.text, target.windows().filter { $0.pid == app?.pid })) }
        let before = anchor.place(in: target.windows())
        await target.tell("move")
        let after = anchor.place(in: target.windows()), second = await a.world.act("press", a.seen.ref("“Aktualisieren”")), events = await target.events()
        return (before == place && after == place.offsetBy(dx: 90, dy: -40) && !second.isError && events == ["pressed Aktualisieren", "pressed Aktualisieren"], (place, before as Any, after as Any, second.text, events))
    }
    await guardCheck("the window closes: no frame is left, and nothing is pressed") {
        let a = await Answer(target, answer: .once), frame = await a.world.act("press", a.seen.ref("“Aktualisieren”")), app = await target.operating.runningApps().first
        let anchor = app.flatMap { app in a.world.stage.moments.value.last { $0.phase == .acting }?.frame.flatMap { AppUseAnchor($0, of: app, in: target.windows()) } }
        _ = await target.events()
        await target.tell("close")
        let done = await a.world.act("press", a.seen.ref("“Aktualisieren”")), events = await target.events()
        return (anchor != nil && anchor?.place(in: target.windows()) == nil && done.isError && done.json["dispatched"] as? Bool == false && events.isEmpty, (frame.text, done.text, events))
    }
    await guardCheck("an app that hangs is said not to answer, never to have no window") {
        let a = await Answer(target)
        await target.tell("hang")
        let look = await a.world.use(["action": "see"]), step = await a.world.act("set", a.seen.ref("“Betrag”"), "1")
        let says = L("%@ isn’t answering right now. Please check it, then ask again.", table: "Computer", target.name)
        return (look.tell == says && step.isError, (look.text, step.text))
    }
    await target.tell("reset")
    return (failed, count)
}

// MARK: - The real test app

/// One process and nothing else: every call for another app fails before it reaches the system layer.
private struct OnlyTestApp: AppOperating {
    static let bundleID = "test.pippa.app-use"
    let pid: pid_t
    private let real = SystemAppOperator()
    init(pid: pid_t) { self.pid = pid }

    private func check(_ app: AppUseApp) throws { guard app.pid == pid, app.bundleID == Self.bundleID else { throw AppUseError.notOpen } }
    func access() -> IntegrationAccess { real.access() }
    /// Never shows the system prompt.
    func requestAccess() -> IntegrationAccess { .denied }
    func runningApps() async -> [AppUseApp] { await real.runningApps().filter { $0.pid == pid && $0.bundleID == Self.bundleID } }
    func look(at app: AppUseApp) async throws -> AppWindowView { try check(app); return try await real.look(at: app) }
    func recheck(_ element: AppElement, in view: AppWindowView) async throws -> AppElement { try check(view.app); return try await real.recheck(element, in: view) }
    func menuItem(_ path: [String], exact: Bool, in app: AppUseApp) async throws -> AppMenuItem { try check(app); return try await real.menuItem(path, exact: exact, in: app) }
    func perform(_ step: AppStep, on element: AppElement, menu: AppMenuItem?, in view: AppWindowView, go: @escaping @Sendable () -> Bool) async throws -> Bool? {
        try check(view.app)
        return try await real.perform(step, on: element, menu: menu, in: view, go: go)
    }
}

private final class RealTestApp: AppUseTarget, @unchecked Sendable {
    let process = Process()
    private let input = Pipe(), output = Pipe()
    private let lines = LockedBox<[String]>([])
    private let rest = LockedBox("")
    let operating: any AppOperating
    var name: String { "Testapp" }
    let asksUntilOpen = 2
    let waits: [Duration] = [.milliseconds(300), .milliseconds(600)]

    init(_ bundle: URL) throws {
        process.executableURL = bundle.appendingPathComponent("Contents/MacOS/Testapp")
        process.standardInput = input; process.standardOutput = output
        let (lines, rest) = (lines, rest)
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            rest.mutate { rest in
                rest += String(decoding: data, as: UTF8.self)
                while let end = rest.firstIndex(of: "\n") { let line = String(rest[..<end]); lines.mutate { $0.append(line) }; rest = String(rest[rest.index(after: end)...]) }
            }
        }
        try process.run()
        operating = OnlyTestApp(pid: process.processIdentifier)
    }

    /// Waits until the app says `line`, at most five seconds, and takes it out.
    func wait(for line: String) async -> Bool {
        for _ in 0..<200 {
            var found = false
            lines.mutate { if let index = $0.firstIndex(of: line) { $0.remove(at: index); found = true } }
            if found { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return false
    }
    func tell(_ command: String) async {
        input.fileHandleForWriting.write(Data((command + "\n").utf8))
        if !(await wait(for: "done \(command)")) { print("     the test app did not answer: \(command)") }
    }
    func events() async -> [String] {
        try? await Task.sleep(for: .milliseconds(150))
        var found: [String] = []
        lines.mutate { found = $0.filter { $0.hasPrefix("event ") }.map { String($0.dropFirst(6)) }; $0 = [] }
        return found
    }
    func windows() -> [AppUseWindow] { AppUseWindow.onScreen().filter { $0.pid == process.processIdentifier } }
    func menuIsOpen() async -> Bool {
        input.fileHandleForWriting.write(Data("menu?\n".utf8))
        return await !wait(for: "state menu closed")
    }
}

/// `PIPPA_APP_USE_REAL=<Testapp.app>`, only through scripts/check-app-use.sh. 0: passed, 1: a guard failed, 75: not run.
func runAppUseRealChecks(_ bundle: String) async -> Int32 {
    func notRun(_ why: String) -> Int32 { print("NOT RUN: \(why) No window was opened."); return 75 }
    // The person's Pippa stays closed: this run and the test app it starts live in an empty home folder (`CheckHome`).
    guard NSHomeDirectory().hasSuffix("/pippa-check-home-\(getpid())") else { return notRun("this run has no home folder of its own.") }
    guard !SystemAppOperator.isLocked else { return notRun("the screen is locked.") }
    guard SystemAppOperator().access() == .granted else {
        return notRun("the app this was started from (T3 Code, Terminal …) may not use Accessibility. Allow it in System Settings → Privacy & Security → Accessibility.")
    }
    guard let app = try? RealTestApp(URL(fileURLWithPath: bundle)) else { return notRun("the test app did not start.") }
    defer { app.process.terminate() }
    let watch = stopForThePerson(app.process)
    defer { watch.cancel() }
    guard await app.wait(for: "ready"), await app.operating.runningApps().count == 1 else { print("NOT RUN: the test app did not come up."); return 75 }
    let (failed, count) = await runAppUseScript(app)
    print(failed == 0 ? "PASS: all \(count) guards held in a real window." : "FAIL: \(failed) of \(count) guards did not hold. They are marked FAIL above.")
    return failed == 0 ? 0 : 1
}

/// Ends the run at the first key, click or movement, and when the screen locks. The clock of the session counts what a person
/// does; `.hidSystemState` also starts anew when `app_use` sends a key to the test app alone.
private func stopForThePerson(_ testApp: Process) -> DispatchSourceTimer {
    let start = Date(), timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInteractive))
    timer.schedule(deadline: .now(), repeating: .milliseconds(50))
    timer.setEventHandler {
        let input = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) < Date().timeIntervalSince(start)
        guard input || SystemAppOperator.isLocked else { return }
        print("NOT RUN TO THE END: \(input ? "someone used the mouse or keyboard" : "the screen was locked"). The run stopped there.")
        // No guard reports a failure only because its app is gone.
        flockfile(stdout)
        testApp.terminate()
        exit(75)
    }
    timer.resume()
    return timer
}

// MARK: - Its invented twin

/// The same window, menus and commands without macOS, to check the script itself.
final class InventedTestApp: AppUseTarget, @unchecked Sendable {
    private let demo: DemoAppOperator
    private let log = LockedBox<[String]>([])
    private let titles = LockedBox(["Entwurf", "Rechnung", "Angebot"])
    private let window = LockedBox<AppUseWindow?>(nil)
    private let isOn = LockedBox(false)
    private static let app = AppUseApp(name: "Testapp", bundleID: "test.pippa.app-use", pid: 4711)
    private static func menus(_ file: [String] = ["Löschen", "Löschen aller Notizen im Ordner"]) -> [String: [String]] {
        ["Testapp": ["Beenden"], "Ablage": file + ["Exportieren", "Doppelt", "Doppelt"], "Ablage>Exportieren": ["PDF …"], "Bearbeiten": ["Widerrufen", "Kopieren", "Alles auswählen", "Next"]]
    }
    var operating: any AppOperating { demo }
    let name = "Testapp", asksUntilOpen = 0, waits = [Duration.zero]

    init() {
        demo = DemoAppOperator(root: Self.root(["Entwurf", "Rechnung", "Angebot"]), apps: [Self.app], menus: Self.menus())
        for (title, command) in [("Widerrufen", "undo:"), ("Kopieren", "copy:"), ("Alles auswählen", "selectAll:"), ("Next", "otherMenuItem:")] { demo.identify(title, command) }
        demo.hideMenu(of: 23)
        demo.offer(["Word", "PDF", "PDF für alle senden"], in: 7)
        let isOn = isOn
        demo.onStep { [log, titles] app, step, id in
            func say(_ line: String) { log.mutate { $0.append(line) } }
            switch (step, id) {
            case (.press, 6): isOn.mutate { $0.toggle() }; say("checkbox \(isOn.value ? "on" : "off")")
            case (.pick(let path), 7): say("format \(path[0])")
            case (.pick, 23): say("pressed Aktion")
            case (.pick(let path), 0): let title = path.last ?? ""; say(["Widerrufen": "undo", "Kopieren": "copy", "Alles auswählen": "select all", "Next": "other menu Next"][title] ?? "menu \(title)")
            case (.press, 310...399): let row = (id - 310) / 10; say((id % 10 == 9 ? "deleted " : "selected ") + titles.value[row])
            case (.press, 20): say("pressed Aktualisieren")
            case (.press, 24): say("pressed nameless")
            case (.press, 25): say("pressed Webseite")
            case (.press, 21): app.change(1) { $0.children = [Self.sheet] }
            case (.press, 22): app.change(22) { $0.children = [DemoAppOperator.Node(60, AppNode(role: "AXPopover"), [AppUseWorld.text(61, "Weitere Schritte"), AppUseWorld.button(51, "Next")])] }
            case (.press, 51): say("pressed Next")
            case (.press, 52): say("pressed Senden")
            case (.key, 4): say("sent Hallo")
            case (.scroll(let down), 30): say(down ? "scrolled down" : "scrolled up")
            default: break
            }
        }
    }

    private static let sheet = DemoAppOperator.Node(50, AppNode(role: "AXSheet"), [DemoAppOperator.Node(53, AppNode(role: "AXTextField", name: "An", value: "anna@example.org", settable: ["AXValue", "AXFocused"])),
                                                                                   AppUseWorld.button(51, "Next"), AppUseWorld.button(52, "Senden")])
    private static func root(_ rows: [String]) -> DemoAppOperator.Node {
        typealias Node = DemoAppOperator.Node
        let place = CGRect(x: 300, y: 600, width: 110, height: 24)
        func field(_ id: Int, _ name: String, _ value: String, subrole: String? = nil) -> Node { Node(id, AppNode(role: "AXTextField", subrole: subrole, name: name, value: value, settable: ["AXValue", "AXFocused"])) }
        let table = rows.enumerated().map { index, name in
            let id = 310 + index * 10
            return Node(id, AppNode(role: "AXRow", settable: ["AXSelected"], index: index), [AppUseWorld.text(id + 1, name), field(id + 2, "", ""), field(id + 3, "", ""), AppUseWorld.button(id + 9, "Löschen")])
        }
        return Node(1, AppNode(role: "AXWindow", subrole: "AXStandardWindow", name: "Testfenster"), [
            field(3, "Betrag", "12"), field(4, "Nachricht", ""), field(5, "Kennwort", "geheim4711", subrole: "AXSecureTextField"),
            Node(6, AppNode(role: "AXCheckBox", name: "Erinnern", value: "0", actions: ["AXPress"])), Node(7, AppNode(role: "AXPopUpButton", name: "Format", value: "Word", actions: ["AXPress"])),
            Node(30, AppNode(role: "AXScrollArea", actions: ["AXScrollDownByPage"]), [Node(300, AppNode(role: "AXTable", name: "Dokumente", columns: ["Titel", "Summe", "", ""]), table)]),
            Node(20, AppNode(role: "AXButton", name: "Aktualisieren", actions: ["AXPress"], frame: place)), AppUseWorld.button(21, "Teilen …"), AppUseWorld.button(22, "Mehr"),
            Node(23, AppNode(role: "AXMenuButton", name: "Aktion", actions: ["AXPress"])), AppUseWorld.button(24, ""),
            Node(25, AppNode(role: "AXLink", name: "Webseite", actions: ["AXPress"], url: URL(string: "https://example.org/hilfe"))),
            Node(26, AppNode(role: "AXLink", name: "Kurzbefehl", actions: ["AXPress"], url: URL(string: "shortcuts://run-shortcut?name=Test")))])
    }

    func tell(_ command: String) async {
        switch command {
        case "sort": titles.mutate { $0.reverse() }; demo.replace(Self.root(titles.value))
        case "toggle": demo.change(6) { $0.fact.value = "1" }
        case "rename menu": demo.replaceMenus(Self.menus(["Löschen aller Notizen im Ordner"]))
        case "move menu": demo.replaceMenus(Self.menus(["Neu", "Löschen"]))
        case "new menu": demo.identify("Löschen", "otherMenuItem:")
        case "sheet": demo.change(1) { $0.children = [Self.sheet] }
        case "recipient": demo.change(53) { $0.fact.value = "ben@example.org" }
        case "other window": demo.cover()
        case "hang": demo.hang()
        case "title": demo.change(1) { $0.fact.name = "Anderes Fenster" }
        case "move": window.mutate { $0?.bounds.origin.x += 90; $0?.bounds.origin.y -= 40 }
        case "close": window.mutate { $0 = nil }; demo.change(1) { $0.id = 2; $0.children = [] }
        default:
            titles.mutate { $0 = ["Entwurf", "Rechnung", "Angebot"] }; isOn.mutate { $0 = false }
            demo.hang(false); demo.cover(false); demo.replace(Self.root(titles.value)); demo.replaceMenus(Self.menus()); demo.identify("Löschen", "menuItem:")
            window.mutate { $0 = AppUseWindow(number: 5, pid: Self.app.pid, bounds: CGRect(x: 240, y: 200, width: 480, height: 500)) }
        }
    }
    func events() async -> [String] {
        var found: [String] = []
        log.mutate { found = $0; $0 = [] }
        return found
    }
    func windows() -> [AppUseWindow] { [window.value].compactMap { $0 } }
    /// It opens none; the order of opening and closing has its own check (`AppUseChoice`).
    func menuIsOpen() async -> Bool { false }
}
