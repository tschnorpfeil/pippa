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
                guard let rules = await Self.blockAll(), let page else { return }
                page.configuration.userContentController.add(rules)
                loading = true
                page.loadHTMLString(html, baseURL: nil)
            }
        }

        private static var rules: WKContentRuleList?
        private static func blockAll() async -> WKContentRuleList? {
            if let rules { return rules }
            let json = "[" + ["https?:", "wss?:", "ftp:", "file:"].map {
                #"{"trigger":{"url-filter":"^\#($0)"},"action":{"type":"block"}}"#
            }.joined(separator: ",") + "]"
            rules = try? await WKContentRuleListStore.default()?.compileContentRuleList(forIdentifier: "pippa-artifact", encodedContentRuleList: json)
            return rules
        }

        /// Only Pippa's own load goes through; a link or a redirect in the page goes nowhere.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            defer { loading = false }
            return loading && action.navigationType == .other && action.targetFrame?.isMainFrame == true
                && action.request.url?.absoluteString == "about:blank" ? .allow : .cancel
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? { nil }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { (webView as? Page)?.measure() }
    }

    final class Page: WKWebView {
        var measured: ((CGFloat) -> Void)?
        private var measuredWidth: CGFloat = 0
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
            guard measured != nil else { return }
            measuredWidth = bounds.width
            let script = """
            const root = document.getElementById(id);
            for (const svg of root.querySelectorAll('svg:not([viewBox])')) {
                const w = parseFloat(svg.getAttribute('width')), h = parseFloat(svg.getAttribute('height'));
                if (w > 0 && h > 0) svg.setAttribute('viewBox', `0 0 ${w} ${h}`);
            }
            return Math.max(root.scrollHeight, root.getBoundingClientRect().height);
            """
            Task { @MainActor [weak self] in
                guard let self, let value = try? await self.callAsyncJavaScript(script, arguments: ["id": ArtifactPage.rootID],
                                                                                in: nil, contentWorld: .defaultClient) as? Double else { return }
                contentHeight = value
                measured?(value)
            }
        }

        override func setFrameSize(_ size: NSSize) {
            super.setFrameSize(size)
            if measuredWidth > 0, abs(size.width - measuredWidth) > 1, !isLoading { measure() }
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
