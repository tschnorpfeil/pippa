import AppKit
import PippaCore
import WebKit

/// What the person can do with the page in the panel, beyond the address and the buttons of a browser.
extension WKBrowserSession {
    static let zooms: [CGFloat] = [0.5, 0.67, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3]

    var canTryAgain: Bool { trouble != nil && trouble != .blocked && (tabs[displayedKey]?.failedURL != nil || currentURL != nil) }

    /// One step larger (1) or smaller (-1), or as the page is (0). Kept for the tab, also when its view is made anew.
    func zoom(by step: Int) {
        guard let tab = tabs[displayedKey] else { return }
        let nearest = Self.zooms.enumerated().min { abs($0.element - tab.zoom) < abs($1.element - tab.zoom) }?.offset ?? 4
        tab.zoom = step == 0 ? 1 : Self.zooms[max(0, min(Self.zooms.count - 1, nearest + step))]
        tab.webView?.pageZoom = tab.zoom
        tab.popupWebView?.pageZoom = tab.zoom
        publish()
    }

    /// Finds and shows the next place. Finding only marks it: it is no hand in the page.
    func find(_ word: String, backwards: Bool) async -> Bool {
        guard let view = shownWebView else { return false }
        let configuration = WKFindConfiguration()
        configuration.backwards = backwards
        configuration.wraps = true
        return (try? await view.find(word, configuration: configuration).matchFound) ?? false
    }

    /// Hands the address to the browser this Mac uses. The page there is not signed in as it is here.
    func openOutside() {
        guard let url = currentURL, PippaMCPBrowserTool.isAllowedURL(url) else { return }
        NSWorkspace.shared.open(url)
    }

    func toggleReader() {
        if article != nil { return closeReader() }
        guard let view = shownWebView, let page = currentURL else { return }
        Task {
            let raw = try? await view.callAsyncJavaScript(BrowserPageScripts.reader, arguments: [:], in: nil, contentWorld: world) as? [String: Any]
            guard shownWebView === view, currentURL == page else { return }
            showArticle(Self.article(raw ?? [:]))
        }
    }

    static func article(_ raw: [String: Any]) -> BrowserArticle {
        BrowserArticle(title: raw["title"] as? String ?? "", blocks: (raw["blocks"] as? [[String: Any]] ?? []).compactMap { item in
            guard let kind = (item["kind"] as? String).flatMap(BrowserArticle.Kind.init), let text = item["text"] as? String else { return nil }
            return .init(kind: kind, text: text)
        })
    }
}

extension ChatModel {
    /// "Ask About This Page": only the site's name goes into the message field. The page's title and text stay where they
    /// are; the AI reads the page itself, marked as a stranger's words.
    func askAboutPage(_ site: String) {
        let lead = T("About the page on %@ in the browser: ", table: "Browser", site)
        if !draft.hasPrefix(lead) { draft = lead + draft }
        composerFocus += 1
    }
}
