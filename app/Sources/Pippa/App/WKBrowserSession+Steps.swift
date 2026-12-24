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
                            sendsTo: raw["sendsTo"] as? String, searches: raw["searches"] as? Bool ?? false, inView: raw["inView"] as? Bool ?? false)
    }

    // MARK: Read only

    /// A page after a covered click. No clock, card or answer ends it (the header of PippaMCPBrowser.swift says what does).
    struct Hold {
        var rules: WKContentRuleList
        /// The page and a window it opened: together they are one, and it takes both to be gone.
        var views: Set<ObjectIdentifier> = []
        /// A step with a yes of its own runs: the block makes way for it.
        var isLifted = false
        /// The page wanted a window, another site or a file.
        var wantsAway = false
        /// The page wanted to load or send something, since the last covered step.
        var unsent: BrowserUnsent?
        /// The step that is to blame for what the page wants now, and where to each step wanted, by address.
        var step: BrowserMoment.Step
        var wanted: [BrowserMoment.Step: Set<URL>] = [:]
        /// The step a card asks about, and whether the page wanted the same once more by itself meanwhile.
        var asked: BrowserMoment.Step?
        var triesAgain = false

        mutating func stop(_ what: BrowserUnsent, _ url: URL) {
            unsent = unsent ?? what
            if !wanted[step, default: []].insert(url).inserted, asked != nil { triesAgain = true }
        }
    }

    /// Everything a script can load or send by itself: `fetch`, old requests, beacons, pings, event streams, new sockets,
    /// also from workers and in every frame. Pictures, styles, scripts and pages still load; those can only be read.
    /// Not by method: `request-method` in a rule means the method the page was loaded with (WebKit in macOS 27.2).
    private static let sending: [String: Any] = ["resource-type": ["raw", "fetch", "ping", "websocket", "other"]]

    /// The same rules under several names: a page that came without one of them (`exempt`) can still be held by another.
    static let holdNames = (1...4).map { "PippaBrowserHold\($0)" }

    func installHoldRules() async throws {
        while holdRules.count < Self.holdNames.count { holdRules.append(try await Self.rules(Self.holdNames[holdRules.count], [Self.sending.merging(["url-filter": ".*"]) { $1 }])) }
    }

    private static func rules(_ name: String, _ triggers: [[String: Any]]) async throws -> WKContentRuleList {
        let raw = try JSONSerialization.data(withJSONObject: triggers.map { ["trigger": $0, "action": ["type": "block"]] })
        guard let list = try await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: name, encodedContentRuleList: String(decoding: raw, as: UTF8.self)) else { throw BrowserError.failed }
        return list
    }

    func contents(of tab: Tab) -> [WKUserContentController] {
        [tab.webView, tab.popupWebView].compactMap { $0?.configuration.userContentController }.reduce(into: []) { found, next in
            if !found.contains(where: { $0 === next }) { found.append(next) }
        }
    }

    /// From this covered step on the page can only read.
    func hold(_ tab: Tab, for step: BrowserAction) throws {
        let past = Set((Array(tab.exempt.values) + Array(tab.comingExempt.values)).joined()), old = tab.hold?.rules
        guard let rules = holdRules.first(where: { !past.contains($0.identifier) }) else { throw BrowserError.leftSite }
        if old !== rules { for content in contents(of: tab) { content.add(rules); if let old { content.remove(old) } } }
        let words = Self.words(step, in: tab.latestSnapshot)
        var hold = tab.hold ?? Hold(rules: rules, step: words)
        hold.rules = rules; hold.step = words; hold.unsent = nil
        hold.views = Set([tab.webView, tab.popupWebView].compactMap { $0.map(ObjectIdentifier.init) })
        tab.hold = hold
    }

    /// The person's own hand in the page, or no page any more. `all`: not what they said no to; that stays shut.
    func free(_ tab: Tab, all: Bool = true) {
        if let rules = tab.hold?.rules { for content in contents(of: tab) { content.remove(rules) } }
        tab.hold = nil
        guard all else { return }
        if let rules = tab.shutRules { for content in contents(of: tab) { content.remove(rules) } }
        tab.refused = []; tab.shut = []; tab.shutRules = nil
    }

    /// Shuts these addresses by themselves, whatever stands behind their `?`.
    private func shut(_ addresses: Set<URL>, in tab: Tab) async throws {
        guard addresses != tab.shut else { return }
        let old = tab.shutRules
        var rules: WKContentRuleList?
        if !addresses.isEmpty {
            let name = "PippaBrowserShut-" + UUID().uuidString
            rules = try await Self.rules(name, addresses.map { Self.sending.merging(["url-filter": "^" + NSRegularExpression.escapedPattern(for: $0.absoluteString) + "([?#].*)?$"]) { $1 } })
            WKContentRuleListStore.default().removeContentRuleList(forIdentifier: name) { _ in }
        }
        for content in contents(of: tab) { if let rules { content.add(rules) }; if let old { content.remove(old) } }
        tab.shut = addresses; tab.shutRules = rules
    }

    private static func address(_ url: URL) -> URL {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: true)
        parts?.query = nil; parts?.fragment = nil
        return parts?.url ?? url
    }

    /// Does a step the person said yes to. The block makes way for this one step: what the page was stopped at before stays shut,
    /// and after the step the page can only read again.
    func lifted(_ tab: Tab, _ step: () async throws -> Void) async throws {
        guard let hold = tab.hold else { return try await step() }
        try await shut(hold.wanted.values.reduce(into: tab.refused) { $0.formUnion($1) }, in: tab)
        if tab.isHalted { throw BrowserError.takenOver }
        guard tab.hold != nil else { return try await step() }
        tab.hold?.isLifted = true
        tab.hold?.unsent = nil
        for content in contents(of: tab) { content.remove(hold.rules) }
        defer {
            if let rules = tab.hold?.rules { tab.hold?.isLifted = false; for content in contents(of: tab) { content.add(rules) } }
        }
        try await step()
    }

    /// "Allow on … for This Answer": the page is no longer held. What the person said no to stays shut.
    func freed(_ tab: Tab) async throws {
        try await shut(tab.refused, in: tab)
        if tab.isHalted { throw BrowserError.takenOver }
        free(tab, all: false)
    }

    /// The step the page was stopped at, once more after a yes on its card; `stays`: with the yes for the answer. The page is not
    /// loaded anew for it: an address is loaded once for one yes. A menu that is open is closed first, still held, so that it
    /// opens again with what it wanted to load. When the page tries by itself the step is not done again: that would send twice.
    func again(_ step: BrowserAction, in tab: Tab, stays: Bool) async throws {
        guard let view = tab.shownView, let hold = tab.hold else { return try await act(step, in: tab) }
        let words = Self.words(step, in: tab.latestSnapshot), start = await pulse(view)
        tab.refused.subtract(hold.wanted[words] ?? [])
        tab.hold?.wanted[words] = nil
        if !hold.triesAgain, case .click(let ref, let id) = step,
           await ask(view, "return { isOpen: window.__pippaRefs?.get(ref)?.getAttribute('aria-expanded') === 'true' }", ["ref": ref])?["isOpen"] as? Bool == true, id != nil {
            try await act(step, in: tab)
            tab.hold?.wanted[words] = nil
        }
        func onceMore() async throws {
            guard hold.triesAgain else { return try await act(step, in: tab) }
            tab.latestSnapshot = nil
            await settle(tab, since: start, expects: true)
        }
        guard stays else { return try await lifted(tab, onceMore) }
        try await freed(tab)
        try await onceMore()
    }

    /// The next page comes without the rules of the one it replaces, from its first request on, while the old page stays under
    /// them to its end. WebKit has no public word for it. Without it the rules go when the page is there, and what it asked for
    /// before that is missing; it is not loaded a second time.
    func exempt(_ preferences: WKWebpagePreferences, for view: ObjectIdentifier, in tab: Tab) {
        let names = Set([tab.hold?.rules, tab.shutRules].compactMap { $0?.identifier })
        let selector = NSSelectorFromString("_setContentRuleListsEnabled:exceptions:")
        guard preferences.responds(to: selector), let method = preferences.method(for: selector) else { return }
        tab.comingExempt[view] = names
        guard !names.isEmpty else { return }
        unsafeBitCast(method, to: (@convention(c) (AnyObject, Selector, Bool, NSSet) -> Void).self)(preferences, selector, true, names as NSSet)
    }

    /// Ways past the block, or to something outside the page that is not blocked: calls (WebRTC), WebTransport, and workers that
    /// other pages of a site share. Pages do without them, as many browsers do. A page that is left is gone for good: kept in
    /// memory, it would come back with what it had planned.
    static func shutSideDoors(_ preferences: WKPreferences) {
        typealias Switch = @convention(c) (AnyObject, Selector, Bool) -> Void
        let cache = NSSelectorFromString("_setUsesPageCache:"), one = NSSelectorFromString("_setEnabled:forFeature:"), all = NSSelectorFromString("_features")
        if preferences.responds(to: cache), let method = preferences.method(for: cache) { unsafeBitCast(method, to: Switch.self)(preferences, cache, false) }
        guard WKPreferences.responds(to: all), preferences.responds(to: one), let method = preferences.method(for: one) else { return }
        for case let feature as NSObject in WKPreferences.perform(all)?.takeUnretainedValue() as? [Any] ?? []
        where ["PeerConnectionEnabled", "WebTransportEnabled", "SharedWorkerEnabled", "ServiceWorkersEnabled"].contains(feature.value(forKey: "key") as? String) {
            unsafeBitCast(method, to: (@convention(c) (AnyObject, Selector, Bool, AnyObject) -> Void).self)(preferences, one, false, feature)
        }
    }

    /// What a page that can only read may load by itself: pages of its own site, without a form, a window or a file. Frames
    /// of other sites live their own life, as they do without a click, but no frame sends a form.
    func holds(_ action: WKNavigationAction, to url: URL, in tab: Tab, view: WKWebView) -> Bool {
        let isPage = action.targetFrame?.isMainFrame == true, way = action.navigationType
        let sends = [.formSubmitted, .formResubmitted].contains(way) || (action.request.httpMethod ?? "GET").uppercased() != "GET"
        // The person or Pippa leaves the page. Going back or loading again may bring back what a form once brought.
        if isPage, let leaves = tab.leaves, leaves == .other ? way == .other && !sends : way == leaves || way == .formResubmitted { return true }
        if sends, tab.shut.contains(Self.address(url)) { return false }
        guard tab.isHeld else { return true }
        if sends { tab.hold?.stop(.form, Self.address(url)); publish(); return false }
        if action.targetFrame != nil, !action.shouldPerformDownload,
           !isPage || tab.sites[ObjectIdentifier(view)].map({ PippaMCPBrowserTool.staysCovered(url, from: $0) }) == true { return true }
        tab.hold?.wantsAway = true
        return false
    }

    /// WebKit tells its delegate what a content rule blocked, by address only. The method is not in its public headers; if
    /// it ever goes, the block stays and only the question after it is missing.
    @objc(_webView:contentRuleListWithIdentifier:performedAction:forURL:)
    func webView(_ webView: WKWebView, contentRuleList identifier: String, performed action: NSObject, for url: URL) {
        guard Self.holdNames.contains(identifier), let tab = tab(of: webView), tab.isHeld else { return }
        tab.hold?.stop(.script, Self.address(url))
        publish()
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

    /// Every script of Pippa's goes through here. `nil`: the page answered with nothing, or not in time. The step ends then, the
    /// page stays.
    func ask(_ view: WKWebView, _ script: String, _ arguments: [String: Any] = [:]) async -> [String: Any]? {
        // After Stop and Take Over no step asks the page anything more: it would wait for a page that is busy.
        if tab(of: view)?.isHalted == true { return nil }
        let reply = await reply(of: view, script, arguments, within: scriptLimit)
        if !reply.isIn, let tab = tab(of: view), !tab.isHalted { tab.isStuck = true; publish() }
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
            view.callAsyncJavaScript(script, arguments: arguments, in: nil, in: world) { [weak self] result in
                reply.came((try? result.get()) as? [String: Any])
                // It answers, however late: it was only busy.
                if let tab, tab.isStuck, tab.shownView === view { tab.isStuck = false; self?.publish() }
            }
        }
        clock.cancel()
        tab?.replies[id] = nil
        return reply
    }

    func answers(_ view: WKWebView) async -> Bool { await reply(of: view, "return {}", [:], within: answerLimit).isIn }

    /// After Stop and Take Over: a page that does not answer says so, with the way to end it. It may only be busy, so it stays.
    func check(_ tab: Tab) async {
        guard let view = tab.shownView, !(await answers(view)) else { return }
        // Closed meanwhile: nobody can end it any more.
        guard tab.shownView === view else { return end(view) }
        tab.isStuck = true
        publish()
    }

    /// The person or Pippa goes elsewhere, and a page that does not answer lets nobody out: it ends.
    func makeWay(_ tab: Tab) async {
        guard let view = tab.shownView, !(await answers(view)), tab.shownView === view else { return }
        giveUp(tab)
    }

    /// The person's button beside a page that does not answer.
    func endPage() { if let tab = tabs[displayedKey] { giveUp(tab) } }

    /// The page's view goes, with every step that waits for it. A new one loads the address when somebody asks for it.
    private func giveUp(_ tab: Tab) {
        guard tab.webView != nil else { return }
        let replies = tab.replies.values
        for case let view? in [tab.webView, tab.popupWebView] { end(view) }
        evict(tab)
        for reply in replies { reply.end() }
        tab.failedURL = tab.lastURL
        tab.trouble = .stopped
        tab.navigationProblem = BrowserTrouble.stopped.text
        publish()
    }

    /// Without its view a page that hangs would go on turning in a process of its own. WebKit has no public word for ending it.
    private func end(_ view: WKWebView) {
        let end = Selector(("_killWebContentProcessAndResetState"))
        if view.responds(to: end) { view.perform(end) }
    }
}

extension WKBrowserSession.Tab {
    /// The page can only read now.
    var isHeld: Bool { hold.map { !$0.isLifted } ?? false }
}
