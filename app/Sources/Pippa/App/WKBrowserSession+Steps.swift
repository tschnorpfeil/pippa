import Foundation
import PippaCore
import WebKit

/// Waiting until a page is quiet, scrolling, and what the yes for a whole site holds back.
extension WKBrowserSession {
    // MARK: Until the page is quiet

    struct Pulse: Equatable { var changes: Int, isBusy: Bool, page: URL? }

    /// `nil` while the page is between two documents.
    func pulse(_ view: WKWebView) async -> Pulse? {
        guard let raw = try? await view.callAsyncJavaScript(BrowserPageScripts.pulse, arguments: [:], in: nil, contentWorld: world) as? [String: Any],
              let changes = raw["n"] as? Int else { return nil }
        return Pulse(changes: changes, isBusy: raw["busy"] as? Bool ?? false, page: view.url)
    }

    /// Waits for a first change, at most `first`, and then until nothing has changed for a while, at most `limit` in all.
    /// `start`: how the page was before the step, when something may have changed already.
    func quiet(_ tab: Tab, since start: Pulse? = nil, first: Duration, limit: Duration) async {
        guard let view = tab.shownView else { return }
        let clock = ContinuousClock.now, still = Duration.milliseconds(350)
        var last: Pulse?
        if let start { last = start } else { last = await pulse(view) }
        var changed = false, since = ContinuousClock.now
        while !Task.isCancelled, !tab.isHalted, tab.shownView === view {
            try? await Task.sleep(for: .milliseconds(80))
            let now = await pulse(view), time = ContinuousClock.now
            if now == nil || now?.changes != last?.changes || now?.page != last?.page || now?.isBusy == true {
                changed = true
                since = time
                last = now
            }
            if time - clock >= limit { return }
            if changed ? time - since >= still : time - clock >= first { return }
        }
    }

    /// After a step: confirmations, new pages and windows first, then what the page's own scripts still draw.
    /// `expects`: the step usually changes something a moment later.
    func settle(_ tab: Tab, since start: Pulse?, expects: Bool) async {
        try? await Task.sleep(for: .milliseconds(expects ? 120 : 60))
        await drainPending(tab, timeout: .seconds(10))
        guard !tab.isHalted, !tab.brokeHold else { return sync(tab) }
        // In a new document there is no "before" to compare with.
        let isSame = start != nil && tab.shownView?.url == start?.page
        await quiet(tab, since: isSame ? start : nil, first: .milliseconds(expects ? 1300 : 250), limit: .seconds(3))
        await drainPending(tab, timeout: .seconds(10))
        sync(tab)
    }

    // MARK: Scrolling

    /// Returns the view that scrolled, once what it loads has arrived.
    func scroll(_ tab: Tab, _ to: BrowserScroll, ref: String?, snapshotId: String?) async throws -> WKWebView {
        guard let view = tab.shownView, Self.pageURL(view) != nil else { throw BrowserError.nothingOpen }
        let start = await pulse(view)
        let arguments: [String: Any] = ["to": to.rawValue, "ref": ref ?? "", "snapshotId": snapshotId ?? ""]
        let reply = try? await view.callAsyncJavaScript(BrowserPageScripts.scroll, arguments: arguments, in: nil, contentWorld: world) as? [String: Any]
        if reply?["error"] as? String == "stale" { throw BrowserError.staleRef }
        guard reply?["ok"] as? Bool == true else { throw BrowserError.failed }
        await quiet(tab, since: start, first: .milliseconds(reply?["moved"] as? Bool == true ? 900 : 150), limit: .seconds(4))
        if tab.isHalted { throw BrowserError.takenOver }
        return view
    }

    func onScreen(_ view: WKWebView) async -> BrowserView? {
        let raw = try? await view.callAsyncJavaScript(BrowserPageScripts.view, arguments: ["limit": 4000], in: nil, contentWorld: world) as? [String: Any]
        guard let text = raw?["text"] as? String else { return nil }
        return BrowserView(text: text, atEnd: raw?["atEnd"] as? Bool ?? true)
    }

    static func facts(_ raw: [String: Any]) -> BrowserElementFacts {
        BrowserElementFacts(control: (raw["control"] as? String).flatMap(BrowserElementFacts.Control.init), inForm: raw["inForm"] as? Bool ?? true,
                            opensWindow: raw["opensWindow"] as? Bool ?? true, downloads: raw["downloads"] as? Bool ?? true,
                            sendsTo: raw["sendsTo"] as? String, inView: raw["inView"] as? Bool ?? false)
    }

    // MARK: What the yes for a site holds back

    /// Everything a script can load or send by itself: `fetch`, old requests, beacons, pings, event streams, new sockets,
    /// also from workers and in every frame. Pictures, styles, scripts and pages still load; those can only be read.
    /// Not by method: `request-method` in a rule means the method the page was loaded with (WebKit in macOS 27.2).
    static let holdRuleJSON = #"[{"trigger":{"url-filter":".*","resource-type":["raw","fetch","ping","websocket","other"]},"action":{"type":"block"}}]"#
    static let holdRuleName = "PippaBrowserHold"

    func installHoldRules() async throws {
        guard holdRules == nil else { return }
        let list = try await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: Self.holdRuleName, encodedContentRuleList: Self.holdRuleJSON)
        guard let list else { throw BrowserError.failed }
        holdRules = holdRules ?? list
    }

    func contents(of tab: Tab) -> [WKUserContentController] {
        [tab.webView, tab.popupWebView].compactMap { $0?.configuration.userContentController }.reduce(into: []) { found, next in
            if !found.contains(where: { $0 === next }) { found.append(next) }
        }
    }

    /// From here until the step is over (`stepEnded`), the page can only show what it has and read.
    func hold(_ tab: Tab) {
        guard !tab.isHeld, let holdRules else { return }
        tab.isHeld = true
        for content in contents(of: tab) { content.add(holdRules) }
    }

    /// Over with the step, with another page, with the answer and with everything the person does in the browser.
    func endHold(in tab: Tab) {
        guard tab.isHeld else { return }
        tab.isHeld = false
        if let holdRules { for content in contents(of: tab) { content.remove(holdRules) } }
    }

    /// While a covered click runs: only pages of the same site may load, without a form, a window or a file. Frames of
    /// other sites live their own life, as they do without a click, but no frame sends a form.
    func holds(_ action: WKNavigationAction, to url: URL, in tab: Tab, view: WKWebView) -> Bool {
        guard tab.isHeld else { return true }
        if [.formSubmitted, .formResubmitted].contains(action.navigationType) || (action.request.httpMethod ?? "GET").uppercased() != "GET" {
            tab.unsent = .form
            return false
        }
        var isAllowed = action.targetFrame != nil && !action.shouldPerformDownload
        if isAllowed, action.targetFrame?.isMainFrame == true {
            isAllowed = tab.sites[ObjectIdentifier(view)].map { PippaMCPBrowserTool.staysCovered(url, from: $0) } ?? false
        }
        if !isAllowed { tab.brokeHold = true }
        return isAllowed
    }

    /// WebKit tells its delegate what a content rule blocked, by address only. The method is not in its public headers; if
    /// it ever goes, the block stays and only the question after it is missing.
    @objc(_webView:contentRuleListWithIdentifier:performedAction:forURL:)
    func webView(_ webView: WKWebView, contentRuleList identifier: String, performed action: NSObject, for url: URL) {
        guard identifier == Self.holdRuleName, let tab = tab(of: webView), tab.modelActions > 0 else { return }
        if tab.isHeld { tab.unsent = tab.unsent ?? .script }
        else if tab.reloadsAfterHold {
            // The step led to another page of the site, and that page asked for something before the block was gone.
            tab.reloadsAfterHold = false
            tab.awaitingViews.insert(ObjectIdentifier(webView))
            webView.reload()
        }
    }
}
