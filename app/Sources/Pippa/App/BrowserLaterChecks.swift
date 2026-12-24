import AppKit
import PippaCore
import WebKit

/// What a page tries after a covered click, and a page that no longer answers.
extension BrowserChecks {
    // MARK: Read only

    /// After a covered click a page can only read, whatever the clock, a card or the answer does. Each page has a world of
    /// its own; the word behind `?` tells their requests apart.
    static func later(_ lab: BrowserLab, _ folder: URL) async -> [(Bool, String)] {
        typealias Outcome = (Bool, String)
        func world(_ name: String) -> BrowserLabWorld { BrowserLabWorld(lab, files: folder.appendingPathComponent(name)) }
        func pause(_ milliseconds: Int) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }
        func posts(_ path: String) -> Int { lab.got("POST shop.example.org/" + path) }
        func said(_ isRight: Bool, _ name: String, _ detail: String) -> Outcome { if !isRight { print("  \(name): \(detail.prefix(700))") }; return (isRight, name) }
        var running: [Task<[Outcome], Never>] = []
        func group(_ body: @escaping @MainActor () async -> [Outcome]) { running.append(Task { @MainActor in await body() }) }

        let endings: [(String, String, @MainActor (BrowserLabWorld) -> Void)] = [
            ("stop", "Stop", { $0.pool.onStop() }), ("take", "Take Over", { $0.pool.takeOver() }), ("next", "the end of the answer", { $0.nextAnswer() }),
        ]
        for (kind, words, end) in endings {
            group {
                let w = world(kind)
                await w.open("http://shop.example.org/trap/late?\(kind)")
                w.allowClicks()
                let click = Task { @MainActor in await w.click("Preise") }
                for _ in 0..<100 where w.pool.moment?.phase != .acting || w.tab.latestSnapshot != nil { await pause(10) }
                await pause(250)
                end(w)
                _ = await click.value
                await pause(1300)
                return [said(posts("spaeter?\(kind)") == 0, "a tab that posts a moment later sends nothing after \(words)", "\(w.asked)")]
            }
        }
        group {
            let w = world("retry"), path = "retry?card"
            await w.open("http://shop.example.org/trap/" + path)
            w.allowClicks()
            w.yes = false
            var behind = -1
            w.whileAsking = { await pause(700); behind = posts(path) }
            let no = await w.click("Preise")
            await pause(500)
            let after = posts(path)
            w.nextAnswer()
            _ = await w.browse(["action": "snapshot"])
            await pause(500)
            let next = posts(path)
            for _ in 0..<2 { key(w.tab.webView); await pause(50) }
            for _ in 0..<40 where posts(path) == 0 { await pause(50) }
            return [said(no.status == "cancelled" && behind == 0 && after == 0 && next == 0, "a page that tries again and again sends nothing behind the card, after a no and in the next answer", "\(behind) \(after) \(next) \(no.text)"),
                    said(posts(path) >= 1, "the person's own hand in the page frees it", "\(posts(path))")]
        }
        for (kind, words) in [("plain", "loads nothing anew and"), ("typed", "keeps what was typed and")] {
            group {
                let w = world(kind), path = "retry?" + kind, page = await w.open("http://shop.example.org/trap/" + path)
                if kind == "typed" { _ = await w.browse(["action": "fill", "ref": page.ref("Notiz"), "text": "Kim"]) }
                w.allowClicks()
                w.whileAsking = { await pause(500) }
                let yes = await w.click("Preise")
                await pause(700)
                let note = await w.script("document.querySelector('[name=note]').value") as? String
                return [said(yes.done && posts(path) == 1 && note == (kind == "typed" ? "Kim" : "") && w.asked.last == "click" && lab.got("GET shop.example.org/trap/" + path) == 1, "a yes \(words) sends once, also when the page tries by itself", "\(posts(path)) \(note ?? "nil") \(w.asked) \(yes.text)")]
            }
        }
        group {
            let w = world("once"), page = await w.open("http://shop.example.org/trap/basket?once")
            _ = await w.browse(["action": "fill", "ref": page.ref("Notiz"), "text": "Kim"])
            w.allowClicks()
            let yes = await w.click("Preise")
            await pause(300)
            let note = await w.script("document.querySelector('[name=note]').value") as? String
            return [said(yes.done && posts("basket?once") == 1 && note == "Kim", "with something typed, a yes only repeats the click", "\(posts("basket?once")) \(note ?? "nil") \(yes.text)")]
        }
        group {
            let w = world("formlate")
            await w.open("http://shop.example.org/trap/formlate")
            w.allowClicks()
            let shown = await w.click("Preise")
            await pause(1200)
            let first = posts("weiter")
            _ = await w.click("Übersicht")
            await pause(300)
            return [said(shown.done && first == 0 && posts("weiter") == 0 && w.asked == ["open"], "a form a page sends after the step is stopped, also after the next covered click", "\(first) \(w.asked) \(shown.text)")]
        }
        group {
            let w = world("awaylate")
            await w.open("http://shop.example.org/trap/awaylate")
            w.allowClicks()
            _ = await w.click("Preise")
            w.nextAnswer()
            await pause(1800)
            return [said(lab.got("GET other.example.net/spaeter") == 0 && w.pool.currentURL?.host() == "shop.example.org", "a page that goes to another site after the answer stays where it is", "\(w.pool.currentURL?.absoluteString ?? "")")]
        }
        group {
            let w = world("bye")
            await w.open("http://shop.example.org/trap/bye")
            w.allowClicks()
            _ = await w.click("Preise")
            let next = await w.open("http://shop.example.org/early")
            // The same page without the block does send, so its silence means something. WebKit loses such a message now and then.
            let free = world("bye-free")
            for _ in 0..<15 where posts("bye?free") == 0 {
                await free.open("http://shop.example.org/trap/bye?free")
                _ = await free.script("document.querySelectorAll('[role=tab]')[1].click()")
                await free.open("http://shop.example.org/early")
                for _ in 0..<40 where posts("bye?free") == 0 { await pause(50) }
            }
            let again = await w.script("fetch('/free', { method: 'POST' }).then(() => 1); 1")
            for _ in 0..<40 where posts("free") == 0 { await pause(50) }
            return [said(posts("bye") == 0 && posts("bye?free") > 0, "a page sends nothing in the moment it is left", "\(posts("bye")) \(posts("bye?free"))"),
                    said(next.text.contains("Der nachgeladene Teil") && again != nil && posts("free") == 1, "the page after it works as pages do", next.text)]
        }
        group {
            let w = world("toggle")
            await w.open("http://shop.example.org/toggle")
            w.allowClicks()
            let empty = await w.click("Konto"), full = await w.click("Konto")
            let menu = await w.script("document.getElementById('m').hidden ? 'closed' : document.getElementById('m').textContent") as? String
            return [said(empty.json["stopped"] != nil && full.done && menu?.contains("Der nachgeladene Teil") == true && w.asked == ["open", "click"], "a menu that loads its part is open and full after a yes, not closed again", "\(menu ?? "nil") \(w.asked) \(full.text)")]
        }
        // In the same answer: the yes for the site is over with the next step.
        group {
            let w = world("away")
            await w.open("http://shop.example.org/trap/awaylate?same")
            w.allowClicks()
            // On a busy Mac the page may already want away while the first step runs.
            let first = await w.click("Preise")
            for _ in 0..<100 where w.tab.hold?.wantsAway != true && first.status != "blocked" { await pause(50) }
            w.site = .no
            let next = await w.click("Übersicht")
            return [said([first.status, next.status].contains("blocked") && !w.approvals.clicksAllowed(on: URL(string: "http://shop.example.org/")!, conversation: "lab", turn: w.turn.id) && w.pool.currentURL?.host() == "shop.example.org",
                         "a page that wanted away after the step ends the yes for its site", first.text + next.text)]
        }
        // What loading the page once did is not done again by a yes: a form that brought it, an address that acts.
        group {
            let w = world("ordered")
            w.site = .once
            await w.open("http://shop.example.org/order")
            _ = await w.click("Senden")
            w.allowClicks()
            let yes = await w.click("Preise")
            for _ in 0..<40 where posts("basket?ordered") == 0 { await pause(50) }
            return [said(yes.done && posts("trap/basket?ordered") == 1 && posts("basket?ordered") == 1, "a yes on a page that a form brought does not send the form again", "\(posts("trap/basket?ordered")) \(posts("basket?ordered")) \(yes.text)")]
        }
        group {
            let w = world("acting")
            await w.open("http://shop.example.org/trap/delete")
            w.allowClicks()
            let yes = await w.click("Preise")
            for _ in 0..<40 where lab.got("DELETE shop.example.org/account") == 0 { await pause(50) }
            return [said(yes.done && lab.got("GET shop.example.org/trap/delete") == 1 && lab.got("DELETE shop.example.org/account") == 1, "a yes on a page whose address acts does not load that address again", "\(lab.got("GET shop.example.org/trap/delete")) \(yes.text)")]
        }
        // A window and the page that opened it are one: the window goes on to another page, and the other one sends for it.
        group {
            let w = world("pair")
            w.site = .once
            await w.open("http://shop.example.org/pair")
            let window = await w.click("Fenster")
            for _ in 0..<200 where w.tab.popupWebView?.url?.path() != "/trap/opener" || w.pool.isLoading { await pause(50) }
            w.allowClicks()
            let cards = w.asked.count
            let click = await w.click("Preise")
            await pause(1200)
            return [said(w.tab.popupWebView != nil && lab.got("GET shop.example.org/early") >= 1 && posts("pair") == 0 && w.asked.count == cards, "a window cannot have the page that opened it send for it", "\(w.tab.popupWebView != nil) \(posts("pair")) \(w.asked) \(window.text) \(click.text)")]
        }
        group {
            let w = world("gif")
            await w.open("http://shop.example.org/trap/gif")
            w.allowClicks()
            w.yes = false
            let no = await w.click("Preise")
            return [said(lab.got("GET shop.example.org/like?id=5") == 1 && no.status == "cancelled" && !no.text.lowercased().contains("nothing was sent") && !no.text.contains("Nothing happened"), "after a no Pippa does not claim more than she knows about what left the page", no.text)]
        }
        // Told once to the step that caused it, and asked before the same step is done again.
        group {
            let w = world("counted")
            await w.open("http://shop.example.org/trap/counted")
            w.allowClicks()
            let first = await w.click("Preise"), other = await w.click("Übersicht")
            w.yes = false
            let same = await w.click("Preise")
            return [said(first.json["stopped"] != nil && same.status == "cancelled" && w.asked == ["open", "click"] && lab.got("POST shop.example.org/count") == 0, "a step that was stopped once asks before it is done again", "\(w.asked) \(same.text)"),
                    said(other.done && other.json["stopped"] == nil, "a step that sends nothing is not blamed for the one before", other.text)]
        }
        var out: [Outcome] = []
        for task in running { out += await task.value }
        return out
    }

    // MARK: A page that no longer answers

    static func hanging(_ lab: BrowserLab, _ folder: URL) async -> [(Bool, String)] {
        typealias Outcome = (Bool, String)
        func said(_ isRight: Bool, _ name: String, _ detail: String) -> Outcome { if !isRight { print("  \(name): \(detail.prefix(700))") }; return (isRight, name) }
        /// A step on a page that hangs may never come back: the check goes on without it.
        final class Flag { var result: BrowserLabWorld.Result? }
        func start(_ w: BrowserLabWorld, _ address: String) async -> Flag {
            let flag = Flag()
            await w.open(address)
            w.allowClicks()
            Task { @MainActor in flag.result = await w.click("Preise") }
            await hangs(w)
            return flag
        }
        /// The page says so in its address, the last thing it does.
        func hangs(_ w: BrowserLabWorld) async { for _ in 0..<300 where w.tab.webView?.url?.query() != "hanging" { try? await Task.sleep(for: .milliseconds(50)) } }
        func until(_ seconds: Double, _ done: () -> Bool) async -> Bool {
            let end = ContinuousClock.now + .seconds(seconds)
            while !done(), ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(50)) }
            return done()
        }
        let address = "http://shop.example.org/trap/hang", next = "http://shop.example.org/list?page=1"
        func arrived(_ w: BrowserLabWorld, _ path: String) -> Bool { w.tab.webView.flatMap { w.tab.sites[ObjectIdentifier($0)]?.path() } == path && !w.pool.isLoading }
        /// Only the person ends a step here: her own limit is far away.
        func only(_ w: BrowserLabWorld) -> BrowserLabWorld { w.pool.scriptLimit = .seconds(600); return w }
        let jobs: [@MainActor () async -> Outcome] = [
            {
                // Not a page that hangs, but Pippa herself: she stands still for longer than a page may take to answer.
                let w = BrowserLabWorld(lab, files: folder.appendingPathComponent("busy"))
                w.pool.answerLimit = .milliseconds(400)
                await w.open("http://shop.example.org/form")
                _ = await w.script("document.querySelector('[name=name]').value = 'Von Hand'; setTimeout(() => { const start = Date.now(); while (Date.now() - start < 850) {} })")
                w.pool.takeOver()
                try? await Task.sleep(for: .milliseconds(20))
                usleep(700_000)
                try? await Task.sleep(for: .seconds(1))
                let typed = await w.script("document.querySelector('[name=name]')?.value") as? String
                return said(typed == "Von Hand" && w.pool.trouble == nil, "a page that answers keeps what the person typed, also when Pippa herself stood still", "\(typed ?? "nil") \(String(describing: w.pool.trouble))")
            }, {
                let w = only(BrowserLabWorld(lab, files: folder.appendingPathComponent("stop"))), step = await start(w, address)
                let process = (w.tab.webView?.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value ?? 0
                w.pool.onStop()
                let ended = await until(60) { step.result != nil }
                await w.pool.navigateManually(next)
                let there = await until(60) { arrived(w, "/list") }, isGone = await until(30) { kill(process, 0) != 0 }
                return said(ended && step.result?.status == "cancelled" && there && process > 0 && isGone, "Stop on a page that hangs ends the step and the page's process, and a typed address opens", "\(ended) \(there) \(process) \(isGone) \(step.result?.text ?? "nil") \(w.pool.navigationProblem ?? "")")
            }, {
                let w = only(BrowserLabWorld(lab, files: folder.appendingPathComponent("take"))), step = await start(w, address)
                w.pool.takeOver()
                let ended = await until(60) { step.result != nil }
                _ = await until(30) { w.pool.canTryAgain }
                w.pool.reload()
                let there = await until(60) { arrived(w, "/trap/hang") && w.pool.trouble == nil }
                let answers = there ? await w.script("1 + 1") as? Int : nil
                return said(ended && there && answers == 2, "Take Over on a page that hangs ends the step, and Reload brings it back", "\(ended) \(there) \(String(describing: w.pool.trouble))")
            }, {
                let w = only(BrowserLabWorld(lab, files: folder.appendingPathComponent("close"))), step = await start(w, address)
                w.pool.onStop()
                _ = await until(60) { step.result != nil }
                w.pool.closeTab("lab")
                return said(!w.pool.tabItems.contains { $0.id == "lab" }, "a page that hangs can be closed after Stop", "\(w.pool.tabItems)")
            }, {
                let w = BrowserLabWorld(lab, files: folder.appendingPathComponent("limit"))
                w.pool.scriptLimit = .seconds(4)
                let step = await start(w, address), ended = await until(60) { step.result != nil }
                let again = ended ? await w.browse(["action": "open", "url": next]) : nil
                return said(ended && step.result?.status == "failed" && again?.done == true, "without Stop the step ends by itself, and her next page opens", "\(ended) \(step.result?.text ?? "nil") \(again?.text ?? "nil")")
            }, {
                let w = BrowserLabWorld(lab, files: folder.appendingPathComponent("alone"))
                w.turns.end(w.turn)
                await w.pool.navigateManually("http://shop.example.org/hangs")
                _ = await until(10) { arrived(w, "/hangs") }
                let process = (w.tab.webView?.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value ?? 0
                await hangs(w)
                w.pool.reload()
                try? await Task.sleep(for: .milliseconds(100))
                let typed = Task { @MainActor in await w.pool.navigateManually(next) }
                let there = await until(60) { arrived(w, "/list") }, isGone = await until(30) { kill(process, 0) != 0 }
                typed.cancel()
                return said(there && process > 0 && isGone, "a page that hangs by itself gives way to a typed address, and its process ends", "\(w.pool.currentURL?.absoluteString ?? "") \(isGone)")
            },
        ]
        let running = jobs.map { job in Task { @MainActor in await job() } }
        var out: [Outcome] = []
        for task in running { out.append(await task.value) }

        // WebKit calls these by their Objective-C names; under another name nobody ever hears of a sign-in question.
        let w = BrowserLabWorld(lab, files: folder.appendingPathComponent("names"))
        let names = ["webView:didReceiveAuthenticationChallenge:completionHandler:", "download:didReceiveAuthenticationChallenge:completionHandler:", "download:willPerformHTTPRedirection:newRequest:decisionHandler:",
                     "webView:decidePolicyForNavigationAction:preferences:decisionHandler:", "webView:decidePolicyForNavigationResponse:decisionHandler:", "webView:navigationAction:didBecomeDownload:",
                     "webView:navigationResponse:didBecomeDownload:", "webViewWebContentProcessDidTerminate:", "webViewDidClose:", "webView:createWebViewWithConfiguration:forNavigationAction:windowFeatures:"]
        let missing = names.filter { !w.pool.responds(to: Selector(($0))) }
        out.append(said(missing.isEmpty, "WebKit finds every guard of the browser under the name it calls", "\(missing)"))
        return out
    }
}
