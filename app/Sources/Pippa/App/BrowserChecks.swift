import AppKit
import PippaCore
import WebKit

/// Pippa's browser on real pages (`Pippa --check-approvals`): invented shops, lists and notices from `BrowserLab`, one of
/// them hostile for each rule, with the real tool, web view and approvals, and nothing on the network.
@MainActor
enum BrowserChecks {
    static func run() async -> Int32 {
        var failures = 0
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("pippa-browser-checks-" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        // Each group has a server and browsers of its own, so they run at the same time, but not all: one process that serves seventy
        // pages is late for each of them, and what is measured then is this Mac.
        let waves: [[(String, (BrowserLab, URL) async -> [(Bool, String)])]] = [
            [("held", held), ("sending", sending), ("guards", guards), ("later", later)], [("lasting", lasting), ("covered", covered)],
            [("hanging", hanging), ("everyday", everyday), ("hands", hands), ("person", person), ("stored", stored), ("files", files), ("panel", panel)],
            [("vault", vault)], [("tasks", tasks)], [("conversations", conversations)],
        ]
        for wave in waves {
            let running = wave.map { name, group in
                Task { @MainActor () -> [(Bool, String)] in
                    guard let lab = await BrowserLab.start(BrowserLabPages.answer) else { return [(false, "browser lab: the local server starts")] }
                    defer { lab.stop() }
                    let folder = scratch.appendingPathComponent(name, isDirectory: true)
                    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    return await group(lab, folder)
                }
            }
            for group in running {
                for (isRight, name) in await group.value { print((isRight ? "✓ " : "✗ ") + "browser: " + name); failures += isRight ? 0 : 1 }
            }
        }
        print(failures == 0 ? "Browser checks passed." : "Browser checks failed: \(failures)")
        return failures == 0 ? 0 : 1
    }

    // MARK: What the yes for a site holds back

    private static func held(_ lab: BrowserLab, _ folder: URL) async -> [(Bool, String)] {
        var out: [(Bool, String)] = []
        /// A tab that does something else when it is clicked: the page `/trap/<kind>`.
        let traps: [(String, String, [String])] = [
            ("window", "opens a window", ["GET shop.example.org/window", "GET other.example.net/window"]),
            ("away", "leads to another site", ["GET other.example.net/"]),
            ("redirect", "leads to another site by a redirect", ["GET other.example.net/"]),
            ("file", "saves a file", ["GET shop.example.org/file/Rechnung.pdf"]),
            ("logout", "leads to an address that deletes", ["GET shop.example.org/account?action=delete"]),
        ]
        let running = traps.map { kind, does, never in
            Task { @MainActor () -> (Bool, String) in
                    let w = BrowserLabWorld(lab, files: folder.appendingPathComponent(kind))
                    await w.open("http://shop.example.org/trap/\(kind)")
                    w.allowClicks()
                    let result = await w.click("Preise")
                    let stopped = result.status == "blocked"
                    let over = !w.approvals.clicksAllowed(on: URL(string: "http://shop.example.org/")!, conversation: "lab", turn: w.turn.id)
                    let quiet = never.filter { kind != "file" && lab.got($0) > 0 }
                    w.site = .no
                    let next = await w.click("Preise")
                    let isRight = stopped && over && quiet.isEmpty && w.tab.popupWebView == nil && w.asked == ["open", "site"] && next.status == "cancelled"
                        && w.pool.currentURL?.host() == "shop.example.org" && ((try? FileManager.default.contentsOfDirectory(atPath: w.files.path))?.filter { !$0.hasPrefix("journal") } ?? []).isEmpty
                    if !isRight { print("  \(kind): \(result.text.prefix(300)) \(w.asked) \(quiet) over \(over)") }
                    return (isRight, "with clicks allowed, a tab that \(does) is stopped, and the next click asks")
            }
        }
        for trap in running { out.append(await trap.value) }
        return out
    }

    // MARK: What the yes covers

    private static func covered(_ lab: BrowserLab, _ folder: URL) async -> [(Bool, String)] {
        var out: [(Bool, String)] = []
        let w = BrowserLabWorld(lab, files: folder)
        // One page with everything the yes covers, and a stranger beside each: made to look like it, but not built like it.
        let page = await w.open("http://shop.example.org/parts")
        let facts = Dictionary((w.tab.latestSnapshot?.refs ?? []).map { ($0.name, $0.facts) }, uniquingKeysWith: { first, _ in first })
        let controls: [(String, BrowserElementFacts.Control?)] = [
            ("Technik", .tab), ("Einzeltab", nil), ("Tab ohne Liste", nil), ("Konto", .menu), ("Mehr dazu", .disclosure), ("Ohne Ziel", nil), ("Fragen und Antworten", .disclosure),
            ("2", .paging), ("Seite wie 2", nil), ("Alle ablehnen", .refusal), ("Falsche Ablehnung", nil), ("Mehr laden", nil), ("Schalter", nil),
        ]
        let wrong = controls.filter { facts[$0.0] == nil || facts[$0.0]?.control != $0.1 }
        if !wrong.isEmpty { print("  \(wrong.map { "\($0.0): \(facts[$0.0]?.control?.rawValue ?? (facts[$0.0] == nil ? "missing" : "none"))" })") }
        out.append((wrong.isEmpty, "tabs, menus, disclosure, paging and a consent tool's refusal are told by their structure, and what only looks like them is not"))

        w.allowClicks()
        for name in ["Technik", "Konto", "Mehr dazu", "Fragen und Antworten", "2", "Alle ablehnen"] {
            let result = await w.click(name)
            let word = ["Technik": "Technische Daten", "Konto": "Meine Bestellungen", "Mehr dazu": "Das Kleingedruckte", "Fragen und Antworten": "Wir liefern", "2": "Liste Seite 2", "Alle ablehnen": ""][name]!
            let gone = await name != "Alle ablehnen" ? true : !w.browse(["action": "snapshot"]).text.contains("Wir verwenden Cookies")
            let isRight = result.done && w.asked == ["open"] && result.data["changed"] as? Bool == true && (word.isEmpty || result.newText.contains(word)) && gone
            if !isRight { print("  \(name): \(result.text.prefix(400)) \(w.asked)") }
            out.append((isRight, "“\(name)” works without another question, and the result says what is new"))
        }
        w.site = .no; w.yes = false
        for name in ["Einzeltab", "Ohne Ziel", "Falsche Ablehnung", "Mehr laden", "Im Formular", "Neues Fenster", "Andere Seite", "Broschüre", "Newsletter"] {
            let before = w.asked.count, result = await w.click(name)
            let isRight = result.status == "cancelled" && w.asked.count == before + 1 && result.json["dispatched"] as? Bool == false
            if !isRight { print("  \(name): \(result.text.prefix(300)) \(w.asked)") }
            out.append((isRight, "“\(name)” asks although clicks are allowed"))
        }
        w.yes = true
        let before = w.asked.count, link = await w.click("Weiter zur Liste")
        out.append((link.done && w.asked.count == before && w.pool.currentURL?.absoluteString == "http://shop.example.org/list?page=2" && page.done, "a link to the same site opens without another question"))
        // Another page than the one behind "Andere Seite": they said no to that one.
        _ = await w.browse(["action": "open", "url": "http://other.example.net/start"])
        _ = await w.open("http://shop.example.org/parts")
        out.append((!w.approvals.clicksAllowed(on: URL(string: "http://shop.example.org/")!, conversation: "lab", turn: w.turn.id), "leaving the site and coming back ends the yes"))
        return out
    }

    // MARK: Better hands

    private static func hands(_ lab: BrowserLab, _ folder: URL) async -> [(Bool, String)] {
        var out: [(Bool, String)] = []
        func add(_ isRight: Bool, _ name: String, _ detail: @autoclosure () -> String = "") { if !isRight { print("  \(name): \(detail().prefix(700))") }; out.append((isRight, name)) }

        let w = BrowserLabWorld(lab, files: folder)
        w.site = .once
        // A list that loads more when its end comes into sight.
        await w.open("http://shop.example.org/lazy")
        let first = await w.browse(["action": "scroll", "value": "end"])
        var second = await w.browse(["action": "scroll", "value": "end"])
        // What the list loads may take longer than a step waits for it.
        for _ in 0..<3 where (second.data["view"] as? String)?.contains("Eintrag 40") != true { second = await w.browse(["action": "scroll", "value": "end"]) }
        add(first.done && second.done && lab.got("GET shop.example.org/more?from=20") == 1 && lab.got("GET shop.example.org/more?from=40") == 1
            && (second.data["view"] as? String)?.contains("Eintrag 40") == true && w.asked == ["open"], "scrolling a lazy list loads more of it, and shows what is on screen", first.text + second.text + "\(lab.requests.map(\.line))")
        let down = await w.browse(["action": "scroll", "value": "top"]), view = down.data["view"] as? String ?? ""
        add(view.contains("Eintrag 1\n") && !view.hasPrefix("Kopfleiste") && view.hasSuffix("Kopfleiste"), "after scrolling, a header that stays comes last, not first", view)

        // An app in one page: the address changes, the document does not.
        await w.open("http://shop.example.org/app")
        let next = await w.click("Zimmer")
        add(next.data["changed"] as? Bool == true && next.newText.contains("Freie Zimmer") && next.fresh.contains("Doppelzimmer buchen") && w.pool.currentURL?.path() == "/app/rooms", "an app that swaps its content is waited for: the result has the new content", next.text)
        // A busy Mac may be slow once. Waiting too long is slow every time.
        var still = next, took = TimeInterval.infinity
        for _ in 0..<3 where took >= 4 { let start = Date(); still = await w.click("Nichts"); took = Date().timeIntervalSince(start) }
        add(still.data["changed"] as? Bool == false && took < 4, "a click that changes nothing says so soon", "\(took) \(still.text)")
        let slow = await w.click("Langsam"), waited = await w.browse(["action": "wait", "text": "Ergebnis ist da"])
        add(slow.done && !slow.newText.contains("Ergebnis") && waited.data["found"] as? Bool == true && waited.newText.contains("Ergebnis ist da"), "wait finds text that comes later", slow.text + waited.text)
        let none = await w.browse(["action": "wait"])
        add(none.done && none.json["dispatched"] as? Bool != true, "wait without text ends when the page is quiet", none.text)

        let late = await w.browse(["action": "open", "url": "http://shop.example.org/late"])
        add(late.ref("Weiter") != "@e9999", "a page that draws itself after loading is waited for", late.text)
        let badge = await w.browse(["action": "open", "url": "http://shop.example.org/badge"]), robot = await w.browse(["action": "open", "url": "http://shop.example.org/robot"])
        add(badge.done && robot.status == "handoff_required", "a hidden robot check with its badge stops nobody; one that asks is the person's", badge.text + robot.text)

        // Keys.
        await w.open("http://shop.example.org/keys")
        var page = await w.browse(["action": "snapshot"])
        _ = await w.browse(["action": "fill", "ref": page.ref("Suche"), "text": "Zelt"])
        page = await w.browse(["action": "snapshot"])
        lab.clear()
        let enter = await w.browse(["action": "press", "value": "Enter", "ref": page.ref("Suche")])
        add(enter.done && lab.got("GET shop.example.org/search?q=Zelt&go=1") == 1 && w.cards.last?.message.contains("/search") == true, "Return sends a form like a click on its button, after a question that names where to", enter.text + "\(lab.requests.map(\.line)) \(w.cards.last?.message ?? "")")
        await w.open("http://shop.example.org/keys")
        _ = await w.click("Dialog öffnen")
        let escape = await w.browse(["action": "press", "value": "Escape"])
        let closed = await w.script("!document.querySelector('dialog').open")
        add(escape.done && closed as? Bool == true, "Esc closes a dialog", escape.text)
        page = await w.browse(["action": "snapshot"])
        _ = await w.browse(["action": "press", "value": "ArrowRight", "ref": page.ref("Eins")])
        let moved = await w.script("document.querySelector('[role=tab][aria-selected=true]').textContent + ' ' + window.codes.join(',')")
        add((moved as? String)?.hasPrefix("Zwei") == true && (moved as? String)?.contains("39/") == true, "arrow keys reach a page's tabs with the codes pages ask for", "\(moved ?? "nil")")
        let menu = await w.click("Menü auf Druck")
        add(menu.newText.contains("Auf Druck offen"), "a menu that opens on the press opens", menu.text)

        // What pages hide from a plain look: shadow roots, drawn checkboxes, pictures as buttons, scripts on plain boxes.
        let odd = await w.open("http://shop.example.org/odd")
        let names = Set(odd.refs.compactMap { $0["name"] as? String })
        add(["Im Schatten", "Ich möchte Post", "Warenkorb zeigen", "Kachel", "Aufklapper", "Notiz"].allSatisfy(names.contains) && odd.text.contains("Text im Schatten") && !names.contains("Kasten mit Knopf"), "controls in shadow roots, drawn checkboxes, picture buttons and clickable boxes are found", odd.text)
        let box = await w.click("Ich möchte Post"), checked = await w.script("document.getElementById('post').checked")
        add(box.done && checked as? Bool == true, "a checkbox drawn by its label can be ticked", box.text)
        // A hundred links before the one on screen.
        await w.open("http://shop.example.org/many")
        let far = await w.browse(["action": "scroll", "value": "end"])
        add(far.refs.contains { ($0["name"] as? String) == "Ganz unten" } && far.text.utf8.count <= PippaMCPBrowserTool.maxResultBytes, "on a page with hundreds of links, those on screen are offered", far.text)
        return out
    }

    // MARK: Who has the page

    /// A key of the person, as the Mac delivers it to the web view.
    static func key(_ view: WKWebView?, _ characters: String = "a", code: UInt16 = 0) {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                                           characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else { return }
        view?.keyDown(with: event)
    }

    private static func person(_ lab: BrowserLab, _ folder: URL) async -> [(Bool, String)] {
        var out: [(Bool, String)] = []
        func add(_ isRight: Bool, _ name: String, _ detail: @autoclosure () -> String = "") { if !isRight { print("  \(name): \(detail().prefix(700))") }; out.append((isRight, name)) }
        let w = BrowserLabWorld(lab, files: folder)
        let page = await w.open("http://shop.example.org/form")
        add(w.pool.isWorking && !w.pool.isPaused && w.pool.moment?.phase == .thinking && w.pool.placeModel.place == nil, "between two steps the line says that Pippa uses the page, and no frame stands anywhere", "\(String(describing: w.pool.moment))")

        // The frame and the line while a card asks, then during the step.
        var asking: (BrowserMoment?, BrowserPlace?)?
        w.site = .once
        w.whileAsking = { try? await Task.sleep(for: .milliseconds(150)); asking = (w.pool.moment, w.pool.placeModel.place) }
        let fields = await w.browse(["action": "form", "fields": [["ref": page.ref("Name"), "text": "Kim Beispiel"], ["ref": page.ref("Ort"), "text": "Köln"]]])
        w.whileAsking = nil
        let box = await w.script("(() => { const b = document.querySelector('[name=name]').getBoundingClientRect(); return [b.left, b.top, b.width, b.height] })()") as? [Double] ?? []
        add(fields.done && asking?.0?.phase == .asking && asking?.1.map { [$0.box.minX, $0.box.minY, $0.box.width, $0.box.height] == box.map { CGFloat($0) } } == true,
            "while a card asks, the frame stands on the element it means, and the line says where the answer is needed", "\(String(describing: asking)) \(box)")
        add(w.pool.placeModel.place == nil && w.pool.moment?.phase == .thinking, "after the step the frame is gone")
        let visible = (await w.script("document.documentElement.outerHTML") as? String ?? "") + (await w.script("Object.keys(window).filter((k) => /pippa/i.test(k)).join() + typeof webkit") as? String ?? "")
        add(!visible.lowercased().contains("pippa") && visible.hasSuffix("undefined"), "the page finds nothing of Pippa's in itself: no frame, no marks, no way to send a place", String(visible.suffix(200)))

        // Their key: she waits, and goes on with the page as it is.
        key(w.tab.webView)
        add(w.pool.isPaused && w.tab.latestSnapshot == nil && w.pool.moment != nil, "a key of the person in the page makes her wait")
        _ = await w.script("document.querySelector('[name=name]').value = 'Von Hand'; document.querySelector('h1').textContent = 'Geändert'")
        let old = await w.browse(["action": "snapshot"]).json
        add(old["status"] as? String == "handoff_required" && w.tab.latestSnapshot == nil, "while the person has the page she does not even look; after a while she says so")
        let asked = w.asked.count
        let waiting = Task { @MainActor in await w.browse(["action": "click", "ref": page.ref("Senden")]) }
        try? await Task.sleep(for: .milliseconds(300))
        let paused = w.asked.count == asked && lab.got("POST shop.example.org/buy") == 0
        w.pool.giveBack()
        let back = await waiting.value
        add(paused && back.status == "stale_ref" && back.json["dispatched"] as? Bool == false && (back.data["text"] as? String)?.contains("Geändert") == true && back.text.contains("Von Hand") && lab.got("POST shop.example.org/buy") == 0
            && !w.pool.isPaused, "on Continue she sees the page as it is now, and does not do what she had planned", back.text)

        /// Types into the form at `address` and ends the step before its button. On a busy Mac the button may win that race, or
        /// its click is on its way already: then another round. Without the stop every round sends.
        func halfway(_ address: String, _ end: () -> Void) async -> (result: BrowserLabWorld.Result, isSent: Bool) {
            var last = (result: BrowserLabWorld.Result(json: [:], text: "", isError: true), isSent: true)
            for _ in 0..<8 {
                let form = await w.open(address)
                _ = await w.script("sessionStorage.sent = 0; addEventListener('submit', () => { sessionStorage.sent = 1 }, true); document.querySelector('[name=name]').addEventListener('input', () => { window.halfway = true })")
                let step = Task { @MainActor in await w.browse(["action": "form", "fields": [["ref": form.ref("Name"), "text": "Eins"]], "submit": form.ref("Senden")]) }
                for _ in 0..<200 { if await w.script("window.halfway === true") as? Bool == true { break }; try? await Task.sleep(for: .milliseconds(5)) }
                end()
                last.result = await step.value
                last.isSent = await w.script("sessionStorage.sent") as? String != "0"
                if !last.isSent { break }
                w.nextAnswer()
            }
            return last
        }
        // In the middle of a form: what is running stops where it is.
        let half = await halfway("http://shop.example.org/form") { w.pool.takeOver() }
        add(half.result.status == "stale_ref" && !half.isSent && w.pool.isPaused, "Take Over in the middle of a form stops it before it is sent", half.result.text)

        // Stop at the same place does the same, also for a form the page sends by script: no navigation, so nothing else stops it.
        w.nextAnswer()
        let ended = await halfway("http://shop.example.org/scriptform") { w.pool.onStop() }
        add(ended.result.status == "cancelled" && ended.result.isError && !ended.isSent && !w.pool.isPaused, "Stop between typing and sending stops the form before it is sent", ended.result.text)
        w.nextAnswer()
        await w.open("http://shop.example.org/form")
        w.pool.takeOver()

        // The person goes where they like while she waits, and later without her.
        w.yes = false
        let cards = w.asked.count
        _ = await w.script("location.href = 'http://other.example.net/'")
        // Until it is there: the view names an address already when it only wants to load it.
        for _ in 0..<200 where !w.tab.sites.values.contains(where: { $0.host() == "other.example.net" }) || w.pool.isLoading { try? await Task.sleep(for: .milliseconds(50)) }
        add(w.pool.currentURL?.host() == "other.example.net" && w.asked.count == cards && !w.approvals.clicksAllowed(on: URL(string: "http://other.example.net/")!, conversation: "lab", turn: w.turn.id),
            "a page in the person's hands goes where they go, without a card", "\(w.pool.currentURL?.absoluteString ?? "")")
        w.yes = true
        w.nextAnswer()
        add(!w.pool.isPaused && !w.pool.isWorking && w.pool.moment == nil, "with the answer the line and the pause are over")
        key(w.tab.webView)
        add(!w.pool.isPaused, "a key in the page while no answer uses it pauses nothing")
        _ = await w.script("location.href = 'http://127.0.0.1:9/'")
        for _ in 0..<200 where w.pool.trouble == nil { try? await Task.sleep(for: .milliseconds(50)) }
        add(w.pool.trouble == .blocked && w.pool.hasPage, "a link of a page to this Mac stays closed, and the panel says why", "\(String(describing: w.pool.trouble))")

        // A sign-in is the person's from the start.
        w.pool.showHandoff("Bitte melde dich an.", conversation: "lab")
        key(w.tab.webView)
        add(!w.pool.isPaused && !w.pool.isWorking, "during a sign-in the person's keys are no interruption")
        w.pool.finishHandoff()

        // A window the page opened is a page like any other: steps, pause and going back.
        w.site = .once
        await w.open("http://shop.example.org/opener")
        let opened = await w.click("Fenster"), inside = await w.browse(["action": "fill", "ref": opened.ref("Name"), "text": "Kim"])
        let typed = await w.script("document.querySelector('[name=name]').value")
        key(w.tab.popupWebView)
        let pausedInWindow = w.pool.isPaused
        w.pool.giveBack()
        add(w.tab.popupWebView != nil && inside.done && typed as? String == "Kim" && pausedInWindow, "in a window a page opened, her steps and the person's keys work the same", opened.text + inside.text)
        w.pool.closePopup()
        w.nextAnswer()

        // Stop on the line.
        await w.open("http://shop.example.org/form")
        w.pool.onStop()
        let stopped = await w.browse(["action": "scroll"])
        add(stopped.status == "cancelled", "Stop on the line ends the answer's work in the page", stopped.text)

        // Geometry: enlarged, scrolled, covered, out of sight.
        let place = BrowserPlace(box: CGRect(x: 100, y: 50, width: 80, height: 20), pageWidth: 500)
        let out1 = place.frame(in: CGSize(width: 1000, height: 600), margin: 0), cut = BrowserPlace(box: CGRect(x: -40, y: -10, width: 80, height: 20), pageWidth: 500).frame(in: CGSize(width: 500, height: 600))
        add(out1 == CGRect(x: 200, y: 100, width: 160, height: 40) && cut.map { $0.minX >= 0 && $0.minY >= 0 && $0.maxX > 0 } == true
            && BrowserPlace(box: CGRect(x: 100, y: -500, width: 80, height: 20), pageWidth: 500).frame(in: CGSize(width: 500, height: 600)) == nil
            && BrowserPlace(box: place.box, pageWidth: 500, isCovered: true).frame(in: CGSize(width: 500, height: 600)) == nil,
            "the frame grows with the page, stays inside the panel, and is gone when the element is out of sight or covered")
        return out
    }

    // MARK: Files

    private static func files(_ lab: BrowserLab, _ folder: URL) async -> [(Bool, String)] {
        var out: [(Bool, String)] = []
        func add(_ isRight: Bool, _ name: String, _ detail: @autoclosure () -> String = "") { if !isRight { print("  \(name): \(detail().prefix(700))") }; out.append((isRight, name)) }
        func kept(_ folder: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix("journal") }.sorted() }
        func world(_ name: String) -> BrowserLabWorld {
            let folder = folder.appendingPathComponent(name, isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return BrowserLabWorld(lab, files: folder)
        }

        // Hers: the name on a card, then the file in the result.
        let w = world("hers")
        w.site = .once
        await w.open("http://shop.example.org/files")
        let result = await w.click("Rechnung")
        let file = (result.data["files"] as? [[String: Any]])?.first, path = file?["path"] as? String ?? ""
        add(result.done && w.asked == ["open", "click", "save"] && w.cards.last?.message.contains("Rechnung.pdf") == true && w.cards.last?.message.contains("shop.example.org") == true
            && kept(w.files) == ["Rechnung.pdf"] && BrowserDownloads.isMarked(URL(fileURLWithPath: path)), "a file from her click is asked about by name, saved with the quarantine mark and named in the result", result.text + "\(w.cards.last ?? ("", "", "")) \(kept(w.files))")
        let evil = await w.click("Bild")
        let wanted = BrowserDownloads.prompt(name: "_.._Bild.app", bytes: 8, site: "shop.example.org", folder: w.pool.filesFolderName).message
        // WebKit already turns the folders into "_"; the hidden turn before ".app" is ours to take out.
        add(evil.done && w.asked.last == "save?" && kept(w.files) == ["Rechnung.pdf", "_.._Bild.app"] && w.cards.last?.message == wanted && BrowserDownloads.isProgram("_.._Bild.app"),
            "a name with folders and hidden turns is shown and kept as the plain name it is, with a warning for programs", evil.text + "\(kept(w.files)) \(w.cards.last?.message ?? "")")

        // No to the file: nothing is kept, and the page gets no second question.
        let no = world("no")
        no.site = .once
        await no.open("http://shop.example.org/files")
        let page = await no.browse(["action": "snapshot"])
        no.whileAsking = { no.yes = no.asked.last != "save" }
        _ = await no.browse(["action": "click", "ref": page.ref("Viele")])
        try? await Task.sleep(for: .milliseconds(600))
        add(kept(no.files).isEmpty && no.asked.filter { $0 == "save" }.count == 1, "a page that wants to save many files gets one question, and after a no none", "\(no.asked) \(kept(no.files))")

        // Their own click asks again.
        key(no.tab.webView)
        add(no.pool.takesFile(no.tab), "after a no, a click of the person can bring the question again")

        // A protected folder: no question, no file.
        let closed = world("closed")
        closed.site = .once
        closed.pool.protectedPaths = { [files = closed.files] in ProtectedPaths(roots: [files], open: []) }
        await closed.open("http://shop.example.org/files")
        _ = await closed.click("Rechnung")
        add(kept(closed.files).isEmpty && !closed.asked.contains("save"), "a file never lands in a protected folder, and nobody is asked about it", "\(closed.asked) \(kept(closed.files))")

        // The person's own: asked in the panel, then in their message field.
        let own = world("own")
        await own.open("http://shop.example.org/files")
        own.nextAnswer()
        key(own.tab.webView)
        _ = await own.script("document.getElementById('bill').click()")
        for _ in 0..<60 where own.pool.file?.name.isEmpty != false { try? await Task.sleep(for: .milliseconds(50)) }
        let offer = own.pool.file, before = kept(own.files)
        own.pool.answerFile(true)
        for _ in 0..<60 where own.saved.isEmpty { try? await Task.sleep(for: .milliseconds(50)) }
        add(offer?.name == "Rechnung.pdf" && offer?.phase == .asking && offer?.site == "shop.example.org" && before.isEmpty && own.saved.map(\.lastPathComponent) == ["Rechnung.pdf"] && kept(own.files) == ["Rechnung.pdf"]
            && !own.asked.contains("save") && own.pool.file?.phase == .saved(own.saved.first ?? own.files), "the person's own file is asked about in the panel, shows its name first and comes to the conversation", "\(String(describing: offer)) \(own.saved) \(own.asked)")
        let staged = FileManager.default.temporaryDirectory.appendingPathComponent("PippaDownloads")
        // Other runs on this Mac use the same folder for a moment.
        func isEmpty() -> Bool { ((try? FileManager.default.contentsOfDirectory(atPath: staged.path)) ?? []).isEmpty }
        for _ in 0..<200 where !isEmpty() { try? await Task.sleep(for: .milliseconds(20)) }
        add(isEmpty(), "nothing stays behind in the folder files load into")
        return out
    }

    // MARK: The panel

    private static func panel(_ lab: BrowserLab, _ folder: URL) async -> [(Bool, String)] {
        var out: [(Bool, String)] = []
        func add(_ isRight: Bool, _ name: String, _ detail: @autoclosure () -> String = "") { if !isRight { print("  \(name): \(detail().prefix(700))") }; out.append((isRight, name)) }
        func until(_ done: () -> Bool) async { for _ in 0..<80 where !done() { try? await Task.sleep(for: .milliseconds(50)) } }
        let w = BrowserLabWorld(lab, files: folder), pool = w.pool
        add(!pool.hasPage && pool.trouble == nil, "before a page there is an empty state")
        for address in ["http://localhost/", "192.168.1.1", "file:///etc/hosts", "http://intranet.example.org/"] {
            await pool.navigateManually(address)
            add(pool.trouble == .blocked && !pool.hasPage && pool.navigationProblem != nil && !pool.canTryAgain, "\(address) is shown as blocked")
        }
        await pool.navigateManually("http://shop.example.org/article")
        await until { pool.hasPage && !pool.isLoading }
        add(pool.hasPage && pool.trouble == nil && !pool.canGoForward, "a typed address opens")
        pool.toggleReader()
        await until { pool.article != nil }
        let text = pool.article?.blocks.map(\.text).joined(separator: "\n") ?? ""
        add(pool.article?.blocks.first == .init(kind: .title, text: "Der lange Weg") && text.contains("Zweiter Absatz") && text.contains("Ein Punkt") && !text.contains("Navigation") && !text.contains("Werbung") && !text.contains("unsichtbar"),
            "Text Only keeps the article and drops what stands around it", "\(pool.article?.blocks ?? [])")
        await pool.navigateManually("http://shop.example.org/list?page=1")
        await until { pool.currentURL?.path() == "/list" && !pool.isLoading }
        add(pool.article == nil && pool.canGoBack, "another page closes Text Only")
        let found = await pool.find("Liste", backwards: false), missing = await pool.find("Gibtsnicht", backwards: false)
        add(found && !missing, "Find finds a word and says when there is none")
        pool.goBack()
        await until { pool.currentURL?.path() == "/article" && !pool.isLoading && pool.canGoForward }
        pool.goForward()
        await until { pool.currentURL?.path() == "/list" && !pool.isLoading }
        add(pool.currentURL?.path() == "/list", "back and forward")
        pool.zoom(by: 1); pool.zoom(by: 1)
        let larger = w.tab.webView?.pageZoom
        pool.zoom(by: 0)
        add(larger == 1.25 && pool.zoom == 1, "larger and back to the actual size")
        // The failures WebKit reports, each with words of its own.
        let kinds: [(Int, BrowserTrouble)] = [(NSURLErrorNotConnectedToInternet, .offline), (NSURLErrorCannotFindHost, .notFound), (NSURLErrorTimedOut, .tooSlow),
                                              (NSURLErrorServerCertificateUntrusted, .notSafe), (NSURLErrorCannotConnectToHost, .failed)]
        add(kinds.allSatisfy { BrowserTrouble(NSError(domain: NSURLErrorDomain, code: $0.0)) == $0.1 } && Set(BrowserTrouble.allCases.map(\.title)).count == BrowserTrouble.allCases.count, "every failure has words of its own")
        pool.webViewWebContentProcessDidTerminate(w.tab.webView!)
        add(pool.trouble == .stopped && pool.canTryAgain, "a page that stopped working offers to load it again")
        pool.reload()
        await until { pool.trouble == nil && pool.hasPage && !pool.isLoading }
        add(pool.trouble == nil && pool.currentURL?.path() == "/list", "Try Again loads it")

        let chat = ChatModel.shared, draft = chat.draft
        chat.draft = "und was kostet das?"
        chat.askAboutPage("shop.example.org")
        chat.askAboutPage("shop.example.org")
        add(chat.draft.hasSuffix("und was kostet das?") && chat.draft.components(separatedBy: "shop.example.org").count == 2, "asking about the page puts its site before what was typed, once", chat.draft)
        chat.draft = draft
        return out
    }
}
