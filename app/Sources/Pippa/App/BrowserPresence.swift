import AppKit
import PippaCore
import WebKit

/// What Pippa does in the page right now. Names come from the page and are shown in quotes on one short line
/// (`BrowserWords.label`); what she types is never part of it.
struct BrowserMoment: Equatable {
    enum Step: Hashable {
        case open(String), look, click(String), fill(String), choose(String), form, press(BrowserKey), scroll, wait, back
    }
    enum Phase: Equatable {
        /// A card asks about this step.
        case asking
        case acting
        /// Between two steps.
        case thinking
    }
    var step: Step
    var phase: Phase

    var text: String {
        switch phase {
        case .asking: return T("Pippa asks you in the chat", table: "Browser")
        case .thinking: return T("Pippa is using this page", table: "Browser")
        case .acting:
            return switch step {
            case .open(let site): T("Pippa opens %@", table: "Browser", site)
            case .look: T("Pippa reads the page", table: "Browser")
            case .click(let name) where name.isEmpty: T("Pippa clicks in the page", table: "Browser")
            case .click(let name): T("Pippa clicks “%@”", table: "Browser", name)
            case .fill(let name) where name.isEmpty: T("Pippa fills in a field", table: "Browser")
            case .fill(let name): T("Pippa fills in “%@”", table: "Browser", name)
            case .choose(let name) where name.isEmpty: T("Pippa chooses from a list", table: "Browser")
            case .choose(let name): T("Pippa chooses in “%@”", table: "Browser", name)
            case .form: T("Pippa fills in the form", table: "Browser")
            case .press(let key): T("Pippa presses %@", table: "Browser", key.name)
            case .scroll: T("Pippa scrolls", table: "Browser")
            case .wait: T("Pippa waits for the page", table: "Browser")
            case .back: T("Pippa goes back a page", table: "Browser")
            }
        }
    }

    static func name(_ raw: String) -> String { BrowserWords.label(raw, 40) }
}

/// An element's place in the page, in the page's own points.
struct BrowserPlace: Equatable {
    var box: CGRect
    /// The page's width in its own points: it says how much the panel enlarges it.
    var pageWidth: CGFloat
    /// Something of the page lies over it, such as a cookie notice.
    var isCovered = false

    init(box: CGRect, pageWidth: CGFloat, isCovered: Bool = false) { self.box = box; self.pageWidth = pageWidth; self.isCovered = isCovered }

    init?(_ raw: [String: Any]) {
        guard let x = raw["x"] as? Double, let y = raw["y"] as? Double, let w = raw["w"] as? Double, let h = raw["h"] as? Double,
              let page = raw["page"] as? Double, [x, y, w, h, page].allSatisfy(\.isFinite), w > 0, h > 0, page > 0 else { return nil }
        self.init(box: CGRect(x: x, y: y, width: w, height: h), pageWidth: page, isCovered: raw["covered"] as? Bool ?? false)
    }

    /// Where the frame goes over a web view of this size: around the element, kept inside the view. `nil`: the element is
    /// not in sight, and neither is a frame.
    func frame(in size: CGSize, margin: CGFloat = 4) -> CGRect? {
        guard !isCovered, size.width > 0, size.height > 0 else { return nil }
        let scale = size.width / pageWidth
        let place = CGRect(x: box.minX * scale, y: box.minY * scale, width: box.width * scale, height: box.height * scale)
        let view = CGRect(origin: .zero, size: size)
        let seen = place.intersection(view)
        guard !seen.isNull, seen.width >= 2, seen.height >= 2 else { return nil }
        return place.insetBy(dx: -margin, dy: -margin).intersection(view.insetBy(dx: 1, dy: 1))
    }
}

@MainActor
final class BrowserPlaceModel: ObservableObject {
    @Published private(set) var place: BrowserPlace?
    func show(_ place: BrowserPlace?) { if self.place != place { self.place = place } }
}

/// Why no page is there, in the person's words.
enum BrowserTrouble: Equatable, CaseIterable {
    case blocked, offline, notFound, notSafe, tooSlow, failed, stopped

    init(_ error: NSError) {
        guard error.domain == NSURLErrorDomain else { self = .failed; return }
        self = switch error.code {
        case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff: .offline
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: .notFound
        case NSURLErrorTimedOut: .tooSlow
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateUntrusted,
             NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid, NSURLErrorAppTransportSecurityRequiresSecureConnection: .notSafe
        default: .failed
        }
    }

    var title: String {
        switch self {
        case .blocked: T("Pippa can’t open this address", table: "Browser")
        case .offline: T("Your Mac is offline", table: "Browser")
        case .notFound: T("There is no website at this address", table: "Browser")
        case .notSafe: T("The connection isn’t secure", table: "Browser")
        case .tooSlow: T("The website takes too long to answer", table: "Browser")
        case .failed: T("The website couldn’t be loaded", table: "Browser")
        case .stopped: T("The page stopped working", table: "Browser")
        }
    }

    var detail: String {
        switch self {
        case .blocked: T("The browser opens public websites only, never this Mac, your home network or files.", table: "Browser")
        case .offline: T("Connect to the internet, then try again.", table: "Browser")
        case .notFound: T("Check the address for a typo.", table: "Browser")
        case .notSafe: T("Somebody could read along or change the page, so it stays closed.", table: "Browser")
        case .tooSlow: T("It may be busy. Try again in a moment.", table: "Browser")
        case .failed: T("Try again, or open the page in your usual browser.", table: "Browser")
        case .stopped: T("Load it again to go on.", table: "Browser")
        }
    }

    /// Both on one line, over a page that is still there.
    var text: String { title + ". " + detail }

    var symbol: String {
        switch self {
        case .blocked: "hand.raised"
        case .offline: "wifi.slash"
        case .notFound: "questionmark.circle"
        case .notSafe: "lock.open"
        case .tooSlow: "clock"
        case .failed, .stopped: "exclamationmark.triangle"
        }
    }
}

/// The web view of the panel. What a person does with mouse or keyboard arrives here as events of the Mac; no script of a
/// page can make one, and Pippa's steps run in the page and never come this way.
final class BrowserPageView: WKWebView {
    /// `isNew`: not the same press of a key once more, held down or as the text it types.
    var onPersonsHand: ((_ isNew: Bool) -> Void)?
    var onPersonsScroll: (() -> Void)?
    private var lastKey = 0.0

    private func key(isNew: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        onPersonsHand?(isNew && now - lastKey > 0.02)
        lastKey = now
    }

    override func mouseDown(with event: NSEvent) { onPersonsHand?(true); super.mouseDown(with: event) }
    override func rightMouseDown(with event: NSEvent) { onPersonsHand?(true); super.rightMouseDown(with: event) }
    override func otherMouseDown(with event: NSEvent) { onPersonsHand?(true); super.otherMouseDown(with: event) }
    override func keyDown(with event: NSEvent) { key(isNew: !event.isARepeat); super.keyDown(with: event) }
    override func scrollWheel(with event: NSEvent) { onPersonsScroll?(); super.scrollWheel(with: event) }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool { onPersonsHand?(true); return super.performDragOperation(sender) }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Every view of the window is asked about every shortcut: only pasting, cutting and undoing in this page count.
        if event.type == .keyDown, event.modifierFlags.contains(.command), ["v", "x", "z"].contains(event.charactersIgnoringModifiers?.lowercased() ?? ""),
           let focus = window?.firstResponder as? NSView, focus === self || focus.isDescendant(of: self) { key(isNew: true) }
        return super.performKeyEquivalent(with: event)
    }

    // Text without a key: dictation, the emoji window, input methods, services and the Edit menu. AppKit calls these on the
    // view; WKWebView has them without declaring them, so they are handed on to it by name.
    private func handsOn<T>(_ name: Selector, as type: T.Type) -> T? {
        // Most text comes from a key the view heard of a moment ago.
        onPersonsHand?(ProcessInfo.processInfo.systemUptime - lastKey > 0.5)
        guard WKWebView.instancesRespond(to: name), let method = class_getMethodImplementation(WKWebView.self, name) else { return nil }
        return unsafeBitCast(method, to: type)
    }
    private typealias Menu = @convention(c) (AnyObject, Selector, Any?) -> Void

    @objc(insertText:replacementRange:) func personInserts(_ text: Any, replacementRange: NSRange) {
        let name = Selector(("insertText:replacementRange:"))
        handsOn(name, as: (@convention(c) (AnyObject, Selector, Any, NSRange) -> Void).self)?(self, name, text, replacementRange)
    }
    @objc(setMarkedText:selectedRange:replacementRange:) func personMarks(_ text: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let name = Selector(("setMarkedText:selectedRange:replacementRange:"))
        handsOn(name, as: (@convention(c) (AnyObject, Selector, Any, NSRange, NSRange) -> Void).self)?(self, name, text, selectedRange, replacementRange)
    }
    @objc(paste:) func personPastes(_ sender: Any?) { let name = Selector(("paste:")); handsOn(name, as: Menu.self)?(self, name, sender) }
    @objc(pasteAsPlainText:) func personPastesPlain(_ sender: Any?) { let name = Selector(("pasteAsPlainText:")); handsOn(name, as: Menu.self)?(self, name, sender) }
    @objc(cut:) func personCuts(_ sender: Any?) { let name = Selector(("cut:")); handsOn(name, as: Menu.self)?(self, name, sender) }
    @objc(delete:) func personDeletes(_ sender: Any?) { let name = Selector(("delete:")); handsOn(name, as: Menu.self)?(self, name, sender) }
}

/// Places from the page's isolated world. WebKit keeps message handlers alive, so this holds the session loosely.
final class BrowserPlaceMessages: NSObject, WKScriptMessageHandler {
    private weak var session: WKBrowserSession?
    init(session: WKBrowserSession) { self.session = session }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let view = message.webView, message.frameInfo.isMainFrame, let raw = message.body as? [String: Any] else { return }
        session?.reported(raw, from: view)
    }
}
