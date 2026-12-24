import AppKit
import PippaCore
import WebKit

/// What the person sees of her work in a page, and who has the page.
///
/// The frame and the line are drawn by the app: the frame above the web view, the line in a strip below it that is always
/// there. Nothing is put into the page, so a page can neither read, nor cover, nor move them, and a frame a page draws
/// itself stands inside the page without the line that goes with it.
extension WKBrowserSession {
    // MARK: Her step

    /// What `action` is for the line, and what it means for the page. Returns the step itself.
    func begin(_ action: BrowserAction, in tab: Tab) -> BrowserAction {
        var step = action
        switch action {
        case .held(let inner): step = inner; hold(tab)
        // Each of these comes with a yes on a card of its own.
        case .click, .fill, .select, .form, .press: free(tab); acted(in: tab)
        default: break
        }
        guard !isOnline else { return step }
        tab.isWorking = true
        tab.moment = BrowserMoment(step: Self.words(step, in: tab.latestSnapshot), phase: .acting)
        if case .snapshot = step { tab.moment?.phase = tab.latestSnapshot == nil ? .acting : .thinking }
        publish()
        say(tab)
        return step
    }

    func stepEnded(in tab: Tab) {
        guard tab.modelActions == 0 else { return }
        tab.leaves = nil
        guard !isOnline else { return }
        if tab.hand == .persons { tab.manualNavigation = true }
        tab.moment?.phase = .thinking
        clearFrame(of: tab)
        publish()
    }

    static func words(_ action: BrowserAction, in page: BrowserSnapshot?) -> BrowserMoment.Step {
        func name(_ ref: String?) -> String { BrowserMoment.name(page?.refs.first { $0.ref == ref }?.name ?? "") }
        return switch action {
        case .open(let url): .open(site(url))
        case .snapshot, .close: .look
        case .click(let ref, _): .click(name(ref))
        case .fill(let ref, _, _): .fill(name(ref))
        case .select(let ref, _, _): .choose(name(ref))
        case .form(let fields, _, _): fields.count == 1 ? .fill(name(fields[0].ref)) : .form
        case .back: .back
        case .wait: .wait
        case .scroll: .scroll
        case .press(let key, _, _): .press(key)
        case .held(let inner), .again(let inner): words(inner, in: page)
        }
    }

    static func site(_ url: URL) -> String {
        let host = PippaMCPBrowserTool.normalizedHost(url) ?? ""
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    func asks(about action: BrowserAction?, conversation: String?) async {
        guard let tab = tabs[key(for: conversation)] else { return }
        var action = action
        if case .again(let step) = action { tab.hold?.isAsked = true; action = step }
        guard !isOnline else { return }
        guard let action else {
            tab.moment?.phase = .thinking
            clearFrame(of: tab)
            return publish()
        }
        tab.isWorking = true
        tab.moment = BrowserMoment(step: Self.words(action, in: tab.latestSnapshot), phase: .asking)
        publish()
        say(tab)
        let ref: String? = switch action {
        case .click(let ref, _), .fill(let ref, _, _), .select(let ref, _, _): ref
        case .form(let fields, let submit, _): submit ?? fields.first?.ref
        case .press(_, let ref, _): ref
        default: nil
        }
        if let ref, let id = action.snapshotId ?? tab.latestSnapshot?.snapshotId { await frame(tab, ref, snapshotId: id, waits: false) }
    }

    // MARK: The frame

    /// Whether anybody can see this page now. Then the frame gets a moment before something happens in it.
    func isSeen(_ tab: Tab) -> Bool {
        guard !isOnline, let window = tab.shownView?.window else { return false }
        return window.occlusionState.contains(.visible)
    }

    /// Puts the frame on `ref` and follows it from now on.
    func frame(_ tab: Tab, _ ref: String, snapshotId: String, waits: Bool = true) async {
        guard !isOnline, !ref.isEmpty, tab.key == displayedKey, let view = tab.shownView else { return }
        let isNew = tab.place == nil
        tab.watch += 1
        let arguments: [String: Any] = ["ref": ref, "snapshotId": snapshotId, "token": tab.watch, "reveal": isSeen(tab)]
        let raw = await ask(view, BrowserPageScripts.watch, arguments)
        guard tab.shownView === view, let raw else { return }
        tab.place = BrowserPlace(raw)
        publish()
        if waits, isNew, tab.place != nil, isSeen(tab) { try? await Task.sleep(for: .milliseconds(260)) }
    }

    func clearFrame(of tab: Tab) {
        guard tab.place != nil else { return }
        tab.place = nil
        tab.watch += 1
        // Ends the script that follows the element.
        tab.shownView?.evaluateJavaScript("window.__pippaWatch = 0", in: nil, in: world) { _ in }
    }

    /// A message of the watching script, from the isolated world only.
    func reported(_ raw: [String: Any], from view: WKWebView) {
        guard let tab = tab(of: view), tab.shownView === view, tab.hand != .persons else { return }
        if let ref = raw["step"] as? String, tab.modelActions > 0, let page = tab.latestSnapshot {
            // A form goes from field to field: the frame and the line go with it.
            guard let element = page.refs.first(where: { $0.ref == ref }) else { return }
            let name = BrowserMoment.name(element.name)
            tab.moment = BrowserMoment(step: element.role == "button" ? .click(name) : element.role == "combobox" ? .choose(name) : .fill(name), phase: .acting)
            publish()
            Task { await self.frame(tab, ref, snapshotId: page.snapshotId, waits: false) }
            return
        }
        guard raw["token"] as? Int == tab.watch, tab.place != nil else { return }
        tab.place = BrowserPlace(raw)
        if tab.key == displayedKey { placeModel.show(tab.place) }
    }

    // MARK: Who has the page

    /// A click or key of the person in the page, a button over it, or "Take Over". While an answer uses this tab she stops
    /// before her next step, and a step that is running stops where it is.
    func personsHand(in tab: Tab) {
        guard !isOnline else { return }
        // What she knew about the page is old from now on, and a no to a file counted for what the page did, not for this.
        tab.latestSnapshot = nil
        tab.refusesFiles = false
        if tab.isWorking, tab.hand != .persons {
            tab.hand = .persons
            clearFrame(of: tab)
            halt(tab)
            Self.announce(T("Pippa waits while you use the page", table: "Browser"))
        }
        if tab.modelActions == 0 {
            // Their own browsing needs no card, as with a typed address.
            tab.manualNavigation = true
        }
        publish()
    }

    /// The one way a running step ends where it is, for Stop and for the person's hand: nothing more is typed, clicked or
    /// sent. It lasts until they give the page back or ask for something new.
    func halt(_ tab: Tab) {
        tab.isHalted = true
        for view in [tab.webView, tab.popupWebView] { view?.evaluateJavaScript("window.__pippaHalt = true", in: nil, in: world) { _ in } }
        Task { await self.makeWay(tab) }
    }

    /// Somebody typed or did something in the page: it is not loaded anew for a step any more.
    func acted(in tab: Tab) { if let view = tab.shownView { tab.pages[ObjectIdentifier(view)]?.isTouched = true } }

    func halt(conversation: String?) async { if let tab = tabs[key(for: conversation)] { halt(tab) } }

    func takeOver() {
        guard let tab = tabs[displayedKey] else { return }
        personsHand(in: tab)
        if let view = tab.shownView { view.window?.makeFirstResponder(view) }
    }

    /// "Continue": she looks at the page as it is now.
    func giveBack() {
        guard let tab = tabs[displayedKey], tab.hand == .persons else { return }
        giveBack(tab)
    }

    private func giveBack(_ tab: Tab) {
        tab.hand = .returned
        tab.isHalted = false
        tab.manualNavigation = false
        tab.latestSnapshot = nil
        publish()
    }

    func hand(conversation: String?, answered: Bool) async -> BrowserHand {
        guard !isOnline, let tab = tabs[key(for: conversation)] else { return .pippas }
        // A yes on a card about the page is a yes to go on.
        if answered, tab.hand == .persons { giveBack(tab) }
        guard tab.hand == .returned else { return tab.hand }
        tab.hand = .pippas
        return .returned
    }

    /// The answer is over, or the page is the person's for a sign-in: nobody is working here any more.
    func endWork(in tab: Tab) {
        tab.isHalted = false
        guard tab.isWorking || tab.hand != .pippas else { return }
        tab.isWorking = false
        tab.hand = .pippas
        tab.moment = nil
        clearFrame(of: tab)
        publish()
    }

    func endWork() { for tab in tabs.values { endWork(in: tab) } }

    /// The person asked for something new in this conversation: that may be the very file they said no to before.
    func beginWork(conversation: String?) {
        endWork()
        tabs[key(for: conversation)]?.refusesFiles = false
    }

    /// The line, for whoever hears the panel instead of seeing it: what she does, never that she looks or waits.
    private func say(_ tab: Tab) {
        guard isOpen, tab.key == displayedKey, NSWorkspace.shared.isVoiceOverEnabled, let moment = tab.moment, moment.phase != .thinking,
              ![.look, .wait, .scroll].contains(moment.step) || moment.phase == .asking else { return }
        Self.announce(moment.text, priority: moment.phase == .asking ? .high : .low)
    }

    static func announce(_ text: String, priority: NSAccessibilityPriorityLevel = .high) {
        guard let window = NSApp?.mainWindow else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [.announcement: text, .priority: priority.rawValue])
    }
}
