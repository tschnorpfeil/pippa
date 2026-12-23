import AppKit
import PippaCore
import SwiftUI
import WebKit

/// An SVG drawing or HTML from an answer. It may repeat text from an email or a website, so it is shown, never run:
/// no scripts, no network, no navigation, nothing kept (`ArtifactPage` says the same inside the page).
struct ArtifactWebView: NSViewRepresentable {
    var artifact: Artifact
    @Binding var height: CGFloat

    static let tallest: CGFloat = 560
    /// Heights of pages already measured, so scrolling back in a long conversation does not jump.
    static let heights: NSCache<NSString, NSNumber> = { let cache = NSCache<NSString, NSNumber>(); cache.countLimit = 100; return cache }()

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> Page {
        let page = Page.make()
        page.navigationDelegate = context.coordinator
        page.uiDelegate = context.coordinator
        page.measured = { [source = artifact.source] value in
            let clamped = min(max(value.rounded(.up), 40), Self.tallest)
            Self.heights.setObject(NSNumber(value: clamped), forKey: source as NSString)
            if clamped != height { height = clamped }
        }
        context.coordinator.show(ArtifactPage.html(artifact), in: page)
        return page
    }

    func updateNSView(_ page: Page, context: Context) {}

    static func dismantleNSView(_ page: Page, coordinator: Coordinator) {
        page.measured = nil
        page.stopLoading()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        private var loading = false

        /// Loads the page once the block on every address is in place. Without the block nothing loads.
        func show(_ html: String, in page: Page) {
            Task { @MainActor [weak page] in
                // Also not when the card is gone by now.
                guard let rules = await Self.blockAll(), let page, page.measured != nil else { return }
                page.configuration.userContentController.add(rules)
                loading = true
                page.loadHTMLString(html, baseURL: nil)
            }
        }

        /// Compiled once for all cards; a failure is tried again with the next card.
        private static var rules: Task<WKContentRuleList?, Never>?
        private static func blockAll() async -> WKContentRuleList? {
            let task = rules ?? Task { await compile() }
            rules = task
            let list = await task.value
            if list == nil { rules = nil }
            return list
        }

        private static func compile() async -> WKContentRuleList? {
            let json = "[" + ["https?:", "wss?:", "ftp:", "file:"].map {
                #"{"trigger":{"url-filter":"^\#($0)"},"action":{"type":"block"}}"#
            }.joined(separator: ",") + "]"
            return try? await WKContentRuleListStore.default()?.compileContentRuleList(forIdentifier: "pippa-artifact", encodedContentRuleList: json)
        }

        /// Only Pippa's own load goes through; a link or a redirect in the page goes nowhere.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            defer { loading = false }
            return loading && action.navigationType == .other && action.targetFrame?.isMainFrame == true
                && action.request.url?.absoluteString == "about:blank" ? .allow : .cancel
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? { nil }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let page = webView as? Page else { return }
            page.loaded = true
            page.measure()
        }
    }

    final class Page: WKWebView {
        var measured: ((CGFloat) -> Void)?
        var loaded = false
        private var measuredWidth: CGFloat = 0
        private var measurement = 0
        private var contentHeight: CGFloat = 0

        static func make() -> Page {
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            configuration.defaultWebpagePreferences.allowsContentJavaScript = false
            configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
            configuration.mediaTypesRequiringUserActionForPlayback = .all
            configuration.allowsAirPlayForMediaPlayback = false
            let page = Page(frame: NSRect(x: 0, y: 0, width: 600, height: 200), configuration: configuration)
            page.allowsLinkPreview = false
            page.allowsBackForwardNavigationGestures = false
            // Files dropped here belong to the conversation, like anywhere else in the window.
            page.unregisterDraggedTypes()
            return page
        }

        /// Pippa's own script, apart from the page: an SVG without a viewBox gets one so it scales, then the height.
        func measure() {
            guard measured != nil, loaded, bounds.width > 0 else { return }
            measuredWidth = bounds.width
            measurement += 1
            let current = measurement
            let script = """
            const root = document.getElementById(id);
            for (const svg of document.querySelectorAll('svg:not([viewBox])')) {
                const size = (name) => /^\\s*\\d+(\\.\\d+)?\\s*(px)?\\s*$/i.test(svg.getAttribute(name) ?? '') ? parseFloat(svg.getAttribute(name)) : 0;
                const w = size('width'), h = size('height');
                if (w > 0 && h > 0) svg.setAttribute('viewBox', `0 0 ${w} ${h}`);
            }
            // A stray </div> in the source ends the root early; the body has the rest.
            return Math.max(document.body.scrollHeight, root.scrollHeight, root.getBoundingClientRect().height);
            """
            Task { @MainActor [weak self] in
                guard let self, let value = try? await self.callAsyncJavaScript(script, arguments: ["id": ArtifactPage.rootID],
                                                                                in: nil, contentWorld: .defaultClient) as? Double,
                      current == measurement else { return }
                contentHeight = value
                measured?(value)
            }
        }

        override func setFrameSize(_ size: NSSize) {
            super.setFrameSize(size)
            if loaded, abs(size.width - measuredWidth) > 1 { measure() }
        }

        /// A page that fits scrolls the conversation, not itself.
        override func scrollWheel(with event: NSEvent) {
            if contentHeight <= bounds.height + 1, abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) {
                nextResponder?.scrollWheel(with: event)
            } else {
                super.scrollWheel(with: event)
            }
        }

        /// WebKit's menu offers downloads, new windows and searches; Copy stays on ⌘C and in the card.
        override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) { menu.removeAllItems() }
    }
}
