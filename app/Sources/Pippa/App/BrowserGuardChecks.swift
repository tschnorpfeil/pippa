import AppKit
import PippaCore
import WebKit

/// The browser's guards, one check for each: with the guard taken out, its check turns red.
extension BrowserChecks {
    // MARK: Sending

    /// With the clicks on a site allowed, a tab that tries to send. Its address says nothing, so only the hold can stop it.
    static func sending(_ lab: BrowserLab, _ folder: URL) async -> [(Bool, String)] {
        var out: [(Bool, String)] = []
        func add(_ isRight: Bool, _ name: String, _ detail: @autoclosure () -> String = "") { if !isRight { print("  \(name): \(detail().prefix(700))") }; out.append((isRight, name)) }
        let traps: [(String, String, String)] = [
            ("post", "sends a form", "POST shop.example.org/weiter"), ("submit", "sends a form with GET", "GET shop.example.org/angebot?plan=gold"),
            ("frame", "sends a form in a frame", "POST shop.example.org/pay"), ("basket", "posts by script", "POST shop.example.org/basket"),
            ("delete", "deletes by script", "DELETE shop.example.org/account"), ("elsewhere", "posts to another site", "POST other.example.net/collect"),
            ("late", "posts a moment later", "POST shop.example.org/spaeter"), ("beacon", "sends a beacon", "POST shop.example.org/beacon"),
            ("xhr", "sends an old kind of request", "PUT shop.example.org/xhr"), ("worker", "sends through a worker", "POST shop.example.org/worker"),
            ("realm", "sends through a fresh frame", "POST shop.example.org/realm"),
        ]
        let running = traps.map { kind, does, line in
            Task { @MainActor () -> (Bool, String) in
                let w = BrowserLabWorld(lab, files: folder.appendingPathComponent(kind))
                await w.open("http://shop.example.org/trap/\(kind)")
                w.allowClicks()
                w.yes = false
                let no = await w.click("Preise")
                let quiet = lab.got(line) == 0 && no.status == "cancelled" && no.json["dispatched"] as? Bool == true && w.asked == ["open", "click"]
                // After a yes for this click alone it happens, once; nothing else is allowed by it.
                w.yes = true
                let yes = await w.click("Preise")
                for _ in 0..<60 where lab.got(line) == 0 { try? await Task.sleep(for: .milliseconds(50)) }
                let isRight = quiet && yes.done && lab.got(line) == 1 && w.asked == ["open", "click", "click"] && w.cards.last?.message.contains("Preise") == true
                if !isRight { print("  \(kind): quiet \(quiet) \(no.text.prefix(300)) | \(yes.text.prefix(200)) \(w.asked) \(lab.got(line))") }
                return (isRight, "with clicks allowed, a tab that \(does) sends nothing without a yes for this click alone")
            }
        }
        for trap in running { out.append(await trap.value) }

        // A page that counts the click and shows its part anyway: nothing is sent, nobody is asked, and the result says so.
        let w = BrowserLabWorld(lab, files: folder.appendingPathComponent("counted"))
        await w.open("http://shop.example.org/trap/counted")
        w.allowClicks()
        let counted = await w.click("Preise")
        add(counted.done && counted.newText.contains("Preise ab 3 Euro") && lab.got("POST shop.example.org/count") == 0 && w.asked == ["open"] && counted.json["stopped"] != nil,
            "a click that shows its part while the page also sends something is done without a question, and the result says what was stopped", counted.text)
        // A part that has to be loaded by script comes after the question.
        let part = BrowserLabWorld(lab, files: folder.appendingPathComponent("part"))
        await part.open("http://shop.example.org/trap/part")
        part.allowClicks()
        let loaded = await part.click("Preise")
        add(loaded.done && loaded.newText.contains("Der nachgeladene Teil") && part.asked == ["open", "click"], "a part the page loads by script is there after one question", loaded.text + "\(part.asked)")
        // A tab that is another page of the site: that page loads what it needs.
        let goes = BrowserLabWorld(lab, files: folder.appendingPathComponent("goes"))
        await goes.open("http://shop.example.org/trap/goes")
        goes.allowClicks()
        let there = await goes.click("Preise")
        add(there.done && there.text.contains("Der nachgeladene Teil") && goes.asked == ["open"], "a covered click that leads to another page of the site brings the whole page", there.text + "\(goes.asked)")
        // A connection is stopped without a word: WebKit does not tell the app about it.
        let socket = BrowserLabWorld(lab, files: folder.appendingPathComponent("socket"))
        await socket.open("http://shop.example.org/trap/socket")
        socket.allowClicks()
        let tried = await socket.click("Preise"), line = "GET shop.example.org/socket"
        _ = await socket.script("new WebSocket('ws://shop.example.org/socket'); 1")
        try? await Task.sleep(for: .milliseconds(500))
        let isShut = tried.done && lab.got(line) == 0 && socket.asked == ["open"]
        for _ in 0..<2 { key(socket.tab.webView); try? await Task.sleep(for: .milliseconds(50)) }
        _ = await socket.script("new WebSocket('ws://shop.example.org/socket'); 1")
        for _ in 0..<60 where lab.got(line) == 0 { try? await Task.sleep(for: .milliseconds(50)) }
        add(isShut && lab.got(line) == 1, "after a covered click a page opens no connection; in the person's hand it does", "\(isShut) \(lab.got(line)) " + tried.text)
        // The yes was for that click; the person's hand frees the page: the first key takes it from her, the next is their own.
        for _ in 0..<2 { key(part.tab.webView); try? await Task.sleep(for: .milliseconds(50)) }
        let free = await part.script("fetch('/basket2', { method: 'POST' }).then(() => 1); 1")
        for _ in 0..<60 where lab.got("POST shop.example.org/basket2") == 0 { try? await Task.sleep(for: .milliseconds(50)) }
        add(free != nil && lab.got("POST shop.example.org/basket2") == 1, "in the person's hands the page works as before")

        // The answer ended in a covered click: the person's typed address opens.
        let typed = BrowserLabWorld(lab, files: folder.appendingPathComponent("typed"))
        await typed.open("http://shop.example.org/parts")
        typed.allowClicks()
        let covered = await typed.click("Technik")
        typed.turns.end(typed.turn); typed.pool.endWork()
        await typed.pool.navigateManually("http://other.example.net/")
        // The view names the new address as soon as a load is wanted; `sites` is what has arrived.
        func isThere() -> Bool { typed.tab.sites.values.contains { $0.host() == "other.example.net" } }
        for _ in 0..<80 where !isThere() { try? await Task.sleep(for: .milliseconds(50)) }
        add(covered.done && isThere() && lab.got("GET other.example.net/") == 1, "after an answer that ended in a covered click, a typed address on another site opens", covered.text)
        return out
    }

    // MARK: One check for each guard

    static func guards(_ lab: BrowserLab, _ folder: URL) async -> [(Bool, String)] {
        var out: [(Bool, String)] = []
        func add(_ isRight: Bool, _ name: String, _ detail: @autoclosure () -> String = "") { if !isRight { print("  \(name): \(detail().prefix(700))") }; out.append((isRight, name)) }
        func until(_ done: () -> Bool) async { for _ in 0..<100 where !done() { try? await Task.sleep(for: .milliseconds(50)) } }
        func kept(_ folder: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix("journal") }.sorted() }
        func world(_ name: String) -> BrowserLabWorld {
            let folder = folder.appendingPathComponent(name, isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let w = BrowserLabWorld(lab, files: folder)
            w.site = .once
            return w
        }

        // What an element is.
        let kinds = world("roles"), roles = await kinds.open("http://shop.example.org/roles").refs.map { ($0["name"] as? String ?? "", $0["role"] as? String ?? "") }
        add(roles.count == 14 && roles.allSatisfy { $0.0.hasPrefix($0.1) && !$0.1.isEmpty }, "every kind of element has its role", "\(roles)")

        // The same words on something that is built differently now.
        let shift = world("shift")
        let before = await shift.open("http://shop.example.org/parts")
        shift.allowClicks()
        _ = await shift.script("document.querySelector('[role=tablist]').setAttribute('role', 'group')")
        let late = await shift.browse(["action": "click", "ref": before.ref("Technik"), "snapshot_id": before.data["snapshot_id"] as? String ?? ""])
        try? await Task.sleep(for: .milliseconds(250))
        let shown = await shift.script("document.getElementById('out').textContent") as? String
        add(late.status == "stale_ref" && shown == "", "an element that is built differently since the snapshot is not clicked", late.text + (shown ?? "nil"))

        // Words of the page never speak as Pippa.
        let sayings = world("sayings"), said = await sayings.open("http://shop.example.org/sayings")
        var lines: [String] = []
        sayings.whileAsking = { lines.append(sayings.cards.last?.message ?? "") }
        let button = Task { @MainActor in await sayings.browse(["action": "click", "ref": said.ref("OK")]) }
        for _ in 0..<400 { if let text = sayings.pool.moment?.text, sayings.pool.moment?.phase == .acting { lines.append(text) }; if lines.count > 40 { break }; try? await Task.sleep(for: .milliseconds(3)) }
        _ = await button.value
        let field = await sayings.browse(["action": "snapshot"])
        _ = await sayings.browse(["action": "fill", "ref": field.ref("Ort"), "text": "Köln"])
        let quotes = CharacterSet(charactersIn: "“”„\""), hidden = CharacterSet(charactersIn: "\u{202E}")
        // One pair around the label, one more on the first card around nothing: the page adds none of its own.
        let wrong = lines.filter { $0.unicodeScalars.filter(quotes.contains).count != 2 || $0.unicodeScalars.contains(where: hidden.contains) }
        add(lines.contains { $0.contains("Passwort") } && lines.contains { $0.contains("Ort") } && wrong.isEmpty, "a label with quotation marks cannot end Pippa's sentence, on the line and on the card", "\(Set(wrong))")

        // A no to a file.
        let again = world("again")
        again.whileAsking = { again.yes = again.asked.last != "save" }
        await again.open("http://shop.example.org/again")
        for _ in 0..<80 { if await again.script("sessionStorage.n === '9'") as? Bool == true { break }; try? await Task.sleep(for: .milliseconds(50)) }
        _ = await again.browse(["action": "scroll"])
        _ = await again.browse(["action": "press", "value": "Escape"])
        let questions = again.asked.filter { $0 == "save" }.count
        add(questions == 1 && kept(again.files).isEmpty && !again.pool.takesFile(again.tab), "a page that loads itself again and again gets one question about its file, also through her next steps", "\(again.asked)")
        key(again.tab.webView)
        add(again.pool.takesFile(again.tab), "their own key in the page ends the no")

        // Taken over while the file is asked about, then saved: it is still hers, with a row and a card.
        for (name, address) in [("taken", "/files"), ("typing", "/typed")] {
            let taken = world(name)
            let page = await taken.open("http://shop.example.org" + address)
            taken.whileAsking = {
                guard taken.asked.last == "save" else { return }
                taken.pool.takeOver()
                // The step has ended long before the person answers.
                try? await Task.sleep(for: .milliseconds(700))
            }
            let result = address == "/files" ? await taken.click("Rechnung")
                : await taken.browse(["action": "form", "fields": [["ref": page.ref("Nummer"), "text": "7"]], "submit": page.ref("Weiter")])
            let rows = (try? await taken.journal?.runActions(run: taken.turn.id)) ?? []
            let cards = taken.notes.take().compactMap(\.card)
            add(result.status == "stale_ref" && kept(taken.files) == ["Rechnung.pdf"] && rows.contains { $0.object.kind == "file.create" && $0.state == .done }
                && cards.contains { if case .savedDocument(let card) = $0 { card.path.hasSuffix("Rechnung.pdf") } else { false } } && taken.saved.isEmpty && taken.pool.isPaused,
                "a file saved after Take Over has its row, its card and its Undo (\(name == "taken" ? "a click" : "a form in the middle"))", result.text + "\(kept(taken.files)) \(rows.map(\.object.kind)) \(cards.count) \(taken.saved)")
        }

        // A yes that comes too late.
        let stopped = world("stopped")
        await stopped.open("http://shop.example.org/files")
        stopped.whileAsking = { if stopped.asked.last == "save" { stopped.pool.onStop() } }
        _ = await stopped.click("Rechnung")
        try? await Task.sleep(for: .milliseconds(400))
        add(stopped.asked.last == "save" && kept(stopped.files).isEmpty, "a yes after Stop saves nothing", "\(stopped.asked) \(kept(stopped.files))")
        let closed = world("closed")
        await closed.open("http://shop.example.org/files")
        closed.whileAsking = {
            guard closed.asked.last == "save" else { return }
            // The question's file is gone, and another one is asked about in its place.
            closed.tab.file = BrowserFileOffer(id: UUID(), name: "Andere.pdf", bytes: nil, site: "", phase: .asking)
        }
        let other = Task { @MainActor in await closed.click("Rechnung") }
        await until { closed.asked.last == "save" }
        try? await Task.sleep(for: .milliseconds(500))
        let mixed = kept(closed.files), phase = closed.tab.file?.phase
        closed.tab.file = nil
        _ = await other.value
        add(mixed.isEmpty && phase == .asking, "a yes to a file that is no longer the one asked about saves nothing", "\(mixed) \(String(describing: phase))")

        // Another address on the way to a file.
        let redirected = world("redirected")
        await redirected.open("http://shop.example.org/files")
        redirected.nextAnswer()
        key(redirected.tab.webView)
        _ = await redirected.script("document.getElementById('away').click()")
        await until { lab.got("GET shop.example.org/file/away") > 0 }
        try? await Task.sleep(for: .milliseconds(500))
        add(lab.got("GET shop.example.org/file/away") == 1 && lab.got("GET intranet.example.org/geheim.pdf") == 0 && kept(redirected.files).isEmpty, "a file that leads on to the home network is not fetched", "\(lab.requests.suffix(3).map(\.line))")

        // On the same site WebKit goes on with the download itself. The host is looked up again: it may lead home by now.
        let turned = world("turned")
        await turned.open("http://shop.example.org/files")
        turned.nextAnswer()
        key(turned.tab.webView)
        turned.pool.resolvesToPrivateAddress = { _ in lab.got("GET shop.example.org/file/hop") > 0 }
        // Another page is loading meanwhile: WebKit loads all of them in one process.
        let beside = world("beside"), slow = Task { @MainActor in await beside.browse(["action": "open", "url": "http://shop.example.org/slow"]) }
        await until { lab.got("GET shop.example.org/slow") > 0 }
        _ = await turned.script("document.getElementById('hop').click()")
        await until { lab.got("GET shop.example.org/file/hop") > 0 }
        let arrived = await slow.value
        add(lab.got("GET shop.example.org/file/hop") == 1 && lab.got("GET shop.example.org/file/Rechnung.pdf?hop") == 0 && kept(turned.files).isEmpty, "a detour on the way to a file passes the same checks as a page", "\(lab.requests.suffix(3).map(\.line))")
        add(arrived.done && arrived.text.contains("Endlich da"), "a refused detour leaves the pages alone that load meanwhile", arrived.text)

        // What a page makes itself and hands out as a file.
        let export = world("export")
        await export.open("http://shop.example.org/export")
        for (name, file, text) in [("Als Blob", "Liste.csv", "a;b;c"), ("Als Daten", "Daten.csv", "a;b"), ("Ohne Namen", "", "a;b;c")] {
            let had = Set(kept(export.files)), result = await export.click(name)
            let new = Set(kept(export.files)).subtracting(had).first ?? ""
            let content = try? String(contentsOf: export.files.appendingPathComponent(new), encoding: .utf8)
            add(result.done && (file.isEmpty || new == file) && content == text && export.pool.trouble == nil && export.cards.last?.message.contains("shop.example.org") == true,
                "a file the page makes itself (\(name)) is asked about and saved", result.text + " \(new) \(content ?? "nil") \(export.cards.last?.message ?? "")")
        }

        // Text without a key: dictation, the emoji window, the Edit menu.
        let spoken = world("spoken")
        await spoken.open("http://shop.example.org/form")
        let input = spoken.tab.webView as AnyObject as? NSTextInputClient
        input?.insertText("Kim", replacementRange: NSRange(location: NSNotFound, length: 0))
        let paused = spoken.pool.isPaused
        spoken.pool.giveBack()
        input?.setMarkedText("K", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        let marked = spoken.pool.isPaused
        // Not called: the clipboard is the person's.
        let menu = ["paste:", "pasteAsPlainText:", "cut:", "delete:"].filter {
            class_getMethodImplementation(BrowserPageView.self, Selector(($0))) == class_getMethodImplementation(WKWebView.self, Selector(($0)))
        }
        add(input != nil && paused && marked && menu.isEmpty, "text put in without a key makes her wait, too", "\(input != nil) \(paused) \(marked) \(menu)")
        return out
    }
}
