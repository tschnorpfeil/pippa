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
        while !Task.isCancelled, tab.hand != .persons, tab.shownView === view {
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
        guard tab.hand != .persons, !tab.brokeHold else { return sync(tab) }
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
        if tab.hand == .persons { throw BrowserError.takenOver }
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

    /// While her last step was a covered click: only pages of the same site may load, without a form, a window or a file.
    /// Frames of other sites live their own life, as they do without a click.
    func holds(_ action: WKNavigationAction, to url: URL, in tab: Tab, view: WKWebView) -> Bool {
        guard tab.isHeld else { return true }
        let toPage = action.targetFrame?.isMainFrame ?? true
        let sends = [.formSubmitted, .formResubmitted].contains(action.navigationType) || (action.request.httpMethod ?? "GET").uppercased() != "GET"
        var isAllowed = action.targetFrame != nil && !action.shouldPerformDownload
        if sends, toPage || action.sourceFrame.isMainFrame { isAllowed = false }
        if toPage, isAllowed {
            isAllowed = tab.sites[ObjectIdentifier(view)].map { PippaMCPBrowserTool.staysCovered(url, from: $0) } ?? false
        }
        if !isAllowed { breakHold(in: tab) }
        return isAllowed
    }

    func breakHold(in tab: Tab) {
        tab.brokeHold = true
        onBrokenHold?(tab.key)
    }
}
