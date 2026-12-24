import AppKit
import PippaCore
import WebKit

/// One yes, one request; Stop, a no and the person's hand count for good; and what everyday tasks cost in cards.
extension BrowserChecks {
    private typealias Outcome = (Bool, String)
    private static func said(_ isRight: Bool, _ name: String, _ detail: String = "") -> (Bool, String) {
        if !isRight { print("  \(name): \(detail.prefix(700))") }
        return (isRight, name)
    }
    private static func pause(_ milliseconds: Int) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }
    private static let site = "http://shop.example.org"

    /// Waits until it is so, at most `seconds`.
    private static func until(_ seconds: Double = 20, _ isSo: @MainActor () async -> Bool) async -> Bool {
        let end = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < end { if await isSo() { return true }; await pause(20) }
        return await isSo()
    }

    static func lasting(_ lab: BrowserLab, _ folder: URL) async -> [(Bool, String)] {
        func world(_ name: String) -> BrowserLabWorld { BrowserLabWorld(lab, files: folder.appendingPathComponent(name)) }
        func note(_ w: BrowserLabWorld) async -> String { await w.script("document.querySelector('[name=note]')?.value ?? 'gone'") as? String ?? "nil" }
        /// The person types into the page's field.
        func types(_ w: BrowserLabWorld) async { _ = await w.script("document.querySelector('[name=note]').value = 'Von Hand'") }
        func held(_ name: String, _ path: String = "/trap/plain") async -> BrowserLabWorld {
            let w = world(name)
            await w.open(site + path)
            w.allowClicks()
            _ = await w.click("Preise")
            return w
        }
        var running: [Task<[Outcome], Never>] = []
        func group(_ body: @escaping @MainActor () async -> [Outcome]) { running.append(Task { @MainActor in await body() }) }

        // One open is one request.
        group {
            let w = await held("cart"), before = w.tab.isHeld
            let opened = await w.browse(["action": "open", "url": site + "/cart/add/5"])
            await pause(500)
            return [said(before && opened.done && lab.got("GET shop.example.org/cart/add/5") == 1 && w.asked == ["open", "open"], "after a page that could only read, one yes to an address loads it once", "\(lab.got("GET shop.example.org/cart/add/5")) \(w.asked)"),
                    said(opened.text.contains("Der nachgeladene Teil"), "the page after a held one gets what it asks for from its first moment on", opened.text)]
        }
        group {
            let w = await held("magic")
            w.turns.end(w.turn); w.pool.endWork()
            await w.pool.navigateManually(site + "/magic?token=abc")
            let isThere = await until { await (w.script("document.body.innerText") as? String)?.contains("Der nachgeladene Teil") == true }
            await pause(300)
            return [said(isThere && lab.got("GET shop.example.org/magic?token=abc") == 1, "a one-time link the person types is loaded once and works", "\(isThere) \(lab.got("GET shop.example.org/magic?token=abc"))")]
        }
        group {
            let w = await held("reload")
            let before = lab.got("GET shop.example.org/trap/plain?reload")
            w.turns.end(w.turn); w.pool.endWork()
            await w.pool.navigateManually(site + "/early?reload")
            _ = await until { lab.got("GET shop.example.org/early?reload") == 1 && !w.pool.isLoading }
            w.pool.goBack()
            _ = await until { w.pool.currentURL?.path() == "/trap/plain" && !w.pool.isLoading }
            let sends = await w.script("fetch('/after-back', { method: 'POST' }); 1")
            let isFree = await until { lab.got("POST shop.example.org/after-back") == 1 }
            return [said(before == 0 && sends != nil && isFree && w.tab.hold == nil, "a page the person goes back to is loaded anew and no longer held")]
        }
        group {
            // What a held page had planned does not go on when somebody comes back to it.
            let w = world("cache")
            await w.open(site + "/trap/wakes?cache")
            w.allowClicks()
            _ = await w.click("Preise")
            await w.open(site + "/list?cache")
            _ = await w.browse(["action": "back"])
            await pause(1800)
            return [said(w.pool.currentURL?.path() == "/trap/wakes" && lab.got("POST shop.example.org/woke?cache") == 0, "a held page does not go on with its plans after Back", "\(lab.got("POST shop.example.org/woke?cache")) \(w.pool.currentURL?.path() ?? "")")]
        }

        // Stop and the person's hand count for good.
        for (name, isOver) in [("while the answer is settled", true), ("while the answer goes on", false)] {
            group {
                let w = world("stop\(isOver)")
                await w.open(site + "/trap/slowpart?\(isOver)")
                w.allowClicks()
                var isAtOnce = false
                w.whileAsking = {
                    guard w.offers == 1 else { return }
                    Task { @MainActor in
                        // Between the yes and the click lie a few milliseconds: no pause in here.
                        let end = ContinuousClock.now + .seconds(5)
                        while w.tab.hold?.isLifted != true, ContinuousClock.now < end { await Task.yield() }
                        let before = w.tab.halts
                        w.turn.cancelWrites()
                        isAtOnce = w.tab.halts > before
                        if isOver { w.turns.end(w.turn); w.pool.endWork() }
                    }
                }
                let step = await w.click("Preise")
                let before = lab.got("GET shop.example.org/part?\(isOver)")
                await pause(700)
                return [said(isAtOnce && w.offers == 1 && lab.got("GET shop.example.org/part?\(isOver)") == before && step.status == "cancelled" && before == 0, "Stop during the repeated step, \(name): the click is not done", "\(before) \(w.asked) \(step.text)")]
            }
        }
        group {
            let w = world("load"), page = site + "/trap/plain?load"
            await w.open(page)
            let open = Task { @MainActor in await w.browse(["action": "open", "url": site + "/slow?load"]) }
            _ = await until { lab.got("GET shop.example.org/slow?load") == 1 }
            w.pool.takeOver()
            await types(w)
            let result = await open.value
            await pause(2600)
            let typed = await note(w)
            return [said(typed == "Von Hand" && w.pool.currentURL?.absoluteString == page && result.status == "stale_ref", "Take Over while a page is loading ends the load, and what the person types stays", "\(typed) \(w.pool.currentURL?.absoluteString ?? "") \(result.text)")]
        }
        for isAllowed in [false, true] {
            // WebKit was told to load, and the load has not begun: while the address is looked up, and right after.
            group {
                let w = world("begin\(isAllowed)"), page = site + "/trap/plain?begin\(isAllowed)", next = "/slow?begin\(isAllowed)"
                await w.open(page)
                var lookups = 0
                w.pool.resolvesToPrivateAddress = { _ in await MainActor.run { lookups += 1 }; try? await Task.sleep(for: .milliseconds(200)); return false }
                let open = Task { @MainActor in await w.browse(["action": "open", "url": site + next]) }
                let end = ContinuousClock.now + .seconds(20)
                while ContinuousClock.now < end, lookups < 2 || isAllowed && w.tab.pendingPolicyDecisions > 0 { await Task.yield() }
                let isEarly = w.tab.arriving.isEmpty
                w.pool.takeOver()
                await types(w)
                _ = await open.value
                await pause(2600)
                let typed = await note(w), isRight = typed == "Von Hand" && w.pool.currentURL?.absoluteString == page && !w.pool.isLoading && w.tab.ending.isEmpty
                return [said(isEarly && isRight && (isAllowed || lab.got("GET shop.example.org" + next) == 0), "Take Over \(isAllowed ? "in the moment before a load begins" : "while its address is looked up") ends it, and the bar shows the page that is there", "\(isEarly) \(typed) \(w.pool.currentURL?.absoluteString ?? "") \(w.pool.isLoading) \(w.tab.ending.count) \(lab.got("GET shop.example.org" + next))")]
            }
        }
        group {
            // The person's own load, and their stop button before it has begun.
            let w = world("stop-button"), page = site + "/trap/plain?button"
            await w.open(page)
            w.turns.end(w.turn); w.pool.endWork()
            await types(w)
            await w.pool.navigateManually(site + "/slow?button")
            let isEarly = w.tab.arriving.isEmpty
            for _ in 0..<200 where w.tab.awaitingViews.isEmpty && w.tab.arriving.isEmpty { await pause(2) }
            w.pool.stop()
            await pause(2600)
            let typed = await note(w)
            return [said(isEarly && typed == "Von Hand" && w.pool.currentURL?.absoluteString == page && !w.pool.isLoading && w.tab.ending.isEmpty && w.tab.awaitingViews.isEmpty, "the person's stop button ends a load that has hardly begun, and the bar shows the page that is there", "\(isEarly) \(typed) \(w.pool.currentURL?.absoluteString ?? "") \(w.pool.isLoading) \(w.tab.ending.count) \(w.tab.awaitingViews.count)")]
        }
        group {
            let w = await held("load-held")
            let open = Task { @MainActor in await w.browse(["action": "open", "url": site + "/slow?held"]) }
            _ = await until { lab.got("GET shop.example.org/slow?held") == 1 }
            w.pool.takeOver()
            await types(w)
            _ = await open.value
            await pause(2600)
            let isHeld = w.tab.isHeld
            key(w.tab.webView)
            let typed = await note(w)
            return [said(typed == "Von Hand" && isHeld && w.tab.hold == nil, "the same from a page that can only read, which it still can until their next key", "\(typed) \(isHeld)")]
        }
        group {
            let w = world("lookup")
            await w.open(site + "/trap/plain?lookup")
            var asks = false
            w.pool.resolvesToPrivateAddress = { _ in await MainActor.run { asks = true }; try? await Task.sleep(for: .milliseconds(700)); return false }
            let open = Task { @MainActor in await w.browse(["action": "open", "url": site + "/list?lookup"]) }
            _ = await until { asks }
            w.pool.takeOver()
            await types(w)
            _ = await open.value
            await pause(1500)
            let typed = await note(w)
            return [said(typed == "Von Hand" && lab.got("GET shop.example.org/list?lookup") == 0, "Take Over before a page is asked for: it never is", "\(typed) \(lab.got("GET shop.example.org/list?lookup"))")]
        }

        // A no stays a no, and a yes is for its own step.
        group {
            let w = world("no"), path = "POST shop.example.org/retry?no"
            await w.open(site + "/trap/retry?no")
            w.allowClicks()
            w.yes = false
            let no = await w.click("Preise")
            w.yes = true
            let page = await w.browse(["action": "snapshot"])
            let fill = await w.browse(["action": "fill", "ref": page.ref("Notiz"), "text": "Kim"])
            let once = lab.got(path)
            w.all = .forThisAnswer
            let more = await w.browse(["action": "fill", "ref": page.ref("Notiz"), "text": "Kim B.", "snapshot_id": fill.data["snapshot_id"] ?? ""])
            await pause(500)
            return [said(no.status == "cancelled" && fill.done && once == 0 && w.tab.shut.count == 1, "what the person said no to stays unsent after a yes to typing", "\(once) \(fill.text)"),
                    said(more.done && lab.got(path) == 0 && w.tab.hold == nil && w.offers == 3, "it stays unsent also after “Allow on … for This Answer”", "\(lab.got(path)) \(w.asked) \(more.text)")]
        }
        group {
            // Another step wanted this and nobody was asked yet: a yes to typing is none to that either.
            let w = world("other")
            await w.open(site + "/trap/counts?other")
            w.allowClicks()
            _ = await w.click("Preise")
            let page = await w.browse(["action": "snapshot"])
            let fill = await w.browse(["action": "fill", "ref": page.ref("Suche"), "text": "Kim"])
            let isIn = await until(5) { await (w.script("document.getElementById('found').textContent") as? String)?.isEmpty == false }
            await pause(300)
            return [said(fill.done && isIn && lab.got("POST shop.example.org/count?other") == 0, "a yes to typing lets the page look up what was typed, but not send what an earlier click wanted", "\(isIn) \(lab.got("POST shop.example.org/count?other")) \(fill.text)"),
                    said(w.tab.isHeld, "after a step with a yes of its own the page can only read again")]
        }

        // The key that takes the page is no yes; the next one is their own.
        group {
            let w = world("hand")
            await w.open(site + "/trap/soon?hand")
            w.allowClicks()
            let step = Task { @MainActor in await w.click("Preise") }
            _ = await until { await (w.script("document.getElementById('out').textContent") as? String)?.isEmpty == false }
            key(w.tab.webView)
            _ = await step.value
            await pause(1200)
            let isTold = await until { w.pool.isKeptBack }, first = lab.got("POST shop.example.org/spaeter?hand"), isHeld = w.tab.isHeld
            key(w.tab.webView)
            return [said(isTold && !w.pool.isKeptBack, "the bar says that the page wanted to load something, until it may", "\(isTold) \(w.pool.isKeptBack)"),
                    said(w.pool.isPaused && first == 0 && isHeld && w.tab.hold == nil, "the key that interrupts her does not let out what her click had planned; the next one frees the page", "\(first) \(isHeld)")]
        }
        group {
            let w = await held("wheel", "/trap/scrolls")
            @MainActor func scroll() {
                if let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -400, wheel2: 0, wheel3: 0).flatMap(NSEvent.init(cgEvent:)) { w.tab.webView?.scrollWheel(with: event) }
            }
            scroll()
            let working = w.tab.isHeld
            w.nextAnswer(); w.turns.end(w.turn)
            scroll()
            _ = await w.script("scrollTo(0, 1500)")
            let isIn = await until(5) { lab.got("GET shop.example.org/part?scrolled") > 0 }
            return [said(working && w.tab.hold == nil && isIn, "scrolling by the person frees the page once Pippa is done with it, not before", "\(working) \(isIn)")]
        }

        // Pages that are busy, and pages that send for another.
        for isBefore in [false, true] {
            group {
                let w = world("busy\(isBefore)")
                w.pool.answerLimit = .milliseconds(500)
                await w.open(site + "/trap/busy")
                await types(w)
                w.allowClicks()
                let tab = await w.browse(["action": "snapshot"]).ref("Preise")
                if isBefore { _ = await w.script("setTimeout(() => { const start = Date.now(); while (Date.now() - start < 6000) {} }, 50); 1"); await pause(100) }
                let step = Task { @MainActor in await w.browse(["action": "click", "ref": tab]) }
                _ = await until { w.tab.isHeld }
                await pause(400)
                let begin = ContinuousClock.now
                w.pool.takeOver()
                _ = await step.value
                let took = ContinuousClock.now - begin, isTold = await until(4) { w.pool.isStuck }
                let isBack = await until(20) { !w.pool.isStuck }
                let typed = await note(w)
                return [said(took < .seconds(2) && isTold && isBack && w.pool.trouble == nil && w.pool.isPaused, "Take Over works at once on a page that is busy \(isBefore ? "before" : "after") her click, a line says that it does not answer, and goes when it does", "\(took) \(isTold) \(isBack)"),
                        said(typed == "Von Hand", "a page busy \(isBefore ? "before" : "after") her click is never ended by itself", typed)]
            }
        }
        group {
            let w = world("channel")
            await w.open(site + "/trap/channel")
            let other = w.pool.tab(for: "zwei")
            w.pool.selectConversation("zwei")
            await w.pool.loadManually(URL(string: site + "/trap/channel?zwei")!, in: other)
            _ = await until { other.sites.count == 1 && !w.pool.isLoading }
            w.pool.selectConversation("lab")
            w.allowClicks()
            _ = await w.click("Preise")
            await pause(600)
            let held = other.isHeld
            key(other.webView)
            return [said(held && lab.got("POST shop.example.org/channel") == 0, "another conversation's page of the same site sends nothing for a held one", "\(held) \(lab.got("POST shop.example.org/channel"))"),
                    said(other.hold == nil && w.tab.isHeld, "and the person's key frees that page alone")]
        }
        group {
            let w = world("doors")
            await w.open(site + "/trap/plain?doors")
            let doors = await w.script("[typeof RTCPeerConnection, typeof WebTransport, typeof SharedWorker, typeof navigator.serviceWorker, typeof BroadcastChannel].join()") as? String
            return [said(doors == "undefined,undefined,undefined,undefined,function", "a page has no calls, no WebTransport and no workers shared with other pages", doors ?? "nil")]
        }

        // Addresses that act, also at the end of a redirect.
        group {
            let w = world("redirect")
            await w.open(site + "/trap/plain?redirect")
            w.yes = false
            let gone = await w.browse(["action": "open", "url": site + "/go"])
            let card = w.cards.last?.message ?? "", again = await w.browse(["action": "open", "url": site + "/users/sign_out?r"])
            return [said(w.asked == ["open", "goto"] && card.contains("“sign_out”") || card.contains("„sign_out“"), "a redirect to an address that acts asks, and the card names the word", card),
                    said(gone.status == "cancelled" && again.status == "cancelled" && w.asked.count == 2 && lab.got("GET shop.example.org/users/sign_out?r") == 0, "after a no it stays closed", "\(gone.text) \(w.asked)")]
        }
        var out: [Outcome] = []
        for task in running { out += await task.value }
        return out
    }

    /// What everyday tasks cost once the clicks on the site are allowed: cards after the one that opened the page.
    static func everyday(_ lab: BrowserLab, _ folder: URL) async -> [(Bool, String)] {
        func text(_ w: BrowserLabWorld, _ id: String) async -> String { await w.script("document.getElementById('\(id)')?.textContent.trim() ?? 'gone'") as? String ?? "nil" }
        func fill(_ w: BrowserLabWorld, _ field: String, _ text: String) async { let page = await w.browse(["action": "snapshot"]); _ = await w.browse(["action": "fill", "ref": page.ref(field), "text": text]) }
        func form(_ w: BrowserLabWorld, _ field: String, _ text: String, _ button: String) async {
            let page = await w.browse(["action": "snapshot"])
            _ = await w.browse(["action": "form", "fields": [["ref": page.ref(field), "text": text]], "submit": page.ref(button)])
        }
        let tasks: [(String, Int, String, @MainActor (BrowserLabWorld) async -> String)] = [
            ("a search with suggestions", 1, "/list q=lampe", { w in await fill(w, "Suche", "lampe"); await pause(300); _ = await w.click("Lampe"); return (w.pool.currentURL?.path() ?? "") + " " + (w.pool.currentURL?.query() ?? "") }),
            ("a search with Return", 1, "/list q=lampe", { w in
                await fill(w, "Suche", "lampe")
                let page = await w.browse(["action": "snapshot"])
                _ = await w.browse(["action": "press", "value": "Enter", "ref": page.ref("Suche")])
                return (w.pool.currentURL?.path() ?? "") + " " + (w.pool.currentURL?.query() ?? "")
            }),
            ("refusing cookies", 0, "gone", { w in _ = await w.click("Alle ablehnen"); return await text(w, "onetrust-consent-sdk") }),
            ("a filter", 1, "Gefiltert rot", { w in _ = await w.click("Farbe"); _ = await w.click("Rot"); return await text(w, "res") }),
            ("a calendar", 1, "Februar Gewählt 14", { w in _ = await w.click("Datum"); _ = await w.click("Nächster"); let month = await text(w, "mon"); _ = await w.click("14"); return month + " " + (await text(w, "day")) }),
            ("three clicks on a map", 1, "Zoom 4", { w in for _ in 0..<3 { _ = await w.click("Karte") }; return await text(w, "map") }),
            ("a tab that loads its part", 1, "Bewertungen da", { w in _ = await w.click("Bewertungen"); _ = await w.click("Bewertungen"); return await text(w, "res2") }),
            // Each form is sent with a yes of its own.
            ("a form in two steps", 2, "Fertig", { w in await form(w, "Name", "Kim", "Weiter gehen"); await form(w, "Ort", "Ulm", "Absenden"); return await text(w, "ms") }),
        ]
        var running: [Task<Outcome, Never>] = []
        for (index, (name, cards, wanted, body)) in tasks.enumerated() {
            running.append(Task { @MainActor in
                let w = BrowserLabWorld(lab, files: folder.appendingPathComponent("\(index)"))
                await w.open(site + "/daily")
                w.allowClicks()
                w.all = .forThisAnswer
                let got = await body(w), asked = Array(w.asked.dropFirst())
                return said(asked.count == cards && got == wanted, "everyday: \(name) costs \(cards == 0 ? "no card" : cards == 1 ? "one card" : "\(cards) cards")", "\(asked) \(got)")
            })
        }
        // The yes for the answer: what it does not reach, and what ends it.
        running.append(Task { @MainActor in
            let w = BrowserLabWorld(lab, files: folder.appendingPathComponent("limits"))
            @MainActor func isAsked(_ body: @MainActor () async -> Void) async -> Bool { let before = w.asked.count; await body(); return w.asked.count > before }
            @MainActor func start() async { await w.open(site + "/daily"); w.allowClicks(everything: true) }
            await start()
            w.yes = false
            var wrong: [String] = []
            if await isAsked({ _ = await w.click("Karte") }) { wrong.append("map asks") }
            for name in ["Jetzt kaufen", "Merkliste löschen", "Abmelden", "Newsletter", "Zur Kasse"] where !(await isAsked { _ = await w.click(name) }) { wrong.append("no card: " + name) }
            if !(await isAsked { _ = await w.browse(["action": "open", "url": site + "/konto/loeschen"]) }) { wrong.append("acting address") }
            w.pool.takeOver(); w.pool.giveBack()
            _ = await w.browse(["action": "snapshot"])
            if !(await isAsked { _ = await w.click("Karte") }) { wrong.append("still there after Take Over") }
            await start()
            await w.pool.loadManually(URL(string: "http://other.example.net/")!, in: w.tab)
            _ = await until { w.pool.currentURL?.host() == "other.example.net" && !w.pool.isLoading }
            w.yes = true
            await w.open(site + "/daily")
            w.yes = false
            if !(await isAsked { _ = await w.click("Karte") }) { wrong.append("still there after another site") }
            await start()
            w.nextAnswer()
            if !(await isAsked { _ = await w.click("Karte") }) { wrong.append("still there in the next answer") }
            return said(wrong.isEmpty, "“Allow on … for This Answer” never reaches buying, deleting, signing out or an address that acts, and ends with Take Over, another site and the answer", wrong.joined(separator: "; "))
        })
        var out: [Outcome] = []
        for task in running { out.append(await task.value) }
        return out
    }
}
