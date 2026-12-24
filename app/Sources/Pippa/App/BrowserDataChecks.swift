import AppKit
import PippaCore
import SwiftUI
import WebKit

/// Deleting what websites stored, with the real question in a real window and the lab's own data store.
extension BrowserChecks {
    static func stored(_ lab: BrowserLab, _ folder: URL) async -> [(Bool, String)] {
        var out: [(Bool, String)] = []
        func add(_ isRight: Bool, _ name: String, _ detail: @autoclosure () -> String = "") { if !isRight { print("  \(name): \(detail().prefix(700))") }; out.append((isRight, name)) }
        func pause(_ milliseconds: Int) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }
        func until(_ done: @MainActor () async -> Bool) async -> Bool {
            for _ in 0..<200 { if await done() { return true }; await pause(50) }
            return await done()
        }
        let shop = "http://shop.example.org", other = "http://other.example.net"
        let w = BrowserLabWorld(lab, files: folder), pool = w.pool, second = pool.tab(for: "zwei")
        w.allowClicks()

        /// What a website finds of its own: cookies it reads, entries in local storage, databases; and every cookie of it.
        func finds(_ site: String) async -> [Int] {
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = pool.localStore
            let view = WKWebView(frame: .zero, configuration: configuration)
            view.load(URLRequest(url: URL(string: site + "/peek")!))
            guard await until({ (try? await view.evaluateJavaScript("document.title")) as? String == "Blick" }) else { return [-1] }
            let found = try? await view.callAsyncJavaScript("return [document.cookie ? document.cookie.split(';').length : 0, localStorage.length, (await indexedDB.databases()).length]", contentWorld: .page) as? [Int]
            let host = URL(string: site)!.host()!
            return (found ?? [-1]) + [await pool.localStore.httpCookieStore.allCookies().filter { $0.domain == host }.count]
        }
        func shows(_ tab: WKBrowserSession.Tab) async -> String { (try? await tab.webView?.evaluateJavaScript("document.getElementById('state').textContent")) as? String ?? "nil" }
        func signIn(_ site: String, _ tab: WKBrowserSession.Tab) async {
            await pool.loadManually(URL(string: site + "/signin")!, in: tab)
            _ = await until { await shows(tab) == "Gespeichert" }
            await pool.loadManually(URL(string: site + "/account")!, in: tab)
            _ = await until { await shows(tab) == "Angemeldet" }
        }
        func signInAgain() async { await signIn(shop, w.tab); await signIn(other, second) }
        let all = [1, 1, 1, 2], none = [0, 0, 0, 0]

        /// The question as the panel shows it, and the button pressed in it.
        let asked = BrowserDataAsker()
        let window = NSWindow(contentRect: NSRect(x: -4000, y: 200, width: 620, height: 420), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: BrowserDataAskerView(asker: asked, browser: pool))
        window.orderFrontRegardless()
        defer { window.close() }
        func buttons(_ view: NSView?) -> [NSButton] { view.map { [$0 as? NSButton].compactMap { $0 } + $0.subviews.flatMap(buttons) } ?? [] }
        func press(_ title: String) async -> Bool {
            guard await until({ buttons(window.attachedSheet?.contentView).contains { $0.title == title } }) else { return false }
            buttons(window.attachedSheet?.contentView).first { $0.title == title }?.performClick(nil)
            return await until { window.attachedSheet == nil }
        }

        /// What VoiceOver finds under these words in the window. SwiftUI's elements answer to the names of the methods only.
        func said(_ words: String) -> NSObject? {
            NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true as NSNumber, with: "AXEnhancedUserInterface")
            func get(_ object: NSObject, _ name: String) -> Any? { object.responds(to: NSSelectorFromString(name)) ? object.value(forKey: name) : nil }
            var seen: Set<ObjectIdentifier> = [], open: [NSObject] = [window.contentView].compactMap { $0 }
            while let object = open.popLast() {
                guard seen.insert(ObjectIdentifier(object)).inserted else { continue }
                if ["accessibilityLabel", "accessibilityValue"].contains(where: { get(object, $0) as? String == words }) { return object }
                open += (object as? NSView)?.subviews ?? []
                open += ((get(object, "accessibilityChildren") as? [Any]) ?? []).compactMap { $0 as? NSObject }
            }
            return nil
        }

        await signInAgain()
        let before = (await finds(shop), await finds(other))
        add(before.0 == all && before.1 == all, "two websites store cookies, local storage and a database", "\(before)")
        let question = await pool.dataQuestion()
        add(question == .sites(["example.org"]) && question?.title.contains("example.org") == true && question?.title.contains("shop") == false, "the question names what WebKit keeps the data under, which is more than the address shown", "\(String(describing: question))")

        asked.question = question
        let isCancelled = await press(T("Cancel", table: "Browser"))
        await pause(600)
        let kept = (await finds(shop), await finds(other)), loads = lab.got("GET other.example.net/account")
        add(isCancelled && kept.0 == all && kept.1 == all && lab.got("GET shop.example.org/account") == 1, "a cancelled question deletes nothing and loads nothing", "\(isCancelled) \(kept)")

        // A step of hers runs there, and she has the longer yes.
        await w.open(shop + "/account")
        w.allowClicks(everything: true)
        let step = Task { @MainActor in await w.browse(["action": "wait", "text": "kommt nie"]) }
        _ = await until { w.tab.modelActions > 0 }
        await pause(200)
        // The panel holds the old page a little longer than the tab does.
        let shown = w.tab.webView
        let begin = ContinuousClock.now
        asked.question = question
        let isPressed = await press(T("Delete", table: "Views"))
        let ended = await step.value, took = ContinuousClock.now - begin
        let isOut = await until { await shows(w.tab) == "Abgemeldet" }
        add(ended.status == "stale_ref" && took < .seconds(3) && pool.isPaused, "a step of hers there ends first, as with Stop", "\(ended.text) \(took) \(pool.isPaused)")
        add(!w.approvals.clicksAllowed(on: URL(string: shop)!, conversation: "lab", turn: w.turn.id), "the longer yes for the website ends with it")
        add(isOut && pool.currentURL?.absoluteString == shop + "/account" && pool.isOpen, "the open tab loads again and shows that nobody is signed in", "\(isOut) \(pool.currentURL?.absoluteString ?? "nil")")
        await pause(400)
        let one = (await finds(shop), await finds(other)), still = await shows(second)
        withExtendedLifetime(shown) {}
        add(isPressed && one.0 == none, "everything the website stored is gone, also when its page writes until the last moment", "\(one.0)")
        add(one.1 == all && lab.got("GET other.example.net/account") == loads && still == "Angemeldet", "the other website keeps its own, and its tab stays as it is", "\(one.1) \(lab.got("GET other.example.net/account")) \(loads)")
        w.turns.end(w.turn); pool.endWork()

        // All of them, from the row in Settings. The temporary browser of an online AI keeps its own.
        await signInAgain()
        let online = WKBrowserSession.makeOnline()
        if let cookie = HTTPCookie(properties: [.domain: "shop.example.org", .path: "/", .name: "online", .value: "1"]) { await online?.webView.configuration.websiteDataStore.httpCookieStore.setCookie(cookie) }
        window.contentView = NSHostingView(rootView: BrowserDataSettings(browser: pool))
        await pause(300)
        _ = said(T("Delete Cookies and Sign-Ins…", table: "Browser"))?.perform(NSSelectorFromString("accessibilityPerformPress"))
        let isAll = await press(T("Delete", table: "Views"))
        let areOut = await until { let first = await shows(w.tab), next = await shows(second); return first == "Abgemeldet" && next == "Abgemeldet" }
        await pause(400)
        let gone = (await finds(shop), await finds(other)), left = await pool.localStore.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()).map(\.displayName)
        add(isAll && areOut && gone.0 == none && gone.1 == none, "all websites: nothing is left, and both tabs load again", "\(isAll) \(areOut) \(gone) \(left)")
        let theirs = await online?.webView.configuration.websiteDataStore.httpCookieStore.allCookies().map(\.name) ?? []
        let refused = await online?.delete(.all), asks = await online?.dataQuestion()
        add(online != nil && theirs == ["online"] && refused == false && asks == nil, "the temporary browser of an online AI is not touched", "\(theirs) \(String(describing: refused))")
        let isSaid = await until { said(T("Deleted. Websites you open from now on can store new ones.", table: "Browser")) != nil }
        add(asked.results == [true] && isSaid, "and Settings says so", "\(asked.results) \(isSaid)")
        return out
    }
}

/// Holds a question for the checks and the pictures.
@MainActor
final class BrowserDataAsker: ObservableObject {
    @Published var question: BrowserDataQuestion?
    var results: [Bool] = []
}

struct BrowserDataAskerView: View {
    @ObservedObject var asker: BrowserDataAsker
    var browser: WKBrowserSession
    var body: some View {
        Color.clear.asksToDelete($asker.question, in: browser) { asker.results.append($0) }
    }
}
