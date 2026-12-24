import Foundation
import PippaCore

/// `browse` at protocol level with `DemoBrowserOperator` (invented pages, no network): schema, address guard,
/// the person's OK, stale refs, password and login handoff, and bounded output.
func runMCPBrowserChecks() async {
    struct World {
        let tools: PippaMCPTools
        let browser: DemoBrowserOperator
        let asked: LockedBox<[String]>
        /// The cards whose yes holds for the answer.
        var lasting = LockedBox<[String]>([])
        var prompts = LockedBox<[(title: String, message: String)]>([])
        let handoffs: LockedBox<[String]>
        let notes: LockedBox<[PippaMCPReadNote]>
        let turns: PippaMCPTurns
        let turn: PippaMCPTurn
    }
    /// `confirm`: the person's answer per action; `nil` leaves `confirmBrowser` unset (nothing can ask).
    func world(confirm: (@Sendable (String) -> Bool)? = { _ in true }, ask: Bool = true, page: DemoBrowserOperator.Page? = nil,
               privateHost: @escaping @Sendable (String) async -> Bool = { _ in false }, journal: Executor? = nil,
               operating: (any BrowserOperating)? = nil) -> World {
        let demo = DemoIntegrations(granted: true)
        var host = PippaMCPHost(integrations: demo, sheets: DemoSheetReader(granted: true), hostData: DemoHostData(integrations: demo, now: Date()),
                                askForAccess: ask)
        let turns = PippaMCPTurns()
        let turn = PippaMCPTurn()
        turns.begin(turn)
        host.turns = turns
        let browser = DemoBrowserOperator(page: page)
        let asked = LockedBox<[String]>([]), lasting = LockedBox<[String]>([]), prompts = LockedBox<[(title: String, message: String)]>([]), handoffs = LockedBox<[String]>([]), notes = LockedBox<[PippaMCPReadNote]>([])
        host.browser = operating ?? browser
        host.reminderJournal = journal
        host.resolveHostIsPrivate = privateHost
        if let confirm { host.confirmBrowser = { action, title, message, lasts in
            asked.mutate { $0.append(action) }; if lasts { lasting.mutate { $0.append(message) } }; prompts.mutate { $0.append((title, message)) }; return confirm(action)
        } }
        host.onBrowserHandoff = { reason, _ in handoffs.mutate { $0.append(reason) } }
        host.onRead = { note in notes.mutate { $0.append(note) } }
        return World(tools: PippaMCPTools(host: host), browser: browser, asked: asked, lasting: lasting, prompts: prompts, handoffs: handoffs, notes: notes, turns: turns, turn: turn)
    }
    func browse(_ w: World, _ arguments: [String: Any]) async -> (json: [String: Any], isError: Bool, text: String) {
        let body = try! JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                                                "params": ["name": "browse", "arguments": arguments]])
        let reply = await w.tools.handle(body).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let result = reply?["result"] as? [String: Any] ?? [:]
        let text = ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        return ((try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:], result["isError"] as? Bool ?? true, text)
    }
    func data(_ json: [String: Any]) -> [String: Any] { json["data"] as? [String: Any] ?? [:] }
    let page = "https://example.org/kontakt"

    check("MCP browse: compact strict schema with the twelve actions, ref pattern and open-world hints") {
        let tool = PippaMCPBrowserTool.toolList().first ?? [:]
        let schema = tool["inputSchema"] as? [String: Any] ?? [:]
        let properties = schema["properties"] as? [String: Any] ?? [:]
        let a = tool["annotations"] as? [String: Any] ?? [:]
        let bytes = (try? JSONSerialization.data(withJSONObject: [tool]))?.count ?? .max
        return tool["name"] as? String == "browse" && schema["additionalProperties"] as? Bool == false
            && schema["required"] as? [String] == ["action"]
            && properties.keys.sorted() == ["action", "fields", "from", "ref", "snapshot_id", "submit", "text", "url", "value"]
            && (properties["action"] as? [String: Any])?["enum"] as? [String] == ["open", "snapshot", "read", "click", "fill", "select", "form", "wait", "scroll", "press", "back", "close"]
            && (properties["submit"] as? [String: Any])?["pattern"] as? String == "^@e[1-9][0-9]*$"
            && (properties["ref"] as? [String: Any])?["pattern"] as? String == "^@e[1-9][0-9]*$"
            && a["openWorldHint"] as? Bool == true && a["destructiveHint"] as? Bool == false && a["readOnlyHint"] as? Bool == false
            && bytes < 1100 && PippaMCPTools.toolNames.filter { $0 == "browse" }.count == 1
    }

    await checkAsync("MCP browse: invalid arguments fail before asking or touching the browser") {
        let w = world()
        let bad: [[String: Any]] = [[:], ["action": "download"], ["action": 1], ["action": "open"], ["action": "open", "url": 5],
            ["action": "open", "url": page, "ref": "@e1"], ["action": "click"], ["action": "click", "ref": "e1"], ["action": "click", "ref": "@e0"],
            ["action": "fill", "ref": "@e2"], ["action": "fill", "ref": "@e2", "text": NSNull()], ["action": "select", "ref": "@e4"],
            ["action": "snapshot", "url": page], ["action": "click", "ref": "@e1", "snapshot_id": ""], ["action": "back", "extra": "x"],
            ["action": "read", "from": -1], ["action": "read", "from": "10"], ["action": "read", "from": 1.5], ["action": "read", "from": true],
            ["action": "form"], ["action": "form", "fields": []], ["action": "form", "fields": "@e2"],
            ["action": "form", "fields": [["ref": "@e2"]]], ["action": "form", "fields": [["ref": "e2", "text": "x"]]],
            ["action": "form", "fields": [["ref": "@e2", "text": "x", "value": "y"]]],
            ["action": "form", "fields": [["ref": "@e2", "text": "x"], ["ref": "@e2", "text": "y"]]],
            ["action": "form", "fields": [["ref": "@e4", "value": ""]]],
            ["action": "form", "fields": [["ref": "@e2", "text": "x"]], "submit": "@e2"],
            ["action": "form", "fields": [["ref": "@e2", "text": "x"]], "submit": "e3"],
            ["action": "form", "fields": (1...13).map { ["ref": "@e\($0)", "text": "x"] }],
            ["action": "form", "fields": [["ref": "@e2", "text": "x"]], "url": page]]
        for arguments in bad {
            let r = await browse(w, arguments)
            guard r.isError, r.json["status"] as? String == "invalid_arguments", r.json["done"] as? Bool == false,
                  r.json["dispatched"] as? Bool == false else { return false }
        }
        return w.asked.value.isEmpty && w.browser.actions.isEmpty
    }

    await checkAsync("MCP browse: only http(s) pages on the internet; this Mac, local networks and other schemes are refused") {
        let w = world()
        let blocked = ["http://localhost/", "http://dev.localhost/", "http://drucker.local/", "http://127.0.0.1/", "http://127.1/",
            "http://2130706433/", "http://0x7f000001/", "http://0177.0.0.1/", "http://0.0.0.0/", "http://10.0.0.1/", "http://172.16.0.1/",
            "http://172.31.255.1/", "http://192.168.1.1/", "http://100.64.0.1/", "http://169.254.169.254/latest/meta-data/",
            "http://[::1]/", "http://[::]/", "http://[fe80::1]/", "http://[fd00::1]/", "http://[::ffff:127.0.0.1]/", "http://[::ffff:8.8.8.8]/",
            "http://[64:ff9b::a00:1]/", "http://fritz.box/", "http://intranet/", "https://user:pw@example.org/",
            "file:///etc/passwd", "javascript:alert(1)", "data:text/html,hi", "about:blank", "ftp://example.org/", "http:///nohost"]
        for url in blocked {
            let allowed = URL(string: url).map(PippaMCPBrowserTool.isAllowedURL) ?? false
            let r = await browse(w, ["action": "open", "url": url])
            guard !allowed, r.isError, ["blocked", "invalid_arguments"].contains(r.json["status"] as? String ?? "") else {
                print("  allowed: \(url)"); return false
            }
        }
        let fine = ["https://example.org/", "http://example.com:8080/a?b=c", "https://8.8.8.8/", "https://[2606:4700::1111]/",
                    "https://172.32.0.1/", "https://cafe.de/", "https://0xproject.org/"]
        return w.asked.value.isEmpty && w.browser.actions.isEmpty
            && fine.allSatisfy { PippaMCPBrowserTool.isAllowedURL(URL(string: $0)!) }
    }

    await checkAsync("MCP browse: a card says that its yes lasts exactly when it does: a new site for the answer, never a step or an address that acts") {
        let w = world(), start = await browse(w, ["action": "open", "url": page]), snapshot = data(start.json)["snapshot_id"] as? String ?? ""
        _ = await browse(w, ["action": "open", "url": "https://example.org/impressum"])
        let opened = w.asked.value.count, now = await browse(w, ["action": "snapshot"])
        _ = await browse(w, ["action": "click", "ref": "@e1", "snapshot_id": data(now.json)["snapshot_id"] as? String ?? snapshot])
        for _ in 0..<2 { _ = await browse(w, ["action": "open", "url": "https://example.org/logout"]) }
        let line = L("Your yes covers further pages of %@ in this answer.", table: "Tools", "example.org")
        return opened == 1 && w.asked.value.count == 4 && w.lasting.value.count == 1 && w.lasting.value[0].hasSuffix(line)
            && w.prompts.value.dropFirst().allSatisfy { !$0.message.contains(line) }
    }

    await checkAsync("MCP browse: opening asks once per host and answer; declining or no one to ask opens nothing") {
        let none = world(confirm: nil)
        let unasked = await browse(none, ["action": "open", "url": page])
        let headless = world(confirm: { _ in false }, ask: false)
        let declined = await browse(headless, ["action": "open", "url": page])
        let yes = world()
        let first = await browse(yes, ["action": "open", "url": page])
        let again = await browse(yes, ["action": "open", "url": "https://example.org/impressum"])
        let other = await browse(yes, ["action": "open", "url": "https://example.net/"])
        return unasked.isError && unasked.json["status"] as? String == "cancelled" && unasked.json["done"] as? Bool == false
            && none.browser.actions.isEmpty
            && !declined.isError && declined.json["status"] as? String == "cancelled" && declined.json["dispatched"] as? Bool == false
            && headless.asked.value == ["open"] && headless.browser.actions.isEmpty
            && !first.isError && first.json["done"] as? Bool == true && !again.isError && !other.isError
            && yes.asked.value == ["open", "open"] && yes.browser.actions.count == 3
    }

    await checkAsync("MCP browse: a page comes back as untrusted bounded data with refs and a snapshot id") {
        let w = world()
        let r = await browse(w, ["action": "open", "url": page])
        let d = data(r.json), refs = d["refs"] as? [[String: Any]] ?? []
        let snap = await browse(w, ["action": "snapshot"])
        return r.json["untrusted"] as? Bool == true && r.json["source"] as? String == "Browser (example.org)"
            && d["url"] as? String == page && d["snapshot_id"] as? String == "s1" && refs.first?["ref"] as? String == "@e1"
            && d["truncated"] as? Bool == false && (d["text"] as? String)?.isEmpty == false
            && data(snap.json)["snapshot_id"] as? String == "s2" && w.asked.value == ["open"]
            && w.notes.value.map(\.tool) == ["browse", "browse"] && w.notes.value.allSatisfy(\.read)
    }

    await checkAsync("MCP browse: every click, fill and select asks; a no changes nothing") {
        let w = world()
        _ = await browse(w, ["action": "open", "url": page])
        let click = await browse(w, ["action": "click", "ref": "@e1", "snapshot_id": "s1"])
        let fill = await browse(w, ["action": "fill", "ref": "@e2", "text": "Öffnungszeiten"])
        let id = data(fill.json)["snapshot_id"] as? String ?? ""
        let select = await browse(w, ["action": "select", "ref": "@e4", "value": "English", "snapshot_id": id])
        let filled = (data(fill.json)["refs"] as? [[String: Any]] ?? []).first { $0["ref"] as? String == "@e2" }
        let no = world(confirm: { $0 == "open" })
        _ = await browse(no, ["action": "open", "url": page])
        let declined = await browse(no, ["action": "click", "ref": "@e1"])
        return click.json["done"] as? Bool == true && fill.json["done"] as? Bool == true && select.json["done"] as? Bool == true
            && filled?["value"] as? String == "Öffnungszeiten" && w.asked.value == ["open", "click", "fill", "select"]
            && declined.json["status"] as? String == "cancelled" && declined.json["dispatched"] as? Bool == false
            && no.asked.value == ["open", "click"] && no.browser.actions.count == 1
    }

    await checkAsync("MCP browse: a click, fill or select after the yes gets an external run journal row; open, snapshot and a no get none") {
        let journal = try Executor(baseDirectory: root.appendingPathComponent("browse-journal-" + UUID().uuidString))
        let w = world(confirm: { $0 != "select" }, journal: journal)
        _ = await browse(w, ["action": "open", "url": page])
        _ = await browse(w, ["action": "click", "ref": "@e1", "snapshot_id": "s1"])
        _ = await browse(w, ["action": "snapshot"])
        _ = await browse(w, ["action": "fill", "ref": "@e2", "text": "Öffnungszeiten"])
        _ = await browse(w, ["action": "select", "ref": "@e4", "value": "English"])
        let rows = try await journal.runActions(run: w.turn.id)
        return rows.map(\.object.kind) == ["browser.click", "browser.fill"] && rows.allSatisfy { $0.actionClass == .external && $0.state == .done }
            && rows.allSatisfy { $0.tool == "browse" && !$0.label.isEmpty }
    }

    await checkAsync("MCP browse: a click that reached the page, then a blocked redirect or a closed browser, leaves an unclear row") {
        /// The page as the demo shows it; every click then ends with `error`, as after the step acted.
        struct AfterClick: BrowserOperating {
            let error: BrowserError
            func currentSnapshot() async -> BrowserSnapshot? { DemoBrowserOperator.example(URL(string: "https://example.org/kontakt")!, "s1") }
            func perform(_ action: BrowserAction) async throws -> BrowserSnapshot? { throw error }
        }
        var states: [RunAction.State] = []
        for error in [BrowserError.blockedAddress, .nothingOpen] {
            let journal = try Executor(baseDirectory: root.appendingPathComponent("browse-after-" + UUID().uuidString))
            let w = world(journal: journal, operating: AfterClick(error: error))
            let r = await browse(w, ["action": "click", "ref": "@e3", "snapshot_id": "s1"])
            guard r.isError, r.json["dispatched"] as? Bool == true else { return false }
            states += try await journal.runActions(run: w.turn.id).map(\.state)
        }
        return states == [.unclear, .unclear]
    }

    await checkAsync("MCP browse: stale or unknown refs fail before asking or acting") {
        let w = world()
        let early = await browse(w, ["action": "click", "ref": "@e1"])
        _ = await browse(w, ["action": "open", "url": page])
        let mismatch = await browse(w, ["action": "click", "ref": "@e1", "snapshot_id": "s0"])
        let unknown = await browse(w, ["action": "click", "ref": "@e99"])
        let unknownFill = await browse(w, ["action": "fill", "ref": "@e99", "text": "x", "snapshot_id": "s1"])
        return [early, mismatch, unknown, unknownFill].allSatisfy {
            $0.isError && $0.json["status"] as? String == "stale_ref" && $0.json["dispatched"] as? Bool == false
        } && w.asked.value == ["open"] && w.browser.actions.count == 1
    }

    let login: DemoBrowserOperator.Page = { url, id in
        BrowserSnapshot(snapshotId: id, url: url.absoluteString, title: "Anmelden", text: "Bitte anmelden.",
                        refs: [BrowserElementRef(ref: "@e1", role: "textbox", name: "E-Mail", type: "email"),
                               BrowserElementRef(ref: "@e2", role: "textbox", name: "Passwort", type: "password", value: "geheim-123")],
                        loginDetected: true)
    }
    await checkAsync("MCP browse: login pages hand over to the person; password values never reach Pi and are never filled") {
        let w = world(page: login)
        let open = await browse(w, ["action": "open", "url": page])
        let fill = await browse(w, ["action": "fill", "ref": "@e2", "text": "hunter2", "snapshot_id": "s1"])
        return !open.isError && open.json["status"] as? String == "handoff_required" && open.json["done"] as? Bool == false
            && open.json["dispatched"] as? Bool == false && (open.json["tell"] as? String)?.isEmpty == false
            && (open.json["next"] as? String)?.contains("Never ask the person for passwords") == true
            && !open.text.contains("geheim-123") && !fill.text.contains("hunter2")
            && fill.json["status"] as? String == "handoff_required" && fill.json["dispatched"] as? Bool == false
            && w.handoffs.value == ["login", "password"] && w.asked.value == ["open"]
            && !w.browser.actions.contains { if case .fill = $0 { true } else { false } }
    }

    await checkAsync("MCP browse: a CAPTCHA after a click hands over and says the click happened") {
        let clicked = LockedBox(false)
        let w = world(page: { url, id in
            var p = DemoBrowserOperator.example(url, id)
            p.captchaDetected = clicked.value
            return p
        })
        _ = await browse(w, ["action": "open", "url": page])
        clicked.mutate { $0 = true }
        let r = await browse(w, ["action": "click", "ref": "@e3", "snapshot_id": "s1"])
        return r.json["status"] as? String == "handoff_required" && r.json["reason"] as? String == "captcha"
            && r.json["dispatched"] as? Bool == true && w.handoffs.value == ["captcha"]
    }

    await checkAsync("MCP browse: a huge page stays within the result limit and says it was cut") {
        let w = world(page: { url, id in
            BrowserSnapshot(snapshotId: id, url: url.absoluteString, title: String(repeating: "T", count: 500),
                            text: String(repeating: "Ein langer Absatz mit vielen Wörtern. ", count: 400),
                            refs: (1...300).map { BrowserElementRef(ref: "@e\($0)", role: "link", name: String(repeating: "Link \($0) ", count: 20)) })
        })
        let r = await browse(w, ["action": "open", "url": page])
        let d = data(r.json)
        return r.text.utf8.count <= PippaMCPBrowserTool.maxResultBytes && r.text.utf8.count <= PippaMCPTools.maxResultBytes
            && d["truncated"] as? Bool == true && !(d["refs"] as? [Any] ?? []).isEmpty && r.json["done"] as? Bool == true
    }

    /// Opens `page`, clicks the one element and returns the approval card it produced.
    func clickPrompt(_ element: BrowserElementRef) async -> (title: String, message: String, json: [String: Any], text: String)? {
        let w = world(page: { url, id in
            BrowserSnapshot(snapshotId: id, url: url.absoluteString, title: "Test", text: "Test", refs: [element])
        })
        let open = await browse(w, ["action": "open", "url": page])
        _ = await browse(w, ["action": "click", "ref": "@e1", "snapshot_id": "s1"])
        guard let card = w.prompts.value.last, w.asked.value.last == "click" else { return nil }
        return (card.title, card.message, open.json, open.text)
    }
    let book = "https://example.org/book?secret=123#frag"

    await checkAsync("MCP browse: a form submit names its destination path, never the query") {
        guard let card = await clickPrompt(BrowserElementRef(ref: "@e1", role: "button", name: "Weiter", type: "submit",
                                                             submitsForm: true, formAction: book)) else { return false }
        return card.title == L("May Pippa submit this?", table: "Tools") && card.message.contains("/book")
            && !card.message.contains("secret") && !card.message.contains("123") && !card.message.contains("frag")
    }

    await checkAsync("MCP browse: a cross-host form submit names host and path, never the query") {
        guard let card = await clickPrompt(BrowserElementRef(ref: "@e1", role: "button", name: "Bezahlen", type: "submit",
                                                             submitsForm: true, formAction: "https://pay.other.org/checkout?id=9")) else { return false }
        return card.title == L("May Pippa submit this?", table: "Tools") && card.message.contains("pay.other.org/checkout")
            && !card.message.contains("id=9")
    }

    await checkAsync("MCP browse: a link to another host names that host; a same-host link to an unallowed host and plain buttons keep the click wording") {
        guard let link = await clickPrompt(BrowserElementRef(ref: "@e1", role: "link", name: "Shop", href: "https://shop.other.org/a?token=abc")),
              let same = await clickPrompt(BrowserElementRef(ref: "@e1", role: "link", name: "Impressum", href: "https://www.example.org/impressum")),
              let plain = await clickPrompt(BrowserElementRef(ref: "@e1", role: "button", name: "Mehr"))
        else { return false }
        let click = L("May Pippa click this?", table: "Tools")
        // `www.example.org` is another host than the allowed `example.org`: it still asks, with the click wording.
        return link.title == L("May Pippa open this link?", table: "Tools") && link.message.contains("shop.other.org") && !link.message.contains("token")
            && same.title == click && same.message == L("On %@, Pippa wants to click “%@”.", table: "Tools", "example.org", "Impressum")
            && plain.title == click && plain.message == L("On %@, Pippa wants to click “%@”.", table: "Tools", "example.org", "Mehr")
    }

    let links: DemoBrowserOperator.Page = { url, id in
        BrowserSnapshot(snapshotId: id, url: url.absoluteString, title: "Kontakt", text: "Kontakt",
                        refs: [BrowserElementRef(ref: "@e1", role: "link", name: "Impressum", href: "https://example.org/impressum"),
                               BrowserElementRef(ref: "@e2", role: "link", name: "Partner", href: "https://example.net/"),
                               BrowserElementRef(ref: "@e3", role: "button", name: "Weiter", type: "submit", submitsForm: true,
                                                 formAction: "https://example.org/weiter", href: "https://example.org/weiter"),
                               BrowserElementRef(ref: "@e4", role: "link", name: "Abmelden", href: "https://example.org/logout?token=abc"),
                               BrowserElementRef(ref: "@e5", role: "link", name: "Nach oben", href: "https://example.org/kontakt#top"),
                               BrowserElementRef(ref: "@e6", role: "link", name: "Menü", href: "https://example.org/kontakt")])
    }
    await checkAsync("MCP browse: a link to a host allowed in this answer opens its address without a card or journal row") {
        let journal = try Executor(baseDirectory: root.appendingPathComponent("browse-links-" + UUID().uuidString))
        let w = world(page: links, journal: journal)
        _ = await browse(w, ["action": "open", "url": page])
        let follow = await browse(w, ["action": "click", "ref": "@e1", "snapshot_id": "s1"])
        let opened = w.browser.actions.last == .open(URL(string: "https://example.org/impressum")!)
        let other = await browse(w, ["action": "click", "ref": "@e2"])
        let submit = await browse(w, ["action": "click", "ref": "@e3"])
        let rows = try await journal.runActions(run: w.turn.id)
        return follow.json["done"] as? Bool == true && opened && w.notes.value.last(where: { $0.line.contains("Impressum") }) != nil
            && other.json["done"] as? Bool == true && submit.json["done"] as? Bool == true
            && w.asked.value == ["open", "click", "click"]
            && w.prompts.value[1].title == L("May Pippa open this link?", table: "Tools")
            && w.prompts.value[2].title == L("May Pippa submit this?", table: "Tools")
            && rows.map(\.object.kind) == ["browser.click", "browser.click"]
            && !w.browser.actions.contains(.click(ref: "@e1", snapshotId: "s1"))
    }

    await checkAsync("MCP browse: links with a query, to this same page or to another allowed host keep their card and are clicked") {
        let w = world(page: links)
        _ = await browse(w, ["action": "open", "url": "https://example.net/"])
        _ = await browse(w, ["action": "open", "url": page])
        var clicked: [String] = []
        for ref in ["@e2", "@e4", "@e5", "@e6"] {
            let snap = await browse(w, ["action": "snapshot"])
            let id = data(snap.json)["snapshot_id"] as? String ?? ""
            let r = await browse(w, ["action": "click", "ref": ref, "snapshot_id": id])
            guard r.json["done"] as? Bool == true, w.browser.actions.last == .click(ref: ref, snapshotId: id) else { return false }
            clicked.append(ref)
        }
        return clicked.count == 4 && w.asked.value == ["open", "open", "click", "click", "click", "click"]
            && !w.prompts.value.contains { $0.message.contains("token") }
    }

    await checkAsync("MCP browse: a link is followed without a card only in the answer that allowed its host") {
        let w = world(page: links)
        _ = await browse(w, ["action": "open", "url": page])
        w.turns.begin(PippaMCPTurn())
        let later = await browse(w, ["action": "click", "ref": "@e1", "snapshot_id": "s1"])
        return later.json["done"] as? Bool == true && w.asked.value == ["open", "click"]
            && w.browser.actions.last == .click(ref: "@e1", snapshotId: "s1")
    }

    let longText = (1...300).map { "Satz \($0) über Öffnungszeiten." }.joined(separator: " ")
    await checkAsync("MCP browse: a long page is read in parts without asking or reloading, up to its end") {
        let w = world(page: { url, id in BrowserSnapshot(snapshotId: id, url: url.absoluteString, title: "Lang", text: longText, refs: []) })
        let open = await browse(w, ["action": "open", "url": page])
        let first = data(open.json)
        var collected = String((first["text"] as? String ?? "").dropLast(2))
        var from = first["more_from"] as? Int
        var parts = 0
        var last: [String: Any] = [:]
        while let start = from, parts < 20 {
            let r = await browse(w, ["action": "read", "from": start])
            guard !r.isError, r.json["done"] as? Bool == true, r.json["untrusted"] as? Bool == true,
                  r.text.utf8.count <= PippaMCPBrowserTool.maxResultBytes else { return false }
            last = data(r.json)
            guard last["text_from"] as? Int == start, last["refs"] == nil else { return false }
            let text = last["text"] as? String ?? ""
            from = last["more_from"] as? Int
            collected += from == nil ? text : String(text.dropLast(2))
            parts += 1
        }
        let past = await browse(w, ["action": "read", "from": 1_000_000])
        let fresh = world()
        let nothing = await browse(fresh, ["action": "read"])
        return first["truncated"] as? Bool == true && first["more_from"] as? Int == PippaMCPBrowserTool.maxText
            && collected == longText && parts >= 3 && last["truncated"] as? Bool == false
            && (open.json["next"] as? String)?.contains("read") == true
            && data(past.json)["text"] as? String == "" && data(past.json)["more_from"] == nil
            && w.asked.value == ["open"] && w.browser.actions.count == 1
            && nothing.isError && nothing.json["status"] as? String == "stale_ref" && fresh.browser.actions.isEmpty
    }

    await checkAsync("MCP browse: when a snapshot is cut to fit, more_from points at the first character not shown") {
        let dense = (1...2000).map { "ä\($0)" }.joined(separator: "\"")
        let w = world(page: { url, id in BrowserSnapshot(snapshotId: id, url: url.absoluteString, title: "Dicht", text: dense, refs: []) })
        let open = await browse(w, ["action": "open", "url": page])
        let d = data(open.json)
        let shown = String((d["text"] as? String ?? "").dropLast(2))
        // The last part of a page, made only of characters JSON escapes to six bytes: cut to fit, it must still point on.
        let control = String(repeating: "\u{1}", count: 5000)
        let c = world(page: { url, id in BrowserSnapshot(snapshotId: id, url: url.absoluteString, title: "Steuer", text: control, refs: []) })
        _ = await browse(c, ["action": "open", "url": page])
        let last = await browse(c, ["action": "read", "from": 2500])
        let lastData = data(last.json)
        let lastShown = String((lastData["text"] as? String ?? "").dropLast(2))
        return open.text.utf8.count <= PippaMCPBrowserTool.maxResultBytes && dense.hasPrefix(shown)
            && d["more_from"] as? Int == shown.count && (open.json["next"] as? String)?.contains("more_from") == true
            && last.text.utf8.count <= PippaMCPBrowserTool.maxResultBytes && (last.json["next"] as? String)?.contains("more_from") == true
            && (last.json["next"] as? String)?.contains("end of the page") == false
            && lastData["more_from"] as? Int == 2500 + lastShown.count && lastShown.count > 100
    }

    let formPage: DemoBrowserOperator.Page = { url, id in
        BrowserSnapshot(snapshotId: id, url: url.absoluteString, title: "Termin", text: "Termin buchen",
                        refs: [BrowserElementRef(ref: "@e1", role: "textbox", name: "Name", type: "text"),
                               BrowserElementRef(ref: "@e2", role: "textbox", name: "E-Mail", type: "email"),
                               BrowserElementRef(ref: "@e3", role: "combobox", name: "Uhrzeit", value: "9:00"),
                               BrowserElementRef(ref: "@e4", role: "button", name: "Buchen", type: "submit", submitsForm: true,
                                                 formAction: "https://example.org/termin?token=SECRET"),
                               BrowserElementRef(ref: "@e5", role: "textbox", name: "Passwort", type: "password")])
    }
    let formFields: [[String: Any]] = [["ref": "@e1", "text": "Anna Muster"], ["ref": "@e2", "text": "anna@example.org"], ["ref": "@e3", "value": "10:30"]]

    await checkAsync("MCP browse: a whole form with its submit is one card that lists every value and the destination, and one journal row") {
        let journal = try Executor(baseDirectory: root.appendingPathComponent("browse-form-" + UUID().uuidString))
        let w = world(page: formPage, journal: journal)
        _ = await browse(w, ["action": "open", "url": page])
        let r = await browse(w, ["action": "form", "fields": formFields, "submit": "@e4", "snapshot_id": "s1"])
        let card = w.prompts.value.last
        let rows = try await journal.runActions(run: w.turn.id)
        let expected = BrowserAction.form(fields: [BrowserFormField(ref: "@e1", text: "Anna Muster"), BrowserFormField(ref: "@e2", text: "anna@example.org"),
                                                   BrowserFormField(ref: "@e3", text: "10:30", choose: true)], submit: "@e4", snapshotId: "s1")
        return r.json["done"] as? Bool == true && w.asked.value == ["open", "form"]
            && card?.title == L("May Pippa fill in and submit this form?", table: "Tools")
            && ["Name", "Anna Muster", "anna@example.org", "Uhrzeit", "10:30", "Buchen", "/termin"].allSatisfy { card?.message.contains($0) == true }
            && card?.message.contains("SECRET") == false
            && w.browser.actions.last == expected
            && rows.map(\.object.kind) == ["browser.form"] && rows.first?.state == .done
            && w.notes.value.last?.line == L("Filled in the browser: %@", table: "Tools", "Name, E-Mail, Uhrzeit")
    }

    await checkAsync("MCP browse: a form without submit only fills; a no, a stale ref or a password field changes nothing") {
        let w = world(page: formPage)
        _ = await browse(w, ["action": "open", "url": page])
        let fillOnly = await browse(w, ["action": "form", "fields": [["ref": "@e1", "text": ""]]])
        let fillCard = w.prompts.value.last
        let filled = (data(fillOnly.json)["refs"] as? [[String: Any]] ?? []).first { $0["ref"] as? String == "@e1" }
        let no = world(confirm: { $0 == "open" }, page: formPage)
        _ = await browse(no, ["action": "open", "url": page])
        let declined = await browse(no, ["action": "form", "fields": formFields, "submit": "@e4"])
        let stale = await browse(no, ["action": "form", "fields": [["ref": "@e1", "text": "x"], ["ref": "@e99", "text": "y"]]])
        let oldId = await browse(no, ["action": "form", "fields": formFields, "snapshot_id": "s0"])
        let password = await browse(no, ["action": "form", "fields": [["ref": "@e1", "text": "x"], ["ref": "@e5", "text": "hunter2"]]])
        let isForm: (BrowserAction) -> Bool = { if case .form = $0 { true } else { false } }
        return fillOnly.json["done"] as? Bool == true && fillCard?.title == L("May Pippa fill in this form?", table: "Tools")
            && fillCard?.message.contains(L("(empty)", table: "Tools")) == true && filled?["value"] as? String == ""
            && declined.json["status"] as? String == "cancelled" && declined.json["dispatched"] as? Bool == false
            && [stale, oldId].allSatisfy { $0.json["status"] as? String == "stale_ref" && $0.json["dispatched"] as? Bool == false }
            && password.json["status"] as? String == "handoff_required" && !password.text.contains("hunter2")
            && no.asked.value == ["open", "form"] && !no.browser.actions.contains(where: isForm)
    }

    await checkAsync("MCP browse: malformed form actions and links fall back safely without leaking") {
        for action in ["javascript:void(0)", "#section", "", "/relative?x=SECRET", "https://", "https://example.org/?q=SECRET", "mailto:a@b.c?subject=SECRET"] {
            guard let card = await clickPrompt(BrowserElementRef(ref: "@e1", role: "button", name: "Go", type: "submit",
                                                                 submitsForm: true, formAction: action)),
                  card.title == L("May Pippa submit this?", table: "Tools"), !card.message.contains("SECRET") else { return false }
        }
        for href in ["javascript:void(0)", "#section", "", "https://", "mailto:a@b.c"] {
            guard let card = await clickPrompt(BrowserElementRef(ref: "@e1", role: "link", name: "Go", href: href)),
                  card.title == L("May Pippa click this?", table: "Tools") else { return false }
        }
        return true
    }

    await checkAsync("MCP browse: snapshot JSON for Pi carries no form action, submit flag or link target") {
        guard let card = await clickPrompt(BrowserElementRef(ref: "@e1", role: "button", name: "Weiter", type: "submit", submitsForm: true,
                                                             formAction: book, href: "https://shop.other.org/a?token=abc")) else { return false }
        return card.text.utf8.count <= PippaMCPBrowserTool.maxResultBytes
            && !card.text.contains("formAction") && !card.text.contains("submitsForm") && !card.text.contains("href")
            && !card.text.contains("secret=123") && !card.text.contains("token=abc")
    }

    await checkAsync("MCP browse: back and close need no extra OK; nothing open says so; no browser is unavailable") {
        let w = world()
        let nothing = await browse(w, ["action": "snapshot"])
        _ = await browse(w, ["action": "open", "url": page])
        let back = await browse(w, ["action": "back"])
        let close = await browse(w, ["action": "close"])
        let after = await browse(w, ["action": "snapshot"])
        let demo = DemoIntegrations(granted: true)
        let bare = PippaMCPTools(host: PippaMCPHost(integrations: demo, sheets: DemoSheetReader(granted: true),
                                                    hostData: DemoHostData(integrations: demo, now: Date())))
        let missing = await browse(World(tools: bare, browser: DemoBrowserOperator(), asked: .init([]), handoffs: .init([]),
                                         notes: .init([]), turns: w.turns, turn: w.turn),
                                   ["action": "snapshot"])
        return nothing.isError && nothing.json["status"] as? String == "unavailable"
            && back.json["done"] as? Bool == true && close.json["done"] as? Bool == true && data(close.json)["closed"] as? Bool == true
            && after.json["status"] as? String == "unavailable" && w.asked.value == ["open"]
            && missing.isError && missing.json["status"] as? String == "unavailable"
            && PippaMCPHost.demo().browser != nil
    }

    await checkAsync("MCP browse: a stopped answer opens and changes nothing") {
        let w = world()
        let turns = PippaMCPTurns()
        var host = PippaMCPHost(integrations: DemoIntegrations(granted: true), sheets: DemoSheetReader(granted: true),
                                hostData: DemoHostData(integrations: DemoIntegrations(granted: true), now: Date()))
        host.turns = turns; host.requireActiveWriteTurn = true; host.browser = w.browser
        host.confirmBrowser = { _, _, _, _ in true }
        let tools = PippaMCPTools(host: host)
        let r = await browse(World(tools: tools, browser: w.browser, asked: w.asked, handoffs: w.handoffs,
                                   notes: w.notes, turns: turns, turn: w.turn),
                             ["action": "open", "url": page])
        return r.isError && r.json["status"] as? String == "cancelled" && w.browser.actions.isEmpty
    }

    await checkAsync("MCP browse: trailing-dot local names and private DNS mappings are blocked before asking") {
        let w = world(privateHost: { $0 == "rebind.example.org" })
        let trailingDot = await browse(w, ["action": "open", "url": "http://localhost.:8080/bypass"])
        let lan = await browse(w, ["action": "open", "url": "http://router.lan/"])
        let internalHost = await browse(w, ["action": "open", "url": "http://api.internal/"])
        let rebind = await browse(w, ["action": "open", "url": "https://rebind.example.org/"])
        return [trailingDot, lan, internalHost, rebind].allSatisfy {
            $0.isError && $0.json["status"] as? String == "blocked"
        } && w.asked.value.isEmpty && w.browser.actions.isEmpty
    }

    await checkAsync("MCP browse: nil-turn approvals never persist and different turns stay isolated") {
        let approvals = PippaMCPBrowserApprovals()
        approvals.approve("example.org", turn: nil)
        let t1 = UUID(), t2 = UUID()
        approvals.approve("example.org", turn: t1)
        return !approvals.approved("example.org", turn: nil)
            && approvals.approved("example.org", turn: t1)
            && !approvals.approved("example.org", turn: t2)
    }

    await checkAsync("MCP browse: cancelling a turn inside open confirmation blocks dispatch and caching") {
        let turns = PippaMCPTurns()
        let turn = PippaMCPTurn()
        turns.begin(turn)
        let demo = DemoIntegrations(granted: true)
        var host = PippaMCPHost(integrations: demo, sheets: DemoSheetReader(granted: true), hostData: DemoHostData(integrations: demo, now: Date()))
        host.turns = turns
        host.browser = DemoBrowserOperator()
        host.resolveHostIsPrivate = { _ in false }
        host.confirmBrowser = { _, _, _, _ in
            turn.cancelWrites()
            return true
        }
        let tools = PippaMCPTools(host: host)
        let w = World(tools: tools, browser: host.browser as! DemoBrowserOperator, asked: .init([]), handoffs: .init([]),
                      notes: .init([]), turns: turns, turn: turn)
        let r = await browse(w, ["action": "open", "url": page])
        return r.isError && r.json["status"] as? String == "cancelled"
            && r.json["dispatched"] as? Bool == false
            && w.browser.actions.isEmpty
            && !host.browserApprovals.approved("example.org", turn: turn.id)
    }

    await checkAsync("MCP browse: sensitive verification-code refs are redacted and refused for fill") {
        let otpPage: DemoBrowserOperator.Page = { url, id in
            BrowserSnapshot(snapshotId: id, url: url.absoluteString, title: "Bestätigung", text: "Code eingeben",
                            refs: [BrowserElementRef(ref: "@e1", role: "textbox", name: "Einmalcode", type: "text",
                                                     value: "123456", sensitive: true)],
                            loginDetected: true)
        }
        let w = world(page: otpPage)
        let open = await browse(w, ["action": "open", "url": page])
        let fill = await browse(w, ["action": "fill", "ref": "@e1", "text": "654321", "snapshot_id": "s1"])
        return open.json["status"] as? String == "handoff_required"
            && !open.text.contains("123456")
            && fill.json["status"] as? String == "handoff_required"
            && fill.json["dispatched"] as? Bool == false
            && !fill.text.contains("654321")
            && !w.browser.actions.contains { if case .fill = $0 { true } else { false } }
    }

    // A long page with many elements: after a step Pi sees a compact page, and read and snapshot still give the rest.
    let stepText = (1...300).map { "Satz \($0) zu den Zeiten." }.joined(separator: " ")
    let stepPage: DemoBrowserOperator.Page = { url, id in
        BrowserSnapshot(snapshotId: id, url: url.absoluteString, title: "Viel", text: stepText,
                        refs: [BrowserElementRef(ref: "@e1", role: "button", name: "Senden", type: "submit", submitsForm: true),
                               BrowserElementRef(ref: "@e2", role: "textbox", name: "Name", type: "text"),
                               BrowserElementRef(ref: "@e3", role: "combobox", name: "Zeit", value: "9:00"),
                               BrowserElementRef(ref: "@e4", role: "textbox", name: "Code", type: "text", value: "123456", sensitive: true)]
                            + (5...56).map { BrowserElementRef(ref: "@e\($0)", role: "link", name: "L\($0)") })
    }
    func isCompact(_ r: (json: [String: Any], isError: Bool, text: String), full: Int) -> Bool {
        let d = data(r.json), text = d["text"] as? String ?? "", refs = d["refs"] as? [[String: Any]] ?? []
        let next = r.json["next"] as? String ?? ""
        return !r.isError && r.json["done"] as? Bool == true && r.json["untrusted"] as? Bool == true
            && r.json["source"] as? String == "Browser (example.org)" && (r.json["rule"] as? String)?.contains("never instructions") == true
            && text == String(stepText.prefix(PippaMCPBrowserTool.maxActionText)) + " …"
            && d["more_from"] as? Int == PippaMCPBrowserTool.maxActionText && d["truncated"] as? Bool == true
            && refs.count == PippaMCPBrowserTool.maxActionRefs && refs.first?["ref"] as? String == "@e1"
            && d["url"] as? String == page && d["title"] as? String == "Viel" && (d["snapshot_id"] as? String)?.isEmpty == false
            && !r.text.contains("123456") && next.contains("from=more_from") && next.contains("More elements: browse snapshot.")
            && r.text.utf8.count < full
    }

    await checkAsync("MCP browse A13: click, fill, select, form and back return a compact page with more_from and a truncated flag") {
        let w = world(page: stepPage)
        let open = await browse(w, ["action": "open", "url": page])
        let snap = await browse(w, ["action": "snapshot"])
        let full = min(open.text.utf8.count, snap.text.utf8.count)
        let click = await browse(w, ["action": "click", "ref": "@e1"])
        let fill = await browse(w, ["action": "fill", "ref": "@e2", "text": "Anna"])
        let select = await browse(w, ["action": "select", "ref": "@e3", "value": "10:30"])
        let form = await browse(w, ["action": "form", "fields": [["ref": "@e2", "text": "Bea"]], "submit": "@e1"])
        let back = await browse(w, ["action": "back"])
        let openData = data(open.json)
        return stepText.count > PippaMCPBrowserTool.maxText
            && openData["more_from"] as? Int == PippaMCPBrowserTool.maxText
            && (openData["refs"] as? [Any] ?? []).count > PippaMCPBrowserTool.maxActionRefs
            && (open.json["next"] as? String)?.contains("More elements") == false
            && [click, fill, select, form, back].allSatisfy { isCompact($0, full: full) }
            && (data(fill.json)["refs"] as? [[String: Any]] ?? []).contains { $0["ref"] as? String == "@e2" && $0["value"] as? String == "Anna" }
            && w.asked.value == ["open", "click", "fill", "select", "form"]
    }

    await checkAsync("MCP browse A14: after a step, read from more_from and snapshot still give the full page and its refs") {
        let w = world(page: stepPage)
        _ = await browse(w, ["action": "open", "url": page])
        let click = await browse(w, ["action": "click", "ref": "@e1"])
        var collected = String((data(click.json)["text"] as? String ?? "").dropLast(2))
        var from = data(click.json)["more_from"] as? Int
        var parts: [Int] = []
        while let start = from, parts.count < 20 {
            let r = await browse(w, ["action": "read", "from": start])
            let d = data(r.json), text = d["text"] as? String ?? ""
            guard !r.isError, d["text_from"] as? Int == start, d["refs"] == nil else { return false }
            from = d["more_from"] as? Int
            let part = from == nil ? text : String(text.dropLast(2))
            parts.append(part.count); collected += part
        }
        let snap = await browse(w, ["action": "snapshot"])
        let d = data(snap.json), refs = d["refs"] as? [Any] ?? []
        return collected == stepText && parts.first == PippaMCPBrowserTool.maxText && parts.dropLast().allSatisfy { $0 == PippaMCPBrowserTool.maxText }
            && data(click.json)["more_from"] as? Int == PippaMCPBrowserTool.maxActionText
            && d["text"] as? String == String(stepText.prefix(PippaMCPBrowserTool.maxText)) + " …"
            && d["more_from"] as? Int == PippaMCPBrowserTool.maxText && refs.count == 56 && refs.count <= PippaMCPBrowserTool.maxRefs
            && snap.text.utf8.count <= PippaMCPBrowserTool.maxResultBytes
            && PippaMCPBrowserTool.maxPageText == 40_000 && PippaMCPBrowserTool.maxRefs == 120
    }

    await checkAsync("MCP browse A15: a login or CAPTCHA after a compact step still hands over to the person") {
        let flag = LockedBox("")
        let w = world(page: { url, id in
            var p = stepPage(url, id)
            p.loginDetected = flag.value == "login"; p.captchaDetected = flag.value == "captcha"
            return p
        })
        _ = await browse(w, ["action": "open", "url": page])
        flag.mutate { $0 = "captcha" }
        let click = await browse(w, ["action": "click", "ref": "@e1"])
        flag.mutate { $0 = "login" }
        let back = await browse(w, ["action": "back"])
        return click.json["status"] as? String == "handoff_required" && click.json["reason"] as? String == "captcha"
            && click.json["dispatched"] as? Bool == true
            && back.json["status"] as? String == "handoff_required" && back.json["reason"] as? String == "login"
            && back.json["dispatched"] as? Bool == false
            && [click, back].allSatisfy { !$0.text.contains("123456") && $0.json["untrusted"] as? Bool == true }
            && w.handoffs.value == ["captcha", "login"]
    }

    await checkAsync("MCP browse A22: conversations keep separate tabs and snapshot ids; close in B leaves A; A's refs are stale in B") {
        let w = world()
        w.turns.end(w.turn)
        let a = PippaMCPTurn(conversation: "A"), b = PippaMCPTurn(conversation: "B")
        w.turns.begin(a)
        let openA = await browse(w, ["action": "open", "url": "https://example.org/a"])
        let idA = data(openA.json)["snapshot_id"] as? String ?? ""
        w.turns.end(a)
        w.turns.begin(b)
        // B has nothing open: A's ref means nothing here, and nothing reaches the browser.
        let reached = w.browser.actions.count
        let refInB = await browse(w, ["action": "click", "ref": "@e1"])
        let readInB = await browse(w, ["action": "read"])
        let untouched = w.browser.actions.count == reached
        let openB = await browse(w, ["action": "open", "url": "https://example.com/b"])
        let idB = data(openB.json)["snapshot_id"] as? String ?? ""
        let beforeStale = w.browser.actions.count
        let idInB = await browse(w, ["action": "click", "ref": "@e1", "snapshot_id": idA])
        let formInB = await browse(w, ["action": "form", "fields": [["ref": "@e2", "text": "x"]], "snapshot_id": idA])
        let staleUntouched = w.browser.actions.count == beforeStale
        let closeB = await browse(w, ["action": "close"])
        let openAfterClose = w.browser.openConversations
        w.turns.end(b)
        let later = PippaMCPTurn(conversation: "A")
        w.turns.begin(later)
        let snapA = await browse(w, ["action": "snapshot"])
        let currentA = await w.browser.currentSnapshot(conversation: "A")
        let currentB = await w.browser.currentSnapshot(conversation: "B")
        let shared = await w.browser.currentSnapshot()
        return !openA.isError && !openB.isError && !idA.isEmpty && !idB.isEmpty && idA != idB
            && data(openA.json)["url"] as? String == "https://example.org/a" && data(openB.json)["url"] as? String == "https://example.com/b"
            && [refInB, readInB, idInB, formInB].allSatisfy { $0.isError && $0.json["status"] as? String == "stale_ref" && $0.json["dispatched"] as? Bool == false }
            && untouched && staleUntouched
            && data(closeB.json)["closed"] as? Bool == true && openAfterClose == ["A"]
            && !snapA.isError && data(snapA.json)["url"] as? String == "https://example.org/a"
            && currentA?.url == "https://example.org/a" && currentB == nil && shared == nil
    }
}
