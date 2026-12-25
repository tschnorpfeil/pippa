import AppKit
import PiRPC
import PippaCore
import SwiftUI
import WebKit

/// Pippa's browser on an invented page: every state of it, and what the person sees of her work. The page is a real one
/// in the panel's own web view, loaded from text without the network; the frame stands where the page says the element is.
extension SnapshotArea {
    static let browser = SnapshotArea("browser") { Snapshots.browserScenes() }
}

@MainActor
extension Snapshots {
    static func browserScenes() -> [SnapshotScene] {
        let chat = ChatModel.shared
        return [
            .chat("browser-empty", panel: .browser) { chat.showSample(sampleConversations(), current: "c1", answering: false) },
            work("browser-page", answering: false) { _, _ in },
            work("browser-click") { browser, tab in await acting(browser, tab, "Zeltgrößen") { .click(ref: $0, snapshotId: $1) } },
            work("browser-fill") { browser, tab in await acting(browser, tab, "Postleitzahl") { .fill(ref: $0, text: "50667", snapshotId: $1) } },
            // The card in the chat with the longer yes, and the button it means.
            work("browser-ask") { browser, tab in
                await acting(browser, tab, "Zeltgrößen", asking: true) { .click(ref: $0, snapshotId: $1) }
                askForClick()
            },
            // A click the yes would have covered, but the page wanted to load or send something for it.
            work("browser-ask-sending") { browser, tab in
                await acting(browser, tab, "Zeltgrößen", asking: true) { .click(ref: $0, snapshotId: $1) }
                askForClick(unsent: .script)
            },
            work("browser-paused") { browser, tab in
                tab.isWorking = true
                browser.personsHand(in: tab)
            },
            // A page that wanted to load something after a covered click: while she thinks, and afterwards.
            work("browser-kept-back") { browser, tab in await keptBack(browser, tab, isWorking: true) },
            work("browser-kept-back-after", answering: false) { browser, tab in await keptBack(browser, tab, isWorking: false) },
            work("browser-narrow-kept-back", panel: PanelRoom.minPanel, answering: false) { browser, tab in await keptBack(browser, tab, isWorking: false) },
            work("browser-stuck") { browser, tab in
                tab.isWorking = true
                browser.personsHand(in: tab)
                // The sample page does answer, and that ends the state: after its answer.
                try? await Task.sleep(for: .milliseconds(400))
                tab.isStuck = true
                browser.publish()
            },
            work("browser-long") { browser, tab in
                await acting(browser, tab, "Verfügbarkeit in allen") { .click(ref: $0, snapshotId: $1) }
            },
            work("browser-file", answering: false) { browser, tab in
                tab.file = BrowserFileOffer(id: UUID(), name: "Aufbauanleitung Zelt Nordwind 3.pdf", bytes: 2_140_000, site: "camping-shop.example.org", phase: .asking)
                browser.publish()
            },
            work("browser-file-program", answering: false) { browser, tab in
                tab.file = BrowserFileOffer(id: UUID(), name: "Zeltplaner Installation.dmg", bytes: 84_000_000, site: "camping-shop.example.org", phase: .asking)
                browser.publish()
            },
            work("browser-file-saved", answering: false) { browser, tab in
                let file = fixture("Rechnung-Oktober.pdf")
                tab.file = BrowserFileOffer(id: UUID(), name: "Rechnung-Oktober.pdf", bytes: 48_000, site: "camping-shop.example.org", phase: .saved(file))
                chat.attachments = [file]
                browser.publish()
            },
            work("browser-text", answering: false) { browser, _ in
                browser.toggleReader()
                for _ in 0..<40 where browser.article == nil { try? await Task.sleep(for: .milliseconds(50)) }
            },
            work("browser-signin", answering: false) { browser, tab in
                browser.showHandoff("Bitte melde dich hier an. Pippa sieht dein Passwort nie.", conversation: "c1")
                let other = browser.tab(for: "c2")
                other.lastURL = URL(string: "https://bahn.example.org/"); other.lastTitle = "Verbindungen nach Hamburg"
                browser.publish()
            },
            state("browser-offline", .offline), state("browser-blocked", .blocked), state("browser-failed", .failed),
            state("browser-stopped", .stopped),
            // The narrowest panel, the smallest window (the panel covers the conversation) and a wide one.
            work("browser-narrow", panel: PanelRoom.minPanel) { browser, tab in await acting(browser, tab, "Zeltgrößen") { .click(ref: $0, snapshotId: $1) } },
            work("browser-narrow-paused", panel: PanelRoom.minPanel) { browser, tab in tab.isWorking = true; browser.personsHand(in: tab) },
            work("browser-small", width: 640) { browser, tab in await acting(browser, tab, "Zeltgrößen") { .click(ref: $0, snapshotId: $1) } },
            work("browser-small-paused", width: 640) { browser, tab in tab.isWorking = true; browser.personsHand(in: tab) },
            work("browser-wide", width: 1800) { browser, tab in await acting(browser, tab, "Zeltgrößen") { .click(ref: $0, snapshotId: $1) } },
        ]
    }

    static func work(_ name: String, width: CGFloat = 1240, panel: CGFloat = SidePanelModel.idealWidth, answering: Bool = true,
              _ then: @escaping @MainActor (WKBrowserSession, WKBrowserSession.Tab) async -> Void) -> SnapshotScene {
        var scene = SnapshotScene.chat(name, width: width, panel: .browser) {
            ChatModel.shared.showSample(Snapshots.sampleConversations(answering: answering), current: "c1", answering: answering)
        }
        let limit = PanelRoom.limit(window: width, list: PanelRoom.list), covers = PanelRoom.covers(window: width, list: PanelRoom.list)
        scene.settle = {
            SidePanelModel.shared.showForSnapshot(.browser, width: panel)
            await show(shopPage, width: covers ? limit : min(panel, limit), then: then)
        }
        return scene
    }
    static func state(_ name: String, _ trouble: BrowserTrouble) -> SnapshotScene {
        var scene = SnapshotScene.chat(name, panel: .browser) { ChatModel.shared.showSample(Snapshots.sampleConversations(), current: "c1", answering: false) }
        scene.settle = {
            let browser = WKBrowserSession.shared
            browser.selectConversation("c1", autoRestore: false)
            let tab = browser.tab(for: "c1")
            tab.failedURL = trouble == .blocked ? nil : URL(string: "https://camping-shop.example.org/")
            tab.trouble = trouble
            tab.navigationProblem = trouble.text
            browser.publish()
        }
        return scene
    }
    /// She is in the middle of `action`, and the frame stands on its element.
    static func acting(_ browser: WKBrowserSession, _ tab: WKBrowserSession.Tab, _ name: String, asking: Bool = false, _ action: (String, String) -> BrowserAction) async {
        guard let page = tab.latestSnapshot, let element = page.refs.first(where: { $0.name.hasPrefix(name) }) else { return print("browser scene: no element “\(name)”") }
        let view = browser.materialize(tab)
        // The panel lays the page out again when it appears: the frame and the picture have to come from the same layout.
        for _ in 0..<20 {
            await browser.asks(about: action(element.ref, page.snapshotId), conversation: "c1")
            browser.still = try? await view.takeSnapshot(configuration: nil)
            let place = tab.place
            await browser.asks(about: action(element.ref, page.snapshotId), conversation: "c1")
            if place != nil, place == tab.place, place?.pageWidth == view.bounds.width { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        if !asking { tab.moment?.phase = .acting; browser.publish() }
    }

    static func keptBack(_ browser: WKBrowserSession, _ tab: WKBrowserSession.Tab, isWorking: Bool) async {
        await acting(browser, tab, "Zeltgrößen") { .click(ref: $0, snapshotId: $1) }
        try? await browser.installHoldRules()
        guard let page = tab.latestSnapshot, (try? browser.hold(tab, for: .click(ref: page.refs[0].ref, snapshotId: page.snapshotId))) != nil else { return print("browser scene: not held") }
        tab.hold?.stop(.script, URL(string: "https://camping-shop.example.org/groessen")!)
        if isWorking { tab.moment?.phase = .thinking; tab.place = nil; browser.publish() } else { browser.endWork(in: tab) }
    }

    /// Loads the invented page into the conversation's tab at the panel's width and keeps a picture of it: an offscreen
    /// window cannot draw a web view.
    static func show(_ page: String, width: CGFloat, then: @MainActor (WKBrowserSession, WKBrowserSession.Tab) async -> Void) async {
        let browser = WKBrowserSession.shared
        browser.resolvesToPrivateAddress = { _ in false }
        browser.selectConversation("c1", autoRestore: false)
        let tab = browser.tab(for: "c1"), view = browser.materialize(tab)
        view.frame = CGRect(x: 0, y: 0, width: width, height: 640)
        tab.manualNavigation = true
        view.loadHTMLString(page, baseURL: URL(string: "https://camping-shop.example.org/zelte/nordwind-3"))
        for _ in 0..<80 where !browser.hasPage || browser.isLoading { try? await Task.sleep(for: .milliseconds(25)) }
        _ = try? await browser.perform(.snapshot, conversation: "c1")
        browser.endWork(in: tab)
        browser.still = try? await view.takeSnapshot(configuration: nil)
        await then(browser, tab)
    }

    /// `unsent`: the clicks are allowed already, and the page wanted this for the click.
    static func askForClick(unsent: BrowserUnsent? = nil) {
        Task {
            // The real words of the real tool, on a made-up page.
            let demo = DemoBrowserOperator { url, id in
                var element = BrowserElementRef(ref: "@e1", role: "button", name: "Zeltgrößen vergleichen")
                element.facts.control = .disclosure
                var page = BrowserSnapshot(snapshotId: id, url: url.absoluteString, title: "", text: "", refs: [element])
                page.unsent = unsent
                return page
            }
            var host = PippaMCPHost.demo()
            host.browser = demo
            host.confirmBrowser = { action, title, message, _ in
                action == "open" ? true : await PippaMCPService.confirmBrowser(title: title, message: message, asksForAccess: true)
            }
            host.confirmBrowserClicks = { _, title, message, standing in
                unsent == nil || standing.contains("camping-shop") ? await PippaMCPService.confirmClicks(title: title, message: message, standing: standing, asksForAccess: true) : .forThisAnswer
            }
            let tool = PippaMCPBrowserTool(host: host, turn: UUID())
            _ = await tool.call(["action": "open", "url": "https://camping-shop.example.org/"])
            _ = await tool.call(["action": "click", "ref": "@e1"])
            if unsent != nil { _ = await tool.call(["action": "click", "ref": "@e1"]) }
        }
    }

    static let shopPage = """
    <!doctype html><html lang=de><head><meta name=viewport content="width=device-width"><title>Zelt Nordwind 3 | Camping-Shop</title><style>
    body{font:15px -apple-system;margin:0;color:#1d2430;background:#fff}header{position:sticky;top:0;background:#1f5d4c;color:#fff;padding:12px 16px;font-weight:600}
    main{padding:16px}h1{font-size:22px;margin:0 0 4px}.p{font-size:18px;font-weight:600;margin:8px 0}.b{display:block;width:100%;box-sizing:border-box;padding:10px;margin:8px 0;border:1px solid #c8d0d8;border-radius:8px;background:#f6f8f9;font:inherit;text-align:left}
    .c{background:#1f5d4c;color:#fff;text-align:center}input{font:inherit;padding:9px;border:1px solid #c8d0d8;border-radius:8px;width:100%;box-sizing:border-box;margin-top:4px}.i{height:120px;border-radius:10px;background:linear-gradient(135deg,#cfe3d8,#8fb8a5);margin:10px 0}
    </style></head><body><header>Camping-Shop</header><main><article><h1>Zelt Nordwind 3</h1><div>Für drei Personen, 3,9 kg</div><div class=i></div><div class=p>289,00 €</div>
    <button class=b aria-expanded=false aria-controls=g>Zeltgrößen vergleichen</button><div id=g hidden>…</div>
    <label>Postleitzahl für die Lieferung<input name=zip inputmode=numeric></label>
    <button class=b>Verfügbarkeit in allen Filialen in Köln, Bonn, Düsseldorf und im Umkreis von fünfzig Kilometern prüfen</button>
    <button class="b c">In den Warenkorb</button>
    <h2>Beschreibung</h2><p>Das Nordwind 3 steht in fünf Minuten und hält auch einem Herbststurm an der Küste stand. Die Apsis ist groß genug für drei Rucksäcke und nasse Schuhe.</p>
    <p>Boden und Dach haben eine Wassersäule von 5000 Millimetern. Alle Nähte sind verschweißt, und die Stangen aus Aluminium lassen sich einzeln ersetzen.</p>
    <ul><li>Zwei Eingänge</li><li>Vier Lüftungen</li><li>Packmaß 48 mal 18 Zentimeter</li></ul></article></main></body></html>
    """
}
