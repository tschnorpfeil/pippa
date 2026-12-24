import AppKit
import PippaCore
import SwiftUI
import WebKit

/// An SVG drawing or HTML from an answer. It may repeat text from an email or a website, so it is shown, never run:
/// no scripts, no network, no navigation, nothing kept (`ArtifactPage` says the same inside the page).
struct ArtifactWebView: NSViewRepresentable {
    var artifact: Artifact
    @Binding var height: CGFloat
    /// In the panel: fills its room and can be zoomed; without it, as tall as its content.
    var zoom: ArtifactZoom?
    @Environment(\.colorScheme) private var scheme

    static let tallest: CGFloat = 560
    /// Heights of pages already measured, so scrolling back in a long conversation does not jump.
    static let heights: NSCache<NSString, NSNumber> = { let cache = NSCache<NSString, NSNumber>(); cache.countLimit = 100; return cache }()

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> Page {
        let page = Page.make()
        page.navigationDelegate = context.coordinator
        page.uiDelegate = context.coordinator
        page.dark = scheme == .dark
        // Seen once it has its ground: never white first in a dark window.
        page.alphaValue = 0
        if let zoom {
            page.zooms(with: zoom, pans: artifact.kind == .svg)
            page.measured = { _ in }
        } else {
            page.measured = { [source = artifact.source] value in
                let clamped = min(max(value.rounded(.up), 40), Self.tallest)
                Self.heights.setObject(NSNumber(value: clamped), forKey: source as NSString)
                if clamped != height { height = clamped }
            }
        }
        context.coordinator.show(ArtifactPage.html(artifact, large: zoom != nil), in: page)
        return page
    }

    func updateNSView(_ page: Page, context: Context) { page.dark = scheme == .dark }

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
                load(html, in: page)
            }
        }

        func load(_ html: String, in page: Page) {
            loading = true
            page.loadHTMLString(html, baseURL: nil)
        }

        /// Compiled once for all cards; a failure is tried again with the next card.
        private static var rules: Task<WKContentRuleList?, Never>?
        static func blockAll() async -> WKContentRuleList? {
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
            page.dress()
        }
    }

    final class Page: WKWebView {
        var measured: ((CGFloat) -> Void)?
        var loaded = false
        /// The window is dark: the page gets its ground and inks for it (`ArtifactPage.dress`).
        var dark = false { didSet { if dark != oldValue, loaded { dress() } } }
        /// What the page stands on: "light", "dark" or "card"; `nil` until it is dressed.
        private(set) var ground: String?
        private var measuredWidth: CGFloat = 0
        private var measurement = 0
        private(set) var contentHeight: CGFloat = 0
        private weak var zoom: ArtifactZoom?
        private var pans = false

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

        /// Pippa's own scripts, apart from the page: an SVG without a viewBox gets one so it scales, then ground and
        /// inks, then the height.
        func dress() {
            guard loaded else { return }
            let script = """
            for (const svg of document.querySelectorAll('svg:not([viewBox])')) {
                const size = (name) => /^\\s*\\d+(\\.\\d+)?\\s*(px)?\\s*$/i.test(svg.getAttribute(name) ?? '') ? parseFloat(svg.getAttribute(name)) : 0;
                const w = size('width'), h = size('height');
                if (w > 0 && h > 0) svg.setAttribute('viewBox', `0 0 ${w} ${h}`);
            }
            return (() => { \(ArtifactPage.dress) })();
            """
            Task { @MainActor [weak self, dark] in
                let ground = try? await self?.callAsyncJavaScript(script, arguments: ["dark": dark], in: nil, contentWorld: .defaultClient) as? String
                guard let self, dark == self.dark else { return }
                self.ground = ground ?? "light"
                if alphaValue == 0 { Theme.reduceMotion ? (alphaValue = 1) : (animator().alphaValue = 1) }
                measure()
            }
        }

        func measure() {
            guard measured != nil, loaded, bounds.width > 0 else { return }
            measuredWidth = bounds.width
            measurement += 1
            let current = measurement
            let script = """
            const root = document.getElementById(id);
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
            if zoom == nil, contentHeight <= bounds.height + 1, abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) {
                nextResponder?.scrollWheel(with: event)
            } else {
                super.scrollWheel(with: event)
            }
        }

        /// Nothing to press before it is dressed: only then its links are gone.
        override func hitTest(_ point: NSPoint) -> NSView? { ground == nil ? nil : super.hitTest(point) }

        /// WebKit's menu offers downloads, new windows and searches; Copy stays on ⌘C and in the card.
        override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) { menu.removeAllItems() }

        // MARK: Zoom

        /// `pans`: a zoomed drawing follows the hand; in a page, dragging still selects text.
        func zooms(with zoom: ArtifactZoom, pans: Bool) {
            self.zoom = zoom
            self.pans = pans
            allowsMagnification = true
            zoom.page = self
        }

        func magnify(to level: Double, at point: CGPoint? = nil) {
            let centre = point ?? CGPoint(x: bounds.midX, y: bounds.midY)
            setMagnification(level, centeredAt: centre)
            zoomed()
        }

        override func magnify(with event: NSEvent) {
            super.magnify(with: event)
            DispatchQueue.main.async { [weak self] in self?.zoomed() }
        }

        override func smartMagnify(with event: NSEvent) {
            guard zoom != nil else { return super.smartMagnify(with: event) }
            magnify(to: magnification > 1.01 ? 1 : 2, at: convert(event.locationInWindow, from: nil))
        }

        private func zoomed() { zoom?.level = magnification }

        private var isPanning = false

        override func mouseDown(with event: NSEvent) {
            guard pans, magnification > 1.01 else { return super.mouseDown(with: event) }
            isPanning = true
            NSCursor.closedHand.push()
        }

        override func mouseDragged(with event: NSEvent) {
            guard isPanning else { return super.mouseDragged(with: event) }
            pan(by: CGSize(width: event.deltaX, height: event.deltaY))
        }

        override func mouseUp(with event: NSEvent) {
            guard isPanning else { return super.mouseUp(with: event) }
            isPanning = false
            NSCursor.pop()
        }

        /// Moves the drawing with the hand: in points on screen, whatever the zoom.
        func pan(by distance: CGSize) {
            let arguments = ["x": -distance.width / magnification, "y": -distance.height / magnification]
            callAsyncJavaScript("window.scrollBy(x, y)", arguments: arguments, in: nil, in: .defaultClient)
        }
    }
}

/// How far a drawing or page in the panel is zoomed in, shared between its web view and the buttons above it.
@MainActor @Observable
final class ArtifactZoom {
    static let steps: [Double] = [1, 1.25, 1.5, 2, 3, 4, 6, 8]
    fileprivate(set) var level: Double = 1
    @ObservationIgnored fileprivate(set) weak var page: ArtifactWebView.Page?

    var canZoomIn: Bool { level < Self.steps.last! - 0.01 }
    var canZoomOut: Bool { level > 1.01 }

    func zoomIn() { page?.magnify(to: Self.steps.first { $0 > level + 0.01 } ?? Self.steps.last!) }
    func zoomOut() { page?.magnify(to: Self.steps.last { $0 < level - 0.01 } ?? 1) }
    func fit() { page?.magnify(to: 1) }
}
