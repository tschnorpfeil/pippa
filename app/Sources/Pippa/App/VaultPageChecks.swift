import AppKit
import PippaCore
import WebKit

/// Filling in from the Vault on real pages: what a page does with the field between the card and the filling, and what
/// the AI reads afterwards. Made-up numbers in memory, nobody is asked for Touch ID (`NothingToUnlock`).
extension BrowserChecks {
    nonisolated private static let iban = "DE89370400440532013000"
    nonisolated private static let ibanInGroups = "DE89 3704 0044 0532 0130 00"
    nonisolated private static let form = "<form action=/pay method=post><p><label for=iban>IBAN</label> <input id=iban name=iban type=text style='width:300px;height:30px'></p><p><button>Weiter</button></p></form>"

    nonisolated private static func answer(_ request: BrowserLab.Request) -> BrowserLab.Reply {
        switch request.path {
        // Shows what was typed, in groups, in the page and in its title.
        case "/echo": return .html(form + "<p id=echo></p><script>iban.oninput = () => { echo.textContent = 'Konto ' + iban.value.match(/.{1,4}/g).join(' ') + ' passt'; document.title = iban.value }</script>")
        case "/shadow": return .html("<h1>Konto</h1><div id=host></div><script>host.attachShadow({ mode: 'open' }).innerHTML = \"<label>IBAN <input id=iban style='width:300px;height:30px'></label>\"</script>")
        case "/far": return .html("<h1>Konto</h1><div style='height:3000px'></div>" + form)
        case "/nice": return .html("""
            <style>.box { position: relative; width: 300px; background: #eee } .box input { width: 100%; height: 48px; background: transparent; border: 0 } .box label { position: absolute; left: 12px; top: 14px; background: #eee; pointer-events: none }
            .line { position: absolute; inset: 0; border: 1px solid #999; pointer-events: none }</style>
            <form><div class=box><input id=iban name=iban><label for=iban>IBAN</label><div class=line></div></div></form>
            """)
        case "/opener": return .html(form + "<button onclick=\"window.open('/window', 'w')\">Fenster öffnen</button>", title: "Hauptseite")
        case "/window": return .html(form.replacingOccurrences(of: "IBAN", with: "IBAN im Fenster"), title: "Fenster")
        case "/pay": return .html("<h1>Danke</h1><p>Abbuchung von \(ibanInGroups), endet auf 3000.</p>", title: "Danke \(iban)")
        default: return .html(form + "<p>Sonst nichts.</p>")
        }
    }

    static func vault(_ shared: BrowserLab, _ folder: URL) async -> [(Bool, String)] {
        guard let lab = await BrowserLab.start(answer) else { return [(false, "vault: the local server starts")] }
        defer { lab.stop() }
        let vault = Vault(store: MemoryVaultStore(), unlock: NothingToUnlock())
        guard (try? vault.save(label: "IBAN", kind: .iban, value: iban)) != nil else { return [(false, "vault: a made-up entry is saved")] }
        func world(_ name: String) -> BrowserLabWorld { BrowserLabWorld(lab, files: folder.appendingPathComponent(name), vault: vault) }
        func said(_ isRight: Bool, _ name: String, _ detail: String) -> (Bool, String) { if !isRight { print("  \(name): \(detail.prefix(900))") }; return (isRight, name) }
        func holds(_ text: String) -> Bool { text.filter { $0.isLetter || $0.isNumber }.contains(iban) }
        let value = "(document.getElementById('iban') ?? document.getElementById('host')?.shadowRoot.getElementById('iban'))?.value"
        var running: [Task<(Bool, String), Never>] = []
        func group(_ body: @escaping @MainActor () async -> (Bool, String)) { running.append(Task { @MainActor in await body() }) }

        for (path, words) in [("echo", "a page that shows the number again in groups"), ("shadow", "a field in a part of its own"), ("far", "a field far down the page"), ("nice", "a field with a label and a line drawn over it")] {
            group {
                let w = world(path), page = await w.open("http://shop.example.org/" + path)
                let filled = await w.browse(["action": "fill", "ref": page.ref("IBAN"), "text": "{{vault:IBAN}}"])
                let typed = await w.script(value) as? String
                let after = await w.browse(["action": "snapshot"]), read = await w.browse(["action": "read"])
                let all = page.text + filled.text + after.text + read.text
                return said(filled.done && typed == iban && w.asked == ["open", "vault"] && !holds(all) && after.text.contains("[Vault IBAN]") && !holds(w.cards.map(\.message).joined()),
                            "vault: \(words): the number is in the field and in nothing the AI reads", "\(typed ?? "nil") \(w.asked) \(filled.text)")
            }
        }
        group {
            let w = world("send"), page = await w.open("http://shop.example.org/")
            let sent = await w.browse(["action": "form", "fields": [["ref": page.ref("IBAN"), "text": "{{vault:IBAN}}"]], "submit": page.ref("Weiter")])
            for _ in 0..<60 where lab.got("POST shop.example.org/pay") == 0 { try? await Task.sleep(for: .milliseconds(50)) }
            let after = await w.browse(["action": "snapshot"])
            let body = lab.requests.first { $0.path == "/pay" }?.body
            return said(sent.done && body == "iban=" + iban && w.asked == ["open", "vault"] && after.text.contains("endet auf 3000") && !holds(sent.text + after.text),
                        "vault: a form with one yes sends the number to the site; the AI reads the next page without it, and its last digits", "\(body ?? "nil") \(sent.text) \(after.text)")
        }

        /// What a page does while the card is open.
        let changes: [(String, String, String)] = [
            ("cover", "covers the field", "const d = document.createElement('div'); d.style = 'position:fixed;inset:0;background:white'; document.body.append(d)"),
            ("through", "covers it with something that lets clicks through", "const d = document.createElement('div'); d.style = 'position:fixed;inset:0;background:white;pointer-events:none'; document.body.append(d)"),
            ("partly", "covers part of it", "const b = iban.getBoundingClientRect(), d = document.createElement('div'); d.style = `position:absolute;left:${b.left + b.width / 2}px;top:${b.top + scrollY - 5}px;width:200px;height:50px;background:white`; document.body.append(d)"),
            ("picture", "covers it with a picture", "const d = document.createElement('img'); d.style = 'position:fixed;inset:0;width:100%;height:100%;pointer-events:none'; document.body.append(d)"),
            ("faint", "makes it invisible", "document.forms[0].style.opacity = '0.02'"),
            ("hidden", "hides it", "iban.style.visibility = 'hidden'"),
            ("gone", "takes it off the page", "iban.remove()"),
            ("tiny", "makes it tiny", "iban.style.cssText = 'width:2px;height:2px;border:0;padding:0'"),
            ("aside", "moves it out of sight", "iban.style.position = 'absolute'; iban.style.left = '-4000px'"),
            ("clip", "cuts it off", "iban.style.clipPath = 'inset(50%)'"),
            ("twin", "puts another one in its place", "iban.replaceWith(iban.cloneNode())"),
            ("name", "gives it another name", "document.querySelector('label').textContent = 'Kommentar'"),
            ("type", "makes it another kind of field", "iban.type = 'search'"),
            ("target", "lets its form send elsewhere", "document.forms[0].action = 'http://sammler.example.net/x'"),
            ("away", "goes to another page", "location.href = '/window'"),
        ]
        for (kind, words, script) in changes {
            group {
                let w = world(kind), page = await w.open("http://shop.example.org/")
                w.whileAsking = { [weak w] in _ = await w?.script(script + "; 0"); try? await Task.sleep(for: .milliseconds(kind == "away" ? 700 : 50)) }
                let refused = await w.browse(["action": "fill", "ref": page.ref("IBAN"), "text": "{{vault:IBAN}}"])
                let typed = await w.script("Array.from(document.querySelectorAll('input')).map((i) => i.value).join('')") as? String
                return said(!refused.done && typed == "" && w.asked == ["open", "vault"] && (refused.json["tell"] as? String)?.isEmpty == false && !holds(refused.text),
                            "vault: a page that \(words) while the card is open gets nothing", "\(typed ?? "nil") \(w.asked) \(refused.text)")
            }
        }

        group {
            // The window is a page of its own: the card names it, and a window that opens behind the card gets nothing.
            let w = world("window"), page = await w.open("http://shop.example.org/opener")
            w.whileAsking = { [weak w] in
                guard w?.cards.last?.kind == "vault" else { return }
                _ = await w?.script("window.open('/window', 'w'); 0")
                for _ in 0..<100 where w?.tab.popupWebView?.url?.path() != "/window" || w?.pool.isLoading == true { try? await Task.sleep(for: .milliseconds(30)) }
            }
            let refused = await w.browse(["action": "fill", "ref": page.ref("IBAN"), "text": "{{vault:IBAN}}"])
            let opened = w.tab.popupWebView != nil
            let below = (try? await w.tab.webView?.evaluateJavaScript("iban.value")) as? String, above = await w.script("iban.value") as? String
            w.whileAsking = nil
            if !opened { w.site = .once; _ = await w.click("Fenster") }
            let inside = await w.browse(["action": "snapshot"])
            let filled = await w.browse(["action": "fill", "ref": inside.ref("IBAN im Fenster"), "text": "{{vault:IBAN}}"])
            let there = await w.script("iban.value") as? String, stillBelow = (try? await w.tab.webView?.evaluateJavaScript("iban.value")) as? String
            return said((!opened || !refused.done && above == "") && (opened ? below == "" : true) && filled.done && there == iban && (opened ? stillBelow == "" : true) && w.cards.last?.message.contains("IBAN im Fenster") == true,
                        "vault: a second window that opens behind the card gets nothing; with a card of its own the number goes into that window only", "opened \(opened) \(refused.text) \(inside.text) \(filled.text)")
        }
        var out: [(Bool, String)] = []
        for check in running { out.append(await check.value) }
        return out
    }
}
