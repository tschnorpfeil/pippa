import Foundation
import PippaCore
import WebKit

/// Waiting until a page is quiet, scrolling, what a page may still do after a covered click, and pages that hang.
extension WKBrowserSession {
    // MARK: Until the page is quiet

    struct Pulse: Equatable { var changes: Int, isBusy: Bool, page: URL? }

    /// `nil` while the page is between two documents.
    func pulse(_ view: WKWebView) async -> Pulse? {
        guard let raw = await ask(view, BrowserPageScripts.pulse), let changes = raw["n"] as? Int else { return nil }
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
        guard !tab.isHalted, tab.hold?.wantsAway != true else { return sync(tab) }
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
        let reply = await ask(view, BrowserPageScripts.scroll, arguments)
        if reply?["error"] as? String == "stale" { throw BrowserError.staleRef }
        guard reply?["ok"] as? Bool == true else { throw BrowserError.failed }
        await quiet(tab, since: start, first: .milliseconds(reply?["moved"] as? Bool == true ? 900 : 150), limit: .seconds(4))
        if tab.isHalted { throw BrowserError.takenOver }
        return view
    }

    func onScreen(_ view: WKWebView) async -> BrowserView? {
        let raw = await ask(view, BrowserPageScripts.view, ["limit": 4000])
        guard let text = raw?["text"] as? String else { return nil }
        return BrowserView(text: text, atEnd: raw?["atEnd"] as? Bool ?? true)
    }

    static func facts(_ raw: [String: Any]) -> BrowserElementFacts {
        BrowserElementFacts(control: (raw["control"] as? String).flatMap(BrowserElementFacts.Control.init), inForm: raw["inForm"] as? Bool ?? true,
                            opensWindow: raw["opensWindow"] as? Bool ?? true, downloads: raw["downloads"] as? Bool ?? true,
                            sendsTo: raw["sendsTo"] as? String, inView: raw["inView"] as? Bool ?? false)
    }

    // MARK: Read only

    /// A page after a covered click. No clock, card or answer ends it (the header of PippaMCPBrowser.swift says what does).
    struct Hold {
        /// The page and a window it opened: together they are one, and it takes both to be gone.
        var views: Set<ObjectIdentifier>
        /// The page wanted a window, another site or a file.
        var wantsAway = false
        /// The page wanted to load or send something, since the last covered click.
        var unsent: BrowserUnsent?
        /// Where to, and whether it wanted that once more by itself while a card asked about it.
        var stopped: Set<URL> = []
        var isAsked = false, triesAgain = false

        mutating func stop(_ what: BrowserUnsent, _ url: URL) {
            unsent = unsent ?? what
            if !stopped.insert(url).inserted, isAsked { triesAgain = true }
        }
    }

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

    /// From this covered click on the page can only read.
    func hold(_ tab: Tab) {
        guard let holdRules else { return }
        if tab.hold == nil {
            tab.hold = Hold(views: Set([tab.webView, tab.popupWebView].compactMap { $0.map(ObjectIdentifier.init) }))
            for content in contents(of: tab) { content.add(holdRules) }
        }
        tab.hold?.unsent = nil
    }

    /// The person's own hand in the page, a yes on a card for it, or no page any more.
    func free(_ tab: Tab) {
        guard tab.hold != nil else { return }
        tab.hold = nil
        if let holdRules { for content in contents(of: tab) { content.remove(holdRules) } }
    }

    /// What a page that can only read may load by itself: pages of its own site, without a form, a window or a file. Frames
    /// of other sites live their own life, as they do without a click, but no frame sends a form.
    func holds(_ action: WKNavigationAction, to url: URL, in tab: Tab, view: WKWebView) -> Bool {
        guard tab.hold != nil else { return true }
        let isPage = action.targetFrame?.isMainFrame == true, way = action.navigationType
        let sends = [.formSubmitted, .formResubmitted].contains(way) || (action.request.httpMethod ?? "GET").uppercased() != "GET"
        // The person or Pippa leaves the page. Going back or loading again may bring back what a form once brought.
        if isPage, let leaves = tab.leaves, leaves == .other ? way == .other && !sends : way == leaves || way == .formResubmitted { return true }
        if sends { tab.hold?.stop(.form, url); return false }
        if action.targetFrame != nil, !action.shouldPerformDownload,
           !isPage || tab.sites[ObjectIdentifier(view)].map({ PippaMCPBrowserTool.staysCovered(url, from: $0) }) == true { return true }
        tab.hold?.wantsAway = true
        return false
    }

    /// WebKit tells its delegate what a content rule blocked, by address only. The method is not in its public headers; if
    /// it ever goes, the block stays and only the question after it is missing.
    @objc(_webView:contentRuleListWithIdentifier:performedAction:forURL:)
    func webView(_ webView: WKWebView, contentRuleList identifier: String, performed action: NSObject, for url: URL) {
        guard identifier == Self.holdRuleName, let tab = tab(of: webView) else { return }
        if tab.hold != nil { tab.hold?.stop(.script, url) }
        else if tab.reloadsAfterHold {
            // The next page asked for something before the block was gone.
            tab.reloadsAfterHold = false
            tab.awaitingViews.insert(ObjectIdentifier(webView))
            webView.reload()
        }
    }

    /// A step the page was stopped at, once more after a yes. A page in which nobody typed or acted is loaded anew first: it
    /// knows nothing of the first click, so a menu opens instead of closing, and what the old page still had planned is gone
    /// with it. Otherwise the block goes and the step is done again, but not when the page tries by itself: that would send
    /// twice. A page that tries for the first time after the yes cannot be told from one that never does.
    func again(_ step: BrowserAction, in tab: Tab) async throws {
        guard let view = tab.shownView, let url = Self.pageURL(view), let hold = tab.hold else { return try await act(step, in: tab) }
        let viewID = ObjectIdentifier(view), old = tab.latestSnapshot
        guard let old, step.snapshotId == old.snapshotId else { throw BrowserError.staleRef }
        if let page = tab.pages[viewID], !page.isTouched, !page.isPosted, !PippaMCPBrowserTool.acts(url),
           step.ref == nil || BrowserElementRef.same(as: step.ref!, of: old.refs, in: page.first ?? []) != nil {
            tab.blockedNavigation = false; tab.declinedNavigation = false; tab.navigationFailed = false
            tab.awaitingViews.insert(viewID)
            view.reload()
            await settle(tab, after: .milliseconds(150), timeout: .seconds(15))
            if tab.isHalted { throw BrowserError.takenOver }
            if tab.declinedNavigation { throw BrowserError.declinedNavigation }
            guard tab.hold == nil, !tab.navigationFailed else { throw BrowserError.failed }
            let fresh = try await capture(tab)
            guard let ref = step.ref else { return try await act(.press(.escape, ref: nil, snapshotId: fresh.snapshotId), in: tab) }
            guard let same = BrowserElementRef.same(as: ref, of: old.refs, in: fresh.refs) else { throw BrowserError.elementGone }
            return try await act(step.on(same.ref, of: fresh.snapshotId), in: tab)
        }
        let start = await pulse(view)
        free(tab)
        guard hold.triesAgain else { return try await act(step, in: tab) }
        tab.latestSnapshot = nil
        await settle(tab, since: start, expects: true)
    }

    // MARK: Scripts, and pages that do not answer

    /// The answer of a page to one script, or the end of waiting for it.
    @MainActor
    final class Reply {
        private var waiting: CheckedContinuation<Void, Never>?
        private(set) var value: [String: Any]?
        private(set) var isIn = false, isOver = false

        func wait(_ start: () -> Void) async { await withCheckedContinuation { waiting = $0; start() } }
        func came(_ answer: [String: Any]?) { guard !isOver else { return }; value = answer; isIn = true; end() }
        func end() { isOver = true; waiting?.resume(); waiting = nil }
    }

    /// Every script of Pippa's goes through here. `nil`: the page answered with nothing, or not in time. Then it hangs, and it
    /// has to make way.
    func ask(_ view: WKWebView, _ script: String, _ arguments: [String: Any] = [:]) async -> [String: Any]? {
        let reply = await reply(of: view, script, arguments, within: scriptLimit)
        if !reply.isIn, let tab = tab(of: view) { giveUp(tab) }
        return reply.value
    }

    private func reply(of view: WKWebView, _ script: String, _ arguments: [String: Any], within limit: Duration) async -> Reply {
        let reply = Reply(), tab = tab(of: view), id = UUID()
        tab?.replies[id] = reply
        // In small steps: the time Pippa herself stands still does not count against the page, nor does the time this Mac sleeps.
        let clock = Task { @MainActor in
            for _ in 0..<20 where !Task.isCancelled { try? await Task.sleep(for: limit / 20, clock: .suspending) }
            reply.end()
        }
        await reply.wait {
            view.callAsyncJavaScript(script, arguments: arguments, in: nil, in: world) { result in reply.came((try? result.get()) as? [String: Any]) }
        }
        clock.cancel()
        tab?.replies[id] = nil
        return reply
    }

    func answers(_ view: WKWebView) async -> Bool { await reply(of: view, "return {}", [:], within: answerLimit).isIn }

    /// After Stop, Take Over and the person's own buttons: whoever wants the page gets one that works.
    func makeWay(_ tab: Tab) async {
        guard let view = tab.shownView, !(await answers(view)), tab.shownView === view else { return }
        giveUp(tab)
    }

    /// The page's view goes, with every step that waits for it. A new one loads the address when somebody asks for it.
    private func giveUp(_ tab: Tab) {
        guard tab.webView != nil else { return }
        let replies = tab.replies.values
        // Without its view the page would go on turning in a process of its own. WebKit has no public word for ending it.
        let end = Selector(("_killWebContentProcessAndResetState"))
        for view in [tab.webView, tab.popupWebView] { if let view, view.responds(to: end) { view.perform(end) } }
        evict(tab)
        for reply in replies { reply.end() }
        tab.failedURL = tab.lastURL
        tab.trouble = .stopped
        tab.navigationProblem = BrowserTrouble.stopped.text
        publish()
    }
}

extension BrowserAction {
    /// The one element a click or a key is about.
    var ref: String? {
        switch self {
        case .click(let ref, _): ref
        case .press(_, let ref, _): ref
        default: nil
        }
    }

    func on(_ ref: String, of snapshotId: String) -> BrowserAction {
        if case .press(let key, _, _) = self { .press(key, ref: ref, snapshotId: snapshotId) } else { .click(ref: ref, snapshotId: snapshotId) }
    }
}
