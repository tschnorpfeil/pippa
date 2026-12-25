import AppKit
import WebKit

/// The web view an artifact's page is shown in: no scripts, no network, no navigation, nothing kept (`ArtifactPage` says
/// the same inside the page). It can be pressed only once every address in it is gone and a second look has found none.
/// Where that cannot be shown, a picture of the page takes its place.
open class ShutPage: WKWebView {
    /// Nothing in it leads anywhere: only now it takes a click, a key or VoiceOver's press.
    public private(set) var isShut = false
    /// It could not be shut: what stands here is a picture of it.
    public private(set) var isStill = false

    public static func configuration() -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.allowsAirPlayForMediaPlayback = false
        return configuration
    }

    /// Ways past the block, or to something outside the page that is not blocked: calls (WebRTC), WebTransport, and workers that
    /// other pages of a site share. Pages do without them, as many browsers do. A page that is left is gone for good: kept in
    /// memory, it would come back with what it had planned.
    /// `also`: more that goes, by WebKit's own names. Returns what this WebKit knew and switched off.
    @discardableResult
    public static func shutSideDoors(_ preferences: WKPreferences, also: [String] = []) -> Set<String> {
        typealias Switch = @convention(c) (AnyObject, Selector, Bool) -> Void
        let cache = NSSelectorFromString("_setUsesPageCache:"), one = NSSelectorFromString("_setEnabled:forFeature:"), all = NSSelectorFromString("_features")
        if preferences.responds(to: cache), let method = preferences.method(for: cache) { unsafeBitCast(method, to: Switch.self)(preferences, cache, false) }
        guard WKPreferences.responds(to: all), preferences.responds(to: one), let method = preferences.method(for: one) else { return [] }
        let doors = ["PeerConnectionEnabled", "WebTransportEnabled", "SharedWorkerEnabled", "ServiceWorkersEnabled"] + also
        var off: Set<String> = []
        for case let feature as NSObject in WKPreferences.perform(all)?.takeUnretainedValue() as? [Any] ?? [] {
            guard let name = feature.value(forKey: "key") as? String, doors.contains(name) else { continue }
            unsafeBitCast(method, to: (@convention(c) (AnyObject, Selector, Bool, AnyObject) -> Void).self)(preferences, one, false, feature)
            off.insert(name)
        }
        return off
    }

    override open func hitTest(_ point: NSPoint) -> NSView? { isShut ? super.hitTest(point) : nil }
    override open var acceptsFirstResponder: Bool { isShut && super.acceptsFirstResponder }
    override open func isAccessibilityHidden() -> Bool { !isShut || super.isAccessibilityHidden() }
    override open func accessibilityChildren() -> [Any]? { isShut ? super.accessibilityChildren() : [] }
    override open func accessibilityHitTest(_ point: NSPoint) -> Any? { isShut ? super.accessibilityHitTest(point) : nil }

    /// Somebody still wants to see it.
    open var isWanted: Bool { true }
    /// It is shut, or a picture: time for its colours and its height.
    open func ready() {}

    /// Runs when a page has loaded. `script`: a check hands over one that fails.
    public func prepare(with script: String = ArtifactPage.shut) async {
        isShut = false
        func run(_ script: String) async -> String? { try? await callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .defaultClient) as? String }
        if await run(script) == "shut", let seen = await run(ArtifactPage.look), ArtifactPage.isShut(seen) {
            isShut = true
            return ready()
        }
        // Not even its picture: it stays as it is, and nobody can press it.
        guard !isStill else { return ready() }
        isStill = true
        // All of it, also what a card is too short for: a sheet as long as the page, then its picture.
        let sheet = try? await pdf(configuration: WKPDFConfiguration())
        let page = sheet.flatMap { CGDataProvider(data: $0 as CFData) }.flatMap(CGPDFDocument.init)?.page(at: 1)
        let size = page?.getBoxRect(.mediaBox).size ?? .zero, height = min(size.height, 6_000)
        let pen = CGContext(data: nil, width: Int(size.width * 2), height: Int(height * 2), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        if let pen, let page {
            pen.setFillColor(.white)
            pen.fill(CGRect(x: 0, y: 0, width: pen.width, height: pen.height))
            pen.scaleBy(x: 2, y: 2)
            pen.translateBy(x: 0, y: height - size.height)
            pen.drawPDFPage(page)
        }
        let png = pen?.makeImage().flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
        navigationDelegate = stills
        uiDelegate = stills
        stills.load(ArtifactPage.still(png, width: bounds.width), in: self)
    }
    private lazy var stills = Guardian()

    /// Loads Pippa's page and lets nothing else in.
    public final class Guardian: NSObject, WKNavigationDelegate, WKUIDelegate {
        private var loading = false

        /// Loads the page once the block on every address is in place. Without the block nothing loads.
        public func show(_ html: String, in page: ShutPage) {
            Task { @MainActor [weak page] in
                // Also not when the card is gone by now.
                guard let rules = await Self.blockAll(), let page, page.isWanted else { return }
                page.configuration.userContentController.add(rules)
                load(html, in: page)
            }
        }

        public func load(_ html: String, in page: ShutPage) {
            loading = true
            page.loadHTMLString(html, baseURL: nil)
        }

        /// Compiled once for all cards; a failure is tried again with the next card.
        private static var rules: Task<WKContentRuleList?, Never>?
        public static func blockAll() async -> WKContentRuleList? {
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
        public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            defer { loading = false }
            return loading && action.navigationType == .other && action.targetFrame?.isMainFrame == true
                && action.request.url?.absoluteString == "about:blank" ? .allow : .cancel
        }

        public func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                            windowFeatures: WKWindowFeatures) -> WKWebView? { nil }

        public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let page = webView as? ShutPage else { return }
            Task { await page.prepare() }
        }
    }
}
