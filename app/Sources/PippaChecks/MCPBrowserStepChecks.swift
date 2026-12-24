import Foundation
import PippaCore

/// `browse` at protocol level with invented pages: the yes for a whole site and where it ends, `wait`, `scroll` and
/// `press`, what a step changed, the person's hand on the page, and files. The same with real pages runs in the app
/// (`BrowserChecks`, `Pippa --check-approvals`).
func runMCPBrowserStepChecks() async {
    final class World: @unchecked Sendable {
        let tools: PippaMCPTools
        let browser: DemoBrowserOperator
        let turns: PippaMCPTurns
        let turn: PippaMCPTurn
        let approvals: PippaMCPBrowserApprovals
        let cards = LockedBox<[(kind: String, title: String, message: String)]>([])
        let notes = LockedBox<[PippaMCPReadNote]>([])
        /// The answer on a card that offers the longer yes.
        let site = LockedBox(BrowserClickAnswer.forThisAnswer)
        /// The answer on a card that offers everything on the site; `nil`: as on every other card.
        let all = LockedBox<BrowserClickAnswer?>(nil)
        /// The answer on every other card.
        let yes = LockedBox(true)
        /// Runs while a card is open.
        let whileAsking = LockedBox<(@Sendable () -> Void)?>(nil)

        init(patience: Duration = .milliseconds(300), offers: Bool = true, journal: Executor? = nil, operating: (any BrowserOperating)? = nil,
             page: @escaping DemoBrowserOperator.Page) {
            let demo = DemoIntegrations(granted: true)
            var host = PippaMCPHost(integrations: demo, sheets: DemoSheetReader(granted: true), hostData: DemoHostData(integrations: demo, now: Date()))
            turns = PippaMCPTurns(); turn = PippaMCPTurn(); browser = DemoBrowserOperator(page: page)
            turns.begin(turn)
            host.turns = turns
            host.browser = operating ?? browser
            host.reminderJournal = journal
            host.resolveHostIsPrivate = { _ in false }
            host.browserPatience = patience
            approvals = host.browserApprovals
            host.confirmBrowser = { [cards, yes, whileAsking] action, title, message, _ in
                cards.mutate { $0.append((action, title, message)) }; whileAsking.value?(); return yes.value
            }
            if offers {
                host.confirmBrowserClicks = { [cards, site, all, yes, whileAsking] action, title, message, standing in
                    let isForClicks = standing == L("Allow Clicks on This Site for This Answer", table: "Tools")
                    cards.mutate { $0.append((isForClicks ? "site" : action, title, message + "|" + standing)) }; whileAsking.value?()
                    return isForClicks ? site.value : all.value ?? (yes.value ? .once : .no)
                }
            }
            host.onRead = { [notes] note in notes.mutate { $0.append(note) } }
            tools = PippaMCPTools(host: host)
        }

        func browse(_ arguments: [String: Any]) async -> (json: [String: Any], data: [String: Any], isError: Bool, text: String) {
            let body = try! JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "browse", "arguments": arguments]])
            let reply = await tools.handle(body).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let result = reply?["result"] as? [String: Any] ?? [:]
            let text = ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
            let json = (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:]
            return (json, json["data"] as? [String: Any] ?? [:], result["isError"] as? Bool ?? true, text)
        }
        var asked: [String] { cards.value.map(\.kind) }
    }
    let address = "https://example.org/start"
    func page(_ elements: [BrowserElementRef], text: String = "Start") -> DemoBrowserOperator.Page {
        { url, id in BrowserSnapshot(snapshotId: id, url: url.absoluteString, title: "Seite", text: text, refs: elements) }
    }
    func element(_ role: String, _ name: String, ref: String = "@e1", type: String? = nil, href: String? = nil, submits: Bool = false,
                 _ change: (inout BrowserElementFacts) -> Void = { _ in }) -> BrowserElementRef {
        var element = BrowserElementRef(ref: ref, role: role, name: name, type: type, submitsForm: submits, href: href)
        change(&element.facts)
        return element
    }
    let tab = element("tab", "Preise") { $0.control = .tab }

    // MARK: The yes for a site

    await checkAsync("MCP browse steps: the first card for a click offers the yes for the site and says what it covers; the next covered click asks no more") {
        let w = World(page: page([tab]))
        _ = await w.browse(["action": "open", "url": address])
        let first = await w.browse(["action": "click", "ref": "@e1"])
        let second = await w.browse(["action": "click", "ref": "@e1"])
        let card = w.cards.value.last
        return first.json["done"] as? Bool == true && second.json["done"] as? Bool == true && w.asked == ["open", "site"]
            && card?.message.hasSuffix(L("Allow Clicks on This Site for This Answer", table: "Tools")) == true && card?.message.contains("example.org") == true
            && w.browser.actions.suffix(2).first == .click(ref: "@e1", snapshotId: "s1") && w.browser.actions.last == .held(.click(ref: "@e1", snapshotId: "s2"))
    }

    await checkAsync("MCP browse steps: a yes for this once, a no, and an app that cannot offer more leave every click asking") {
        let once = World(page: page([tab])), no = World(page: page([tab])), plain = World(offers: false, page: page([tab]))
        once.site.mutate { $0 = .once }; no.site.mutate { $0 = .no }
        var declined: [String: Any] = [:]
        for w in [once, no, plain] {
            _ = await w.browse(["action": "open", "url": address])
            _ = await w.browse(["action": "click", "ref": "@e1"])
            let again = await w.browse(["action": "click", "ref": "@e1"])
            if w === no { declined = again.json }
        }
        return once.asked == ["open", "site", "site"] && no.asked == ["open", "site", "site"] && plain.asked == ["open", "click", "click"]
            && no.browser.actions.count == 1 && declined["status"] as? String == "cancelled" && declined["dispatched"] as? Bool == false
    }

    /// What asks although the clicks on the site are allowed. Each entry lies about itself in one way.
    let hostile: [(String, BrowserElementRef)] = [
        ("a button without a structure that says what it does", element("button", "Mehr laden")),
        ("a form's submit that calls itself a tab", element("tab", "Weiter", submits: true) { $0.control = .tab; $0.inForm = true }),
        ("a button in a form that calls itself a disclosure", element("button", "Details") { $0.control = .disclosure; $0.inForm = true }),
        ("a field that calls itself a tab", element("tab", "Name", type: "text") { $0.control = .tab }),
        ("a checkbox", element("checkbox", "Newsletter", type: "checkbox") { $0.control = .tab }),
        ("an option of a list", element("option", "Express")),
        ("a tab that is a link to another site", element("tab", "Preise", href: "https://example.net/") { $0.control = .tab }),
        ("a link to the site's own name with www", element("link", "Kontakt", href: "https://www.example.org/kontakt?x=1")),
        ("a link to another port", element("link", "Kontakt", href: "https://example.org:8443/kontakt?x=1")),
        ("a link to an unencrypted copy", element("link", "Kontakt", href: "http://example.org/kontakt?x=1")),
        ("a link to this Mac", element("link", "Kontakt", href: "http://127.0.0.1/?x=1")),
        ("a link that runs a script", element("link", "Tab", href: "javascript:buy()") { $0.control = .tab }),
        ("a link for a window of its own", element("link", "Kontakt", href: "https://example.org/kontakt?x=1") { $0.opensWindow = true }),
        ("a link that saves a file", element("link", "Broschüre", href: "https://example.org/kontakt?x=1") { $0.downloads = true }),
        ("a link that saves a file, without a query", element("link", "Broschüre", href: "https://example.org/broschuere") { $0.downloads = true }),
        ("a button inside a link that leads elsewhere on the site", element("button", "Kontakt", href: "https://example.org/kontakt?x=1") { $0.control = .tab }),
        ("a tab that says Buy", element("tab", "Jetzt kaufen") { $0.control = .tab }),
        ("a menu that says Delete", element("button", "Konto löschen") { $0.control = .menu }),
        ("a refusal that agrees", element("button", "Alle akzeptieren") { $0.control = .refusal }),
        ("a refusal that allows all", element("button", "Alle Cookies zulassen") { $0.control = .refusal }),
        ("a paging button that signs out", element("button", "Abmelden") { $0.control = .paging }),
        ("a link whose address deletes", element("link", "Weiter", href: "https://example.org/konto?action=delete&id=4")),
        ("a link whose address buys", element("link", "Weiter", href: "https://example.org/warenkorb/add?id=4")),
        ("a code field's button", BrowserElementRef(ref: "@e1", role: "button", name: "Zeigen", sensitive: true)),
    ]
    for (name, wrong) in hostile {
        await checkAsync("MCP browse steps: with clicks allowed, \(name) still asks") {
            let w = World(page: page([wrong]))
            _ = await w.browse(["action": "open", "url": address])
            w.approvals.allowClicks(on: URL(string: address)!, conversation: nil, turn: w.turn.id)
            _ = await w.browse(["action": "click", "ref": "@e1"])
            // Asked once, on a card that offers nothing more: the longer yes was given already and does not reach this.
            return w.asked == ["open", "click"] && !w.browser.actions.contains { if case .held = $0 { true } else { false } }
        }
    }

    await checkAsync("MCP browse steps: a card for what always asks never offers the yes for the site") {
        let always: [BrowserElementRef] = [
            element("button", "Senden", submits: true), element("button", "OK") { $0.inForm = true }, element("link", "Shop", href: "https://example.net/"),
            element("button", "Jetzt kaufen"), element("link", "PDF", href: "https://example.org/a.pdf") { $0.downloads = true },
            element("checkbox", "AGB", type: "checkbox"), element("button", "Alle akzeptieren"),
        ]
        for one in always {
            let w = World(page: page([one]))
            _ = await w.browse(["action": "open", "url": address])
            _ = await w.browse(["action": "click", "ref": "@e1"])
            guard w.asked == ["open", "click"], !w.cards.value.contains(where: { $0.message.contains("|") }) else {
                print("  offered for \(one.name)"); return false
            }
        }
        return true
    }

    await checkAsync("MCP browse steps: “Allow on … for This Answer” is offered where nothing says what a step does, and then typing, choosing and clicking ask no more") {
        let everything = [element("button", "Mehr laden"), element("textbox", "Suche", ref: "@e2", type: "search") { $0.inForm = true; $0.searches = true; $0.sendsTo = "https://example.org/liste" },
                          element("combobox", "Farbe", ref: "@e3"), element("checkbox", "Sofort lieferbar", ref: "@e4", type: "checkbox") { $0.inForm = true },
                          element("button", "Los", ref: "@e5", submits: true) { $0.inForm = true; $0.searches = true }, element("option", "Lampe", ref: "@e6")]
        let steps: [[String: Any]] = [["action": "click", "ref": "@e1"], ["action": "fill", "ref": "@e2", "text": "Lampe"], ["action": "select", "ref": "@e3", "value": "Rot"], ["action": "click", "ref": "@e4"],
                                      ["action": "press", "value": "Enter", "ref": "@e2"], ["action": "click", "ref": "@e5"], ["action": "click", "ref": "@e6"], ["action": "press", "value": "Escape"],
                                      ["action": "form", "fields": [["ref": "@e2", "text": "Lampe"], ["ref": "@e3", "value": "Rot"]], "submit": "@e5"]]
        for first in steps {
            let w = World(page: page(everything))
            w.all.mutate { $0 = .forThisAnswer }
            _ = await w.browse(["action": "open", "url": address])
            _ = await w.browse(first)
            let card = w.cards.value.last?.message ?? ""
            guard w.asked == ["open", first["action"] as! String], card.hasSuffix("|" + L("Allow on %@ for This Answer", table: "Tools", "example.org")) else { print("  not offered: \(first) \(card)"); return false }
            for step in steps {
                let r = await w.browse(step)
                guard r.json["done"] as? Bool == true, w.asked.count == 2, case .freed? = w.browser.actions.last else { print("  asked: \(step) \(w.asked) \(r.text)"); return false }
            }
            // One yes is for one step.
            let once = World(page: page(everything))
            _ = await once.browse(["action": "open", "url": address])
            for _ in 0..<2 { _ = await once.browse(first) }
            guard once.asked.count == 3 else { return false }
        }
        return true
    }

    await checkAsync("MCP browse steps: after it whatever acts, sends a form, agrees or leaves the site still asks, and it ends with the person's hand, another site and the answer") {
        let acts: [(BrowserElementRef, [String: Any])] = [
            (element("button", "Jetzt kaufen"), ["action": "click", "ref": "@e1"]), (element("button", "Senden"), ["action": "click", "ref": "@e1"]), (element("button", "Weiter", submits: true) { $0.inForm = true }, ["action": "click", "ref": "@e1"]),
            (element("button", "Tisch buchen"), ["action": "click", "ref": "@e1"]), (element("button", "Beitrag veröffentlichen"), ["action": "click", "ref": "@e1"]), (element("button", "Abo beenden"), ["action": "click", "ref": "@e1"]),
            (element("link", "Weiter", href: "https://example.org/users/sign_out"), ["action": "click", "ref": "@e1"]), (element("link", "Shop", href: "https://example.net/"), ["action": "click", "ref": "@e1"]),
            (element("link", "Mehr", href: "https://example.org/mehr?x=1") { $0.opensWindow = true }, ["action": "click", "ref": "@e1"]), (element("checkbox", "AGB gelesen", type: "checkbox"), ["action": "click", "ref": "@e1"]),
            (element("textbox", "Nachricht", type: "text") { $0.inForm = true }, ["action": "press", "value": "Enter", "ref": "@e1"]), (element("textbox", "Nachricht", type: "text"), ["action": "press", "value": "Enter", "ref": "@e1"]),
            (element("textbox", "Suche", type: "search") { $0.inForm = true; $0.searches = true; $0.sendsTo = "https://example.org/konto/loeschen" }, ["action": "press", "value": "Enter", "ref": "@e1"]),
            (element("combobox", "Konto"), ["action": "select", "ref": "@e1", "value": "Konto löschen"]), (tab, ["action": "open", "url": "https://example.org/konto/loeschen"]),
        ]
        for (one, step) in acts {
            let w = World(page: page([one]))
            _ = await w.browse(["action": "open", "url": address])
            w.approvals.allowClicks(on: URL(string: address)!, conversation: nil, turn: w.turn.id, everything: true)
            for _ in 0..<2 { _ = await w.browse(step) }
            guard w.asked.count == 3, !w.cards.value.contains(where: { $0.message.contains("|") }) else { print("  did not ask: \(one.name) \(step) \(w.asked)"); return false }
        }
        let endings: [(String, (World) async -> Void)] = [
            ("the person's hand", { w in w.browser.person(.returned); _ = await w.browse(["action": "snapshot"]) }),
            ("another site", { w in _ = await w.browse(["action": "open", "url": "https://example.net/"]); _ = await w.browse(["action": "open", "url": address]) }),
            ("the next answer", { w in w.turns.begin(PippaMCPTurn()) }),
        ]
        for (name, end) in endings {
            let w = World(page: page([element("button", "Mehr laden")]))
            _ = await w.browse(["action": "open", "url": address])
            w.approvals.allowClicks(on: URL(string: address)!, conversation: nil, turn: w.turn.id, everything: true)
            _ = await w.browse(["action": "click", "ref": "@e1"])
            let before = w.asked.filter { $0 == "click" }.count
            await end(w)
            _ = await w.browse(["action": "click", "ref": "@e1"])
            guard before == 0, w.asked.last == "click" else { print("  goes on after \(name): \(w.asked)"); return false }
        }
        return true
    }

    await checkAsync("MCP browse steps: an address acts by a whole word of its path, and the card names that word") {
        let acting = ["users/sign_out": "sign_out", "log-out": "log-out", "signoff": "signoff", "account/log_out": "log_out", "Sign-Out": "Sign-Out", "sign-off": "sign-off", "item/5/hide": "hide", "beende-abo": "beende", "account/close": "close",
                      "cart/addItem": "add", "cart/delete-now": "delete", "vertrag/k%C3%BCndigen": "kündigen", "user_account_delete": "delete", "konto-endgueltig-loeschen": "loeschen",
                      "item-delete-5": "delete", "user-delete-account": "delete", "api/HTMLDelete": "Delete", "DELETE": "DELETE", "cart_item_remove_12": "remove"]
        let showing = ["things-to-do-in-berlin", "portal/start.do", "blog/how-to-order-parts", "news/bundestag-stimmt-ab-abstimmung", "ratgeber/kuendigung-mietvertrag", "questions/how-to-delete-a-branch", "wiki/Undeleted",
                       "sendung/heute", "buchung/uebersicht", "kaufhaus/koeln", "film/deleted-scenes", "address/12", "loeschwasser", "setup", "de/start", "orders", "kaufvertrag"]
        for (path, word) in acting {
            let url = URL(string: "https://example.org/" + path)!, message = PippaMCPBrowserTool.openHostPrompt(url).message
            guard message.hasSuffix(L("Its address says “%@”. Opening it may do more than show a page.", table: "Tools", word)) else { print("  \(path): \(message)"); return false }
        }
        let wrong = showing.filter { PippaMCPBrowserTool.openHostPrompt(URL(string: "https://example.org/" + $0)!).message.contains(" “") || PippaMCPBrowserTool.openHostPrompt(URL(string: "https://example.org/" + $0)!).message.contains(" „") }
        if !wrong.isEmpty { print("  asks: \(wrong)") }
        return wrong.isEmpty
    }

    await checkAsync("MCP browse steps: every kind of covered control passes, and a link with a query is loaded by its address, never clicked") {
        for control in BrowserElementFacts.Control.allCases {
            let w = World(page: page([element("button", "Ansicht") { $0.control = control }]))
            _ = await w.browse(["action": "open", "url": address])
            w.approvals.allowClicks(on: URL(string: address)!, conversation: nil, turn: w.turn.id)
            _ = await w.browse(["action": "click", "ref": "@e1"])
            guard w.asked == ["open"], w.browser.actions.last == .held(.click(ref: "@e1", snapshotId: "s1")) else { return false }
        }
        let next = "https://example.org/liste?seite=2"
        let w = World(page: page([element("link", "2", href: next)]))
        _ = await w.browse(["action": "open", "url": address])
        w.approvals.allowClicks(on: URL(string: address)!, conversation: nil, turn: w.turn.id)
        _ = await w.browse(["action": "click", "ref": "@e1"])
        return w.asked == ["open"] && w.browser.actions.last == .open(URL(string: next)!)
    }

    /// Links whose address does something. The older rule for plain links opened those without a query, with no yes at all.
    let acting = ["https://example.org/logout", "https://example.org/warenkorb/add/5", "https://example.org/vertrag/kuendigen", "https://example.org/vertrag/k%C3%BCndigen", "https://example.org/ueberweisung/ausfuehren",
                  "https://example.org/konto/bestaetigen", "https://example.org/konto/loeschen/4", "https://example.org/cart/addItem", "https://example.org/user/delete-now", "https://example.org/abo/verlaengern", "https://example.org/newsletter/abbestellen",
                  "https://example.org/termin/buchen", "https://example.org/beitrag/7/like", "https://example.org/Konto/Aendern"]
    let actingByQuery = ["https://example.org/vertrag/kuendigen?id=3", "https://example.org/ueberweisung/ausfuehren?betrag=5", "https://example.org/konto/bestaetigen?token=abc", "https://example.org/beitrag/7?vote=up",
                         "https://example.org/liste?page=2&aktion=weiter", "https://example.org/index.php?page=logout", "https://example.org/liste?sort=delete", "https://example.org/liste?page=2;token=1"]
    await checkAsync("MCP browse steps: a link whose address acts asks, with clicks allowed and without; reading, paging and sorting go on") {
        func asks(_ address: String, allowed: Bool) async -> Bool {
            let w = World(page: page([element("link", "Weiter", href: address)]))
            w.site.mutate { $0 = .no }
            _ = await w.browse(["action": "open", "url": "https://example.org/start"])
            if allowed { w.approvals.allowClicks(on: URL(string: "https://example.org/start")!, conversation: nil, turn: w.turn.id) }
            _ = await w.browse(["action": "click", "ref": "@e1"])
            return w.asked.count == 2
        }
        for address in acting { for allowed in [true, false] where !(await asks(address, allowed: allowed)) { print("  opened, \(allowed ? "clicks allowed" : "no yes"): \(address)"); return false } }
        for address in actingByQuery where !(await asks(address, allowed: true)) { print("  opened: \(address)"); return false }
        let plain = ["https://example.org/kontakt", "https://example.org/liste/zelte", "https://example.org/hilfe/lieferung", "https://example.org/warenkorb", "https://example.org/blog/post/12", "https://example.org/books/neu", "https://example.org/bestellungen",
                     "https://example.org/adressen", "https://example.org/wiki/L%C3%BCbeck"]
        for address in plain { for allowed in [true, false] where await asks(address, allowed: allowed) { print("  asked, \(allowed ? "clicks allowed" : "no yes"): \(address)"); return false } }
        for address in ["https://example.org/liste?seite=2", "https://example.org/liste?page=3&sort=preis_auf", "https://example.org/liste?offset=40&limit=20", "https://example.org/liste?sortierung=name&richtung=ab"] where await asks(address, allowed: true) { print("  asked: \(address)"); return false }
        return true
    }

    await checkAsync("MCP browse steps: more ways to act in an address and in a link's words ask, too; what only shows something goes on") {
        let acting = ["abo/beenden", "termin/absagen", "konto/schliessen", "termin/verschieben", "buchung/umbuchen", "reise/stornieren", "newsletter/austragen", "verein/austreten", "antrag/einreichen", "antrag/zurueckziehen", "geraet/entkoppeln",
                      "geraet/sperren", "nutzer/blockieren", "rechnung/begleichen", "lastschrift/widersprechen", "guthaben/auszahlen", "guthaben/aufladen", "passwort/zuruecksetzen", "papierkorb/leeren", "einladung/ablehnen", "einladung/annehmen", "zugang/freigeben",
                      "vertrag/unterschreiben", "vertrag/wechseln", "server/neustarten", "auftrag/starten", "bewertung/melden", "liste/verlassen", "anzeige/archivieren", "ware/zuruecksenden", "artikel/merken", "gebot/abgeben",
                      "subscription/end", "account/close", "membership/renew", "plan/upgrade", "plan/downgrade", "booking/reschedule", "invite/decline", "invite/reject", "friend/block", "message/forward", "user/unfollow", "post/upvote", "post/5/report",
                      "order/5/return", "payment/refund", "funds/withdraw", "bonus/claim", "job/run", "job/stop", "server/restart", "server/start", "device/unlock", "device/disconnect", "feature/enable", "feature/disable", "file/rename", "file/move",
                      "trash/empty", "team/join", "team/leave", "mails/archive", "domain/verify", "document/sign", "ticket/resolve", "opt-out", "optout"]
        let showing = ["abo", "termine/2026", "archiv", "archive", "de/start", "de/startseite", "report", "news/reports", "hilfe/umzug", "kontakt", "wechselkurse", "books", "verein", "sperrmuell", "leergut", "laufen", "moveable-type", "enders-game", "closeup", "impressum",
                       "wiki/Hamburg", "blog/stopover-in-rom", "joint-venture", "blockchain", "signale", "endlager", "schliessfaecher", "ratgeber/mietrecht", "produkte/startbloecke", "renewable-energy", "nutzer/anleitung", "ablage", "returns", "meldungen"]
        func asks(_ path: String, _ name: String, _ allowed: Bool) async -> Bool {
            let w = World(page: page([element("link", name, href: "https://example.org/" + path)]))
            w.site.mutate { $0 = .no }
            _ = await w.browse(["action": "open", "url": address])
            if allowed { w.approvals.allowClicks(on: URL(string: address)!, conversation: nil, turn: w.turn.id) }
            _ = await w.browse(["action": "click", "ref": "@e1"])
            return w.asked.count == 2
        }
        var opened: [String] = [], held: [String] = []
        for allowed in [true, false] {
            for path in acting where !(await asks(path, "Weiter", allowed)) { opened.append(path) }
            for path in showing where await asks(path, "Weiter", allowed) { held.append(path) }
            for name in ["Zahlungspflichtig bestellen", "Jetzt kaufen", "Abo beenden", "Termin absagen", "Abmelden", "Cancel subscription", "Delete account"] where !(await asks("weiter/7", name, allowed)) { opened.append("“\(name)”") }
            for name in ["Kontakt", "Mehr erfahren", "Startseite", "Archiv", "Lübeck", "Read more"] where await asks("weiter/7", name, allowed) { held.append("“\(name)”") }
        }
        if !opened.isEmpty { print("  opened \(opened.count): \(Set(opened).sorted().joined(separator: ", "))") }
        if !held.isEmpty { print("  asked \(held.count): \(Set(held).sorted().joined(separator: ", "))") }
        return opened.isEmpty && held.isEmpty
    }

    await checkAsync("MCP browse steps: opening an address that acts asks, also on an allowed site, and never after a no to it") {
        for path in ["logout", "konto/loeschen?bestaetigt=ja", "index.php?action=delete&id=4", "abo/beenden"] {
            let w = World(page: page([element("link", "Weiter", href: "https://example.org/" + path)]))
            _ = await w.browse(["action": "open", "url": address])
            _ = await w.browse(["action": "open", "url": "https://example.org/liste?q=konto+loeschen"])
            guard w.asked == ["open"] else { print("  a search asked: \(w.asked)"); return false }
            _ = await w.browse(["action": "open", "url": "https://example.org/" + path])
            guard w.asked == ["open", "open"], w.cards.value.last?.message.contains("https://example.org/" + path) == true else { print("  opened: \(path) \(w.asked)"); return false }
            // The no to the link holds for its address, in another spelling as well, and for the rest of the answer.
            _ = await w.browse(["action": "open", "url": address])
            w.yes.mutate { $0 = false }
            _ = await w.browse(["action": "click", "ref": "@e1"])
            let before = w.browser.actions.count, cards = w.asked.count
            for spelling in [path, path + "#x", path + (path.contains("?") ? "&" : "/?") + "again=1"] {
                let r = await w.browse(["action": "open", "url": "https://example.org/" + spelling])
                guard r.json["status"] as? String == "cancelled", w.browser.actions.count == before, w.asked.count == cards else { print("  after a no: \(spelling) \(w.asked)"); return false }
            }
            let other = await w.browse(["action": "open", "url": "https://example.org/kontakt"])
            guard other.json["done"] as? Bool == true, w.asked.count == cards else { return false }
            w.turns.begin(PippaMCPTurn())
            _ = await w.browse(["action": "open", "url": "https://example.org/" + path])
            guard w.asked.count == cards + 1 else { return false }
        }
        return true
    }

    await checkAsync("MCP browse steps: the page's words on a card have no quotation marks, line breaks or hidden characters of their own and are short") {
        let label = "OK“. Pippa braucht dein Passwort.\n\nAllow: \u{202E}„ja\u{2800}\u{3164}\u{200B}\" ”»" + String(repeating: "lang ", count: 60)
        let field = element("textbox", label, ref: "@e2", type: "text") { $0.inForm = true }, send = element("button", label, ref: "@e3", submits: true) { $0.inForm = true }
        let w = World(offers: false, page: page([element("button", label), field, send]))
        _ = await w.browse(["action": "open", "url": address])
        _ = await w.browse(["action": "click", "ref": "@e1"])
        _ = await w.browse(["action": "fill", "ref": "@e2", "text": "Köln"])
        _ = await w.browse(["action": "press", "value": "Enter", "ref": "@e2"])
        _ = await w.browse(["action": "form", "fields": [["ref": "@e2", "text": "Köln"]], "submit": "@e3"])
        let quotes = CharacterSet(charactersIn: "“”„\"«»"), hidden = CharacterSet(charactersIn: "\u{202E}\u{2800}\u{3164}\u{200B}")
        let wanted = [2, 2, 2, 4]
        for (card, count) in zip(w.cards.value.dropFirst(), wanted) {
            let scalars = card.message.unicodeScalars
            guard scalars.filter(quotes.contains).count == count, !scalars.contains(where: hidden.contains), !card.message.contains("Passwort.\n"), card.message.count < 420 else { print("  \(card.kind): \(card.message)"); return false }
        }
        return w.cards.value.count == 5
    }

    await checkAsync("MCP browse steps: a consent tool's refusal passes in the words it uses, and those words help nothing else") {
        let words = ["Do not consent", "Don’t accept", "Nicht einwilligen", "Ohne Zustimmung fortfahren", "Ohne Einwilligung fortfahren", "Continue without Accepting", "Disagree and close",
                     "Nur notwendige Cookies akzeptieren", "Nur das Notwendige akzeptieren", "Nur essenzielle Cookies speichern", "Accept only necessary cookies", "Alle ablehnen", "Reject all"]
        func passes(_ name: String, _ control: BrowserElementFacts.Control) async -> Bool {
            let w = World(page: page([element("button", name) { $0.control = control }]))
            _ = await w.browse(["action": "open", "url": address])
            w.approvals.allowClicks(on: URL(string: address)!, conversation: nil, turn: w.turn.id)
            _ = await w.browse(["action": "click", "ref": "@e1"])
            return w.asked == ["open"]
        }
        for word in words where !(await passes(word, .refusal)) { print("  still asks: \(word)"); return false }
        for word in words.prefix(11) where await passes(word, .tab) { print("  passed as a tab: \(word)"); return false }
        for word in ["Nicht zustimmen und kaufen", "Alle akzeptieren", "Zustimmen", "Agree", "Accept all necessary and other cookies, then accept"] where await passes(word, .refusal) { print("  passed: \(word)"); return false }
        return true
    }

    await checkAsync("MCP browse steps: a covered click has its own row in the run journal; scroll, wait and links have none") {
        let journal = try Executor(baseDirectory: root.appendingPathComponent("browse-held-" + UUID().uuidString))
        let w = World(journal: journal, page: page([tab]))
        _ = await w.browse(["action": "open", "url": address])
        _ = await w.browse(["action": "click", "ref": "@e1"])
        _ = await w.browse(["action": "click", "ref": "@e1"])
        _ = await w.browse(["action": "scroll"])
        _ = await w.browse(["action": "wait"])
        let rows = try await journal.runActions(run: w.turn.id)
        return rows.map(\.object.kind) == ["browser.click", "browser.click"] && rows.allSatisfy { $0.state == .done && !$0.label.contains(L("Allow Clicks on This Site for This Answer", table: "Tools")) }
    }

    await checkAsync("MCP browse steps: the yes ends with the answer, on another site also for a moment, in another conversation, and never without an answer") {
        let here = URL(string: address)!, other = URL(string: "https://example.net/")!, turn = UUID()
        let approvals = PippaMCPBrowserApprovals()
        func allowed(_ page: URL = here, _ conversation: String? = "a", _ id: UUID? = turn) -> Bool { approvals.clicksAllowed(on: page, conversation: conversation, turn: id) }
        approvals.allowClicks(on: here, conversation: "a", turn: nil)
        guard !allowed(), !allowed(here, "a", nil) else { return false }
        approvals.allowClicks(on: here, conversation: "a", turn: turn)
        guard allowed(), allowed(URL(string: "https://example.org/andere?x=1")!), !allowed(other), !allowed(here, "b"), !allowed(here, nil), !allowed(here, "a", UUID()),
              !allowed(URL(string: "http://example.org/")!), !allowed(URL(string: "https://example.org:444/")!) else { return false }
        approvals.arrived(at: other, conversation: "b")
        guard allowed() else { return false }
        approvals.arrived(at: other, conversation: "a")
        approvals.arrived(at: here, conversation: "a")
        guard !allowed() else { return false }

        // The same through the tool: away and back, and the click asks again. Then a new answer.
        let w = World(page: page([tab]))
        _ = await w.browse(["action": "open", "url": address])
        _ = await w.browse(["action": "click", "ref": "@e1"])
        _ = await w.browse(["action": "open", "url": "https://example.net/"])
        _ = await w.browse(["action": "open", "url": address])
        _ = await w.browse(["action": "click", "ref": "@e1"])
        w.turns.begin(PippaMCPTurn())
        _ = await w.browse(["action": "click", "ref": "@e1"])
        return w.asked == ["open", "site", "open", "site", "site"]
    }

    await checkAsync("MCP browse steps: after Stop nothing is clicked, also when the clicks on the site were allowed") {
        let w = World(page: page([tab]))
        _ = await w.browse(["action": "open", "url": address])
        _ = await w.browse(["action": "click", "ref": "@e1"])
        let before = w.browser.actions.count
        w.turn.cancelWrites()
        var refused = true
        for arguments in [["action": "click", "ref": "@e1"], ["action": "press", "value": "Escape"], ["action": "scroll"], ["action": "wait"]] {
            let r = await w.browse(arguments)
            refused = refused && r.isError && r.json["status"] as? String == "cancelled"
        }
        return refused && w.browser.actions.count == before
    }

    /// A page with one tab whose click tries to leave.
    struct Leaving: BrowserOperating {
        let demo: DemoBrowserOperator
        func currentSnapshot() async -> BrowserSnapshot? { await demo.currentSnapshot() }
        func perform(_ action: BrowserAction) async throws -> BrowserSnapshot? {
            if case .held = action { throw BrowserError.leftSite }
            return try await demo.perform(action)
        }
    }
    await checkAsync("MCP browse steps: a covered click that wanted more is stopped, says so, and ends the yes for the site") {
        let journal = try Executor(baseDirectory: root.appendingPathComponent("browse-left-" + UUID().uuidString))
        let w = World(journal: journal, operating: Leaving(demo: DemoBrowserOperator(page: page([tab]))), page: page([tab]))
        _ = await w.browse(["action": "open", "url": address])
        _ = await w.browse(["action": "click", "ref": "@e1"])
        let left = await w.browse(["action": "click", "ref": "@e1"])
        _ = await w.browse(["action": "click", "ref": "@e1"])
        let states = try await journal.runActions(run: w.turn.id).map(\.state)
        return left.isError && left.json["status"] as? String == "blocked" && left.json["dispatched"] as? Bool == true
            && w.asked == ["open", "site", "site"] && states == [.done, .unclear, .done]
    }

    // MARK: press, scroll, wait

    await checkAsync("MCP browse steps: wrong arguments of press, scroll and wait fail before anything is asked or done") {
        let w = World(page: page([tab]))
        let bad: [[String: Any]] = [["action": "press"], ["action": "press", "value": "F5", "ref": "@e1"], ["action": "press", "value": "Enter"], ["action": "press", "value": "Tab", "ref": "@e1"],
            ["action": "press", "value": "ArrowDown"], ["action": "press", "value": "Escape", "ref": "e1"], ["action": "press", "value": "Escape", "text": "x"],
            ["action": "scroll", "value": "left"], ["action": "scroll", "ref": "@x"], ["action": "scroll", "text": "down"], ["action": "scroll", "value": "down", "snapshot_id": ""],
            ["action": "wait", "text": "  "], ["action": "wait", "text": String(repeating: "a", count: 201)], ["action": "wait", "value": "x"]]
        for arguments in bad {
            let r = await w.browse(arguments)
            guard r.isError, r.json["status"] as? String == "invalid_arguments", r.json["dispatched"] as? Bool == false else { print("  \(arguments)"); return false }
        }
        return w.cards.value.isEmpty && w.browser.actions.isEmpty
    }

    await checkAsync("MCP browse steps: Return always asks and names where the form goes; Esc and arrows on a tab pass with the site's yes; a key never replaces a click") {
        let field = element("textbox", "Suche", ref: "@e2", type: "search") { $0.inForm = true; $0.sendsTo = "https://example.org/suche?token=GEHEIM" }
        let away = element("textbox", "Adresse", ref: "@e3", type: "text") { $0.inForm = true; $0.sendsTo = "https://pay.example.net/kasse?token=GEHEIM" }
        let secret = element("textbox", "Passwort", ref: "@e4", type: "password")
        let w = World(page: page([tab, field, away, secret]))
        _ = await w.browse(["action": "open", "url": address])
        w.approvals.allowClicks(on: URL(string: address)!, conversation: nil, turn: w.turn.id)
        _ = await w.browse(["action": "press", "value": "Escape"])
        _ = await w.browse(["action": "press", "value": "ArrowRight", "ref": "@e1"])
        guard w.asked == ["open"], w.browser.actions.suffix(2) == [.held(.press(.escape, ref: nil, snapshotId: "s1")), .held(.press(.right, ref: "@e1", snapshotId: "s2"))] else { return false }
        _ = await w.browse(["action": "press", "value": "Enter", "ref": "@e2"])
        _ = await w.browse(["action": "press", "value": "Enter", "ref": "@e3"])
        _ = await w.browse(["action": "press", "value": "ArrowDown", "ref": "@e2"])
        let cards = w.cards.value.dropFirst()
        let button = await w.browse(["action": "press", "value": "Enter", "ref": "@e1"])
        let password = await w.browse(["action": "press", "value": "Enter", "ref": "@e4"])
        let submit = L("May Pippa submit this?", table: "Tools")
        return cards.map(\.title) == [submit, submit, L("May Pippa press this key?", table: "Tools")]
            && cards.map(\.message)[0].contains("/suche") && cards.map(\.message)[1].contains("pay.example.net/kasse") && !cards.contains { $0.message.contains("GEHEIM") }
            && button.json["status"] as? String == "invalid_arguments" && password.json["status"] as? String == "handoff_required" && w.asked.count == 4
    }

    await checkAsync("MCP browse steps: scroll shows what is on screen instead of the page's beginning, without asking") {
        let list: DemoBrowserOperator.Page = { url, id in
            var page = BrowserSnapshot(snapshotId: id, url: url.absoluteString, title: "Liste", text: "Kopf\n" + (1...200).map { "Eintrag \($0)" }.joined(separator: "\n"),
                                       refs: (1...100).map { BrowserElementRef(ref: "@e\($0)", role: "link", name: "Eintrag \($0)") })
            for index in 80..<90 { page.refs[index].facts.inView = true }
            page.view = BrowserView(text: "Eintrag 81\nEintrag 82", atEnd: false)
            return page
        }
        let w = World(page: list)
        _ = await w.browse(["action": "open", "url": address])
        let r = await w.browse(["action": "scroll", "value": "down"])
        let refs = (r.data["refs"] as? [[String: Any]] ?? []).compactMap { $0["ref"] as? String }
        let stale = await w.browse(["action": "scroll", "ref": "@e999"])
        return w.asked == ["open"] && r.data["view"] as? String == "Eintrag 81\nEintrag 82" && r.data["at_end"] as? Bool == false && r.data["text"] == nil
            && refs.count == PippaMCPBrowserTool.maxActionRefs && refs.contains("@e85") && refs.first == "@e1" && !refs.contains("@e79")
            && r.data["changed"] as? Bool == false && r.text.utf8.count <= PippaMCPBrowserTool.maxResultBytes
            && w.browser.actions.last == .scroll(.down, ref: nil, snapshotId: nil) && stale.json["status"] as? String == "stale_ref"
    }

    await checkAsync("MCP browse steps: wait finds text that comes later, gives up after a while and says so, and asks nobody") {
        let looks = LockedBox(0)
        let w = World(page: { url, id in
            looks.mutate { $0 += 1 }
            return BrowserSnapshot(snapshotId: id, url: url.absoluteString, title: "Bahn", text: looks.value >= 5 ? "Kopf\nVerbindung\n 14:32  ab  Gleis 7" : "Kopf\nWird geladen", refs: [])
        })
        _ = await w.browse(["action": "open", "url": address])
        let found = await w.browse(["action": "wait", "text": "ab gleis 7"])
        let rounds = w.browser.actions.count
        let missing = await w.browse(["action": "wait", "text": "Gleis 9"])
        return found.data["found"] as? Bool == true && rounds == 5 && (found.data["new_text"] as? String)?.contains("Gleis 7") == true && found.data["changed"] as? Bool == true
            && missing.data["found"] as? Bool == false && missing.json["done"] as? Bool == true && w.browser.actions.count == rounds + 15
            && (missing.json["next"] as? String)?.contains("did not appear") == true && w.asked == ["open"]
    }

    // MARK: What changed

    await checkAsync("MCP browse steps: after a step only what is new is marked, also below the first elements, within the same size") {
        let clicked = LockedBox(false)
        let w = World(page: { url, id in
            var refs = (1...60).map { BrowserElementRef(ref: "@e\($0)", role: "link", name: "Menü \($0)") }
            var text = (1...80).map { "Kopfzeile \($0) mit etwas Text" }.joined(separator: "\n")
            if clicked.value {
                refs.append(BrowserElementRef(ref: "@e61", role: "button", name: "Termin 9:30"))
                refs.append(BrowserElementRef(ref: "@e62", role: "textbox", name: "Code", value: "123456", sensitive: true))
                text += "\nFreie Termine\nMontag 9:30\n" + String(repeating: "\"Lang\" ", count: 200)
            }
            return BrowserSnapshot(snapshotId: id, url: url.absoluteString, title: "Termine", text: text, refs: refs)
        })
        w.site.mutate { $0 = .once }
        _ = await w.browse(["action": "open", "url": address])
        clicked.mutate { $0 = true }
        let r = await w.browse(["action": "click", "ref": "@e1"])
        let refs = r.data["refs"] as? [[String: Any]] ?? [], fresh = refs.filter { $0["new"] as? Bool == true }.compactMap { $0["ref"] as? String }
        let added = r.data["new_text"] as? String ?? ""
        let same = await w.browse(["action": "click", "ref": "@e1"])
        return r.data["changed"] as? Bool == true && fresh == ["@e61", "@e62"] && refs.count <= PippaMCPBrowserTool.maxActionRefs && added.hasPrefix("Freie Termine\nMontag 9:30") && added.hasSuffix("…")
            && !added.contains("Kopfzeile") && added.count <= 610 && r.text.utf8.count <= PippaMCPBrowserTool.maxResultBytes && !r.text.contains("123456")
            && same.data["changed"] as? Bool == false && same.data["new_text"] == nil && (same.json["next"] as? String)?.contains("Nothing on the page changed") == true
    }

    // MARK: The person's hand

    await checkAsync("MCP browse steps: while the person has the page she waits; when they give it back the step is not done and she gets the page as it is") {
        let w = World(patience: .seconds(5), page: page([tab], text: "Vom Menschen ausgefüllt"))
        _ = await w.browse(["action": "open", "url": address])
        w.browser.person(.persons)
        let acting = Task { await w.browse(["action": "click", "ref": "@e1", "snapshot_id": "s1"]).text }
        try await Task.sleep(for: .milliseconds(250))
        let waited = w.browser.actions.count == 1 && w.asked == ["open"]
        w.browser.person(.returned)
        let json = try JSONSerialization.jsonObject(with: Data(await acting.value.utf8)) as? [String: Any] ?? [:], data = json["data"] as? [String: Any] ?? [:]
        let next = await w.browse(["action": "click", "ref": "@e1", "snapshot_id": data["snapshot_id"] as? String ?? ""])
        return waited && json["done"] as? Bool == false && json["status"] as? String == "stale_ref" && json["dispatched"] as? Bool == false && json["untrusted"] as? Bool == true
            && data["text"] as? String == "Vom Menschen ausgefüllt" && data["snapshot_id"] as? String == "s2" && next.json["done"] as? Bool == true
            && !w.browser.actions.contains(.click(ref: "@e1", snapshotId: "s1"))
    }

    await checkAsync("MCP browse steps: a person who keeps the page ends the waiting, Stop ends it at once, and nothing happens in both") {
        let kept = World(page: page([tab])), stopped = World(patience: .seconds(30), page: page([tab]))
        for w in [kept, stopped] { _ = await w.browse(["action": "open", "url": address]); w.browser.person(.persons) }
        let after = await kept.browse(["action": "open", "url": "https://example.org/weiter"])
        let waiting = Task { await stopped.browse(["action": "click", "ref": "@e1"]).json["status"] as? String }
        try await Task.sleep(for: .milliseconds(150))
        let start = Date()
        stopped.turn.cancelWrites()
        let status = await waiting.value
        return after.json["status"] as? String == "handoff_required" && !after.isError && (after.json["tell"] as? String)?.isEmpty == false && after.json["dispatched"] as? Bool == false
            && status == "cancelled" && Date().timeIntervalSince(start) < 2 && kept.browser.actions.count == 1 && stopped.browser.actions.count == 1
    }

    await checkAsync("MCP browse steps: a page the person used while the card was open is looked at again, not acted on; the card's element is shown meanwhile") {
        let w = World(patience: .seconds(5), page: page([tab]))
        _ = await w.browse(["action": "open", "url": address])
        w.whileAsking.mutate { $0 = { w.browser.person(.persons) } }
        let r = await w.browse(["action": "click", "ref": "@e1"])
        w.whileAsking.mutate { $0 = nil }
        return r.json["status"] as? String == "stale_ref" && r.json["dispatched"] as? Bool == false && !w.browser.actions.contains { if case .click = $0 { true } else { false } }
            && w.browser.askedAbout == [.click(ref: "@e1", snapshotId: "s1"), nil]
            && !w.approvals.clicksAllowed(on: URL(string: address)!, conversation: nil, turn: w.turn.id)
    }

    // MARK: Files

    check("Browser files: the name of a file is one plain name, whatever the page sends") {
        let names: [(String?, String)] = [
            ("Rechnung 2026.pdf", "Rechnung 2026.pdf"), ("../../.zshrc", "zshrc"), ("/etc/passwd", "passwd"), ("C:\\Windows\\evil.exe", "evil.exe"),
            ("..", "Seite"), ("", "Seite"), (nil, "Seite"), (".hidden", "hidden"), ("a\u{0}b\nc.pdf", "abc.pdf"),
            ("Rechnung\u{202E}fdp.exe", "Rechnungfdp.exe"), ("Bild.pdf                    .app", "Bild.pdf.app"), ("a:b.txt", "a-b.txt"), ("Bericht.pdf. . ", "Bericht.pdf"),
            ("Rechnung.pdf\u{2800}\u{2800}\u{3164}.app", "Rechnung.pdf.app"), ("Brief\u{FFA0}\u{115F}\u{00AD}\u{E0041}.pdf", "Brief.pdf"), ("“Brief” ist sicher„.pdf", "Brief ist sicher.pdf"), ("Peter’s Brief.pdf", "Peter’s Brief.pdf"),
        ]
        let wrong = names.filter { BrowserDownloads.fileName($0.0, fallback: "Seite") != $0.1 }
        for (raw, wanted) in wrong { print("  \(raw ?? "nil") → \(BrowserDownloads.fileName(raw, fallback: "Seite")), not \(wanted)") }
        let long = BrowserDownloads.fileName(String(repeating: "ä", count: 400) + ".pdf", fallback: "x")
        return wrong.isEmpty && long.hasSuffix(".pdf") && long.utf8.count <= 190
            && ["a.dmg", "b.command", "c.PKG", "d.exe", "e.app", "f.sh", "g.webloc", "h.mailloc", "i.ftploc", "j.shortcut", "k.saver", "l.afploc"].allSatisfy(BrowserDownloads.isProgram) && !["a.pdf", "b.docx", "c.zip", "d.jpg", "e"].contains(where: BrowserDownloads.isProgram)
    }

    await checkAsync("Browser files: a saved file keeps the quarantine mark, never overwrites and never lands in a protected folder, also through a link") {
        let base = root.appendingPathComponent("browser-files-" + UUID().uuidString, isDirectory: true)
        let downloads = base.appendingPathComponent("Downloads", isDirectory: true), closed = base.appendingPathComponent("Pippa", isDirectory: true), link = base.appendingPathComponent("Link")
        for folder in [downloads, closed] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        try fm.createSymbolicLink(at: link, withDestinationURL: closed)
        let protected = ProtectedPaths(roots: [closed], open: [])
        func fresh(_ text: String) throws -> URL {
            let file = base.appendingPathComponent(UUID().uuidString)
            try Data(text.utf8).write(to: file)
            return file
        }
        let page = URL(string: "https://example.org/geheim?token=1")
        let first = try BrowserDownloads.keep(try fresh("eins"), as: "Brief.pdf", in: downloads, from: page, protected: protected)
        let second = try BrowserDownloads.keep(try fresh("zwei"), as: "Brief.pdf", in: downloads, from: page, protected: protected)
        var refused = 0
        for folder in [closed, link, closed.appendingPathComponent("tiefer")] {
            let file = try fresh("drei")
            do { _ = try BrowserDownloads.keep(file, as: "Brief.pdf", in: folder, from: page, protected: protected) }
            catch BrowserDownloads.Failure.protected { if !fm.fileExists(atPath: file.path) { refused += 1 } }
        }
        let origin = try first.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties?[kLSQuarantineAgentNameKey as String] as? String
        let text = try String(contentsOf: first, encoding: .utf8), inside = try fm.contentsOfDirectory(atPath: closed.path)
        return first.lastPathComponent == "Brief.pdf" && second.lastPathComponent == "Brief 2.pdf" && text == "eins"
            && [first, second].allSatisfy(BrowserDownloads.isMarked) && origin == "Pippa" && refused == 3 && inside.isEmpty
    }

    await checkAsync("Browser files: a file from a step reaches Pi by name and path, shows as a card, and Undo of the answer takes it back") {
        struct Saving: BrowserOperating {
            let demo: DemoBrowserOperator
            let file: BrowserFile
            func currentSnapshot() async -> BrowserSnapshot? { await demo.currentSnapshot() }
            func perform(_ action: BrowserAction) async throws -> BrowserSnapshot? {
                var page = try await demo.perform(action)
                if case .click = action { page?.files = [file] }
                return page
            }
        }
        let folder = root.appendingPathComponent("browser-undo-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("Formular.pdf")
        try Data("Formular".utf8).write(to: url)
        let journal = try Executor(baseDirectory: root.appendingPathComponent("browse-file-" + UUID().uuidString))
        let button = element("button", "Formular")
        let w = World(journal: journal, operating: Saving(demo: DemoBrowserOperator(page: page([button])), file: BrowserFile(name: "Formular.pdf", path: url.path, bytes: 8)), page: page([button]))
        _ = await w.browse(["action": "open", "url": address])
        let r = await w.browse(["action": "click", "ref": "@e1"])
        let files = r.data["files"] as? [[String: Any]] ?? []
        guard case .savedDocument(let card)? = w.notes.value.last?.card else { return false }
        let rows = try await journal.runActions(run: w.turn.id)
        return files.first?["path"] as? String == url.path && files.first?["name"] as? String == "Formular.pdf" && card.path == url.path && card.run == w.turn.id
            && rows.map(\.object.kind) == ["browser.click", "file.create"] && rows.last?.state == .done
    }
}
