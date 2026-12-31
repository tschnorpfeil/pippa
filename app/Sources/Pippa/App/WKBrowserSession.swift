import AppKit
import PippaCore
import WebKit

/// The local panel keeps one tab per conversation: each a `WKWebView` the person can see and use, all sharing the
/// persistent `WKWebsiteDataStore.default()`, so a sign-in survives other tabs, other conversations and a restart. At
/// most `maxActiveWebViews` tabs keep a live view; the least recently used idle tab gives its view back and keeps only
/// its address and title. Each online answer gets one offscreen view with a fresh nonpersistent website data store.
///
/// Guards: every navigation in every frame, in a tab or in its popup, passes `PippaMCPBrowserTool.isAllowedURL` and the
/// private-address check (no `file:`, no this Mac, no local network, also after redirects); a content rule list blocks
/// local-network subresources. A sign-in window (`window.open`, `target="_blank"`) opens as the tab's real popup view,
/// so `window.opener` keeps working; online it loads in the same view. Snapshots and actions run in an isolated content
/// world, so page scripts cannot read or forge Pippa's element refs, and password values are never captured.
///
/// The rest of it: what the person sees of her work and who has the page (WKBrowserSession+Presence.swift), what the yes
/// for a whole site holds back, waiting and scrolling (WKBrowserSession+Steps.swift), files (WKBrowserSession+Files.swift).
@MainActor
final class WKBrowserSession: NSObject, ObservableObject, BrowserOperating, WKNavigationDelegate, WKUIDelegate {
    static let shared = WKBrowserSession()
    /// Live local web views at most (Macs with 16 GB): opening one more gives back the oldest idle tab's view.
    static let maxActiveWebViews = 3
    /// The tab for calls without a conversation, and the online session's only tab.
    static let defaultKey = "_default"

    /// One conversation's page. Everything about a navigation in flight belongs to its tab, so one conversation's
    /// approvals, refs and loads never mix with another's.
    @MainActor
    final class Tab {
        fileprivate(set) var key: String
        /// `nil` once evicted: `lastURL` and `lastTitle` stay, so the tab can load its page again.
        var webView: WKWebView?
        /// A window the page opened (sign-in), shown over the tab until it closes.
        var popupWebView: WKWebView?
        var lastURL: URL?
        var lastTitle = ""
        var latestSnapshot: BrowserSnapshot?
        var handoffMessage: String?
        var navigationProblem: String?
        var modelActions = 0
        var lastUsedAt = Date.distantPast
        var manualNavigation = false
        var blockedNavigation = false
        var declinedNavigation = false
        var navigationFailed = false
        var pendingPolicyDecisions = 0
        var pendingPopupTasks: [UUID: Task<Void, Never>] = [:]
        var preapprovedPopupURL: URL?
        var awaitingViews: Set<ObjectIdentifier> = []
        var activeNavigations: [ObjectIdentifier: Set<ObjectIdentifier>] = [:]

        /// The running answer used this tab: from now on a click or key of the person in the page pauses her.
        var isWorking = false
        var hand = BrowserHand.pippas
        /// What she does now, for the line under the page, and where, for the frame.
        var moment: BrowserMoment?
        var place: BrowserPlace?
        var watch = 0
        /// After a covered click the page can only read, until this is `nil` again.
        var hold: Hold?
        /// What the person said no to, by address. It stays shut until the page is left or their own hand is in it.
        var refused: Set<URL> = []
        /// Addresses shut by themselves now, and the rule that does it.
        var shut: Set<URL> = []
        var shutRules: WKContentRuleList?
        /// Rules the page in each view came without, by name, and the same for the page that is about to come there.
        var exempt: [ObjectIdentifier: Set<String>] = [:]
        var comingExempt: [ObjectIdentifier: Set<String>] = [:]
        /// The person's or Pippa's own way out of the page, until the next one is there.
        var leaves: WKNavigationType? { didSet { if leaves != nil { ending = [] } } }
        /// The entries of the Vault filled in on the page in each view, by name.
        var filledIn: [ObjectIdentifier: [String]] = [:]
        /// Counts where the person wanted to go: what they wanted last counts.
        var wishes = 0
        /// Scripts of hers the page has not answered yet.
        var replies: [UUID: Reply] = [:]
        /// Counts how often Stop or the person's hand ended a step. A step that began before the last time is over, whatever
        /// happens after.
        var halts = 0
        var isHalted: Bool { WKBrowserSession.begun.map { $0 != halts } ?? false }
        /// Views with a page on its way that has not arrived.
        var arriving: Set<ObjectIdentifier> = []
        /// Views whose next load was ended before it began (`endLoad`).
        var ending: Set<ObjectIdentifier> = []
        /// The page does not answer. It stays, until it does or until the person ends it.
        var isStuck = false
        /// The address each view shows, set when its page arrives.
        var sites: [ObjectIdentifier: URL] = [:]
        var progress: NSKeyValueObservation?
        var zoom: CGFloat = 1
        var trouble: BrowserTrouble?
        /// The address that could not be loaded, for Try Again.
        var failedURL: URL?
        var file: BrowserFileOffer?
        var fileAnswer: CheckedContinuation<Bool, Never>?
        var fileDownload: WKDownload?
        /// The person said no to a file: no page here asks again until they click or type in one, or ask Pippa for something new.
        var refusesFiles = false
        /// Views of a task's tab whose next page began to load in the person's sight, until it arrives: a sign-in goes on when they look away.
        var setOff: Set<ObjectIdentifier> = []
        /// A step of a task led to a file, which was not taken.
        var leftFile = false
        /// What her steps saved and she has not told yet.
        var stepFiles: [BrowserFile] = []

        init(key: String) { self.key = key }

        /// What the panel shows and the tool reads: the popup while one is open.
        var shownView: WKWebView? { popupWebView ?? webView }
        var isLoading: Bool { (webView?.isLoading ?? false) || (popupWebView?.isLoading ?? false) }
        var hasContent: Bool { webView != nil || lastURL != nil }
    }

    /// One entry of the panel's tab strip.
    struct TabItem: Equatable, Identifiable {
        let id: String
        let title: String
        let waiting: Bool
    }

    @Published var isOpen = false
    // The shown tab's state, mirrored for SwiftUI.
    @Published private(set) var navigationProblem: String?
    @Published private(set) var currentURL: URL?
    @Published private(set) var pageTitle = ""
    @Published private(set) var isLoading = false
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    /// How much of the page is loaded, for the line under the address.
    @Published private(set) var progress = 0.0
    /// What stands in the page's place, or over it, when it could not be shown.
    @Published private(set) var trouble: BrowserTrouble?
    /// What she does in the shown tab, while an answer uses it.
    @Published private(set) var moment: BrowserMoment?
    @Published private(set) var isWorking = false
    /// The person has the page: she waits.
    @Published private(set) var isPaused = false
    /// The page can only read, and wanted to load or send something.
    @Published private(set) var isKeptBack = false
    /// The page does not answer.
    @Published private(set) var isStuck = false
    @Published private(set) var file: BrowserFileOffer?
    @Published private(set) var zoom: CGFloat = 1
    /// A page has arrived in the shown view. Before, the panel shows a state of its own in its place.
    @Published private(set) var hasPage = false
    /// The page's text only, for the person, while they want it.
    @Published private(set) var article: BrowserArticle?
    /// Snapshots only: a picture of the page, because an offscreen window cannot draw a web view.
    @Published var still: NSImage?
    /// Where the frame stands. On its own: it moves with every scroll, and only the frame is drawn again.
    let placeModel = BrowserPlaceModel()
    /// The person's step (login, 2FA, CAPTCHA), shown as a banner over the page until they click Done.
    @Published private(set) var handoffMessage: String?
    /// The view the panel shows: the shown tab's popup, else its page; `nil` before it opened anything.
    @Published private(set) var shownWebView: WKWebView?
    /// The popup's host while the shown tab has one open ("" before it loaded).
    @Published private(set) var popupHost: String?
    /// The address an evicted shown tab can load again.
    @Published private(set) var restorableURL: URL?
    @Published private(set) var tabItems: [TabItem] = []
    @Published private(set) var displayedKey = WKBrowserSession.defaultKey

    private(set) var tabs: [String: Tab] = [:]
    /// The tabs that belong to tasks (WKBrowserSession+Tasks.swift).
    var taskTabs: [String: TaskTab] = [:]
    /// Done on the banner over a task's page.
    var onTaskHandoffDone: (@MainActor (_ key: String) -> Void)?
    /// A task's page was closed, by the person or by the task: another task may open one.
    var onTaskTabClosed: (@MainActor () -> Void)?
    /// Tabs in the order they were opened, for the strip.
    private var order: [String] = []
    private var lastStamp = Date.distantPast
    private var counter = 0
    /// Blocks this Mac and private networks, in every view.
    var ruleList: WKContentRuleList?
    /// The rule list being compiled: concurrent callers wait for it, so it is added only once.
    private var installingRules: Task<Void, Error>?
    /// Blocks what scripts load and send, in a tab whose page can only read (`hold`).
    var holdRules: [WKContentRuleList] = []
    /// `Tab.halts` when the running step began.
    @TaskLocal static var begun: Int?
    let world = WKContentWorld.world(name: "PippaBrowser")
    private let onlineConfiguration: WKWebViewConfiguration?
    var isOnline: Bool { onlineConfiguration != nil }
    /// The private-address check after `isAllowedURL`; checks put a stand-in here.
    var resolvesToPrivateAddress: @Sendable (String) async -> Bool = { await PippaMCPBrowserTool.resolvesToPrivateAddress($0) }

    /// Where the local tabs keep cookies and sign-ins; checks bring one of their own that remembers nothing.
    let localStore: WKWebsiteDataStore

    private init(onlineConfiguration: WKWebViewConfiguration? = nil, localStore: WKWebsiteDataStore = .default()) {
        self.onlineConfiguration = onlineConfiguration
        self.localStore = localStore
        super.init()
    }

    /// A separate local pool with the same rules as `shared`, for checks.
    static func makeLocalPool(store: WKWebsiteDataStore = .default()) -> WKBrowserSession { WKBrowserSession(localStore: store) }

    static func makeOnline() -> WKBrowserSession? {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        // WebKit's managed SSO can authenticate independently of the cookie store and HTTP challenges.
        // Its opt-out is SPI. Decline online browsing when the installed WebKit cannot disable it.
        let preferences = configuration.preferences
        let setter = NSSelectorFromString("_setExtensibleSSOEnabled:")
        let getter = NSSelectorFromString("_isExtensibleSSOEnabled")
        guard preferences.responds(to: setter), preferences.responds(to: getter),
              let setMethod = preferences.method(for: setter), let getMethod = preferences.method(for: getter) else { return nil }
        typealias SetEnabled = @convention(c) (AnyObject, Selector, Bool) -> Void
        typealias IsEnabled = @convention(c) (AnyObject, Selector) -> Bool
        unsafeBitCast(setMethod, to: SetEnabled.self)(preferences, setter, false)
        guard !unsafeBitCast(getMethod, to: IsEnabled.self)(preferences, getter) else { return nil }
        return WKBrowserSession(onlineConfiguration: configuration)
    }

    /// Gates main-frame destinations and popups through turn-scoped host approvals and confirmation. `tabKey`:
    /// the conversation that owns the tab. `personsStep`: the tab waits for the person's login, 2FA or CAPTCHA.
    var authorizeNavigation: (@MainActor (_ url: URL, _ tabKey: String, _ personsStep: Bool) async -> Bool)?
    /// Hears of the address a tab's page or its popup shows from now on (`arrived`).
    var onArrival: (@MainActor (_ url: URL, _ tabKey: String) -> Void)?
    /// Her question before a file is saved. Without one nothing is saved.
    var askToSave: (@MainActor (_ file: BrowserFileOffer, _ folder: String) async -> Bool)?
    /// The person saved a file from the page.
    var onPersonsFile: (@MainActor (_ file: URL, _ tabKey: String) -> Void)?
    /// Stop, on the line under the page.
    var onStop: @MainActor () -> Void = {
        let browser = WKBrowserSession.shared
        if browser.taskTabs[browser.displayedKey] != nil { TaskEngine.shared.stop(tab: browser.displayedKey) } else { ChatModel.shared.stopActiveWork() }
    }
    /// How long a script of Pippa's may take, and how long a page may take to answer at all. Checks set their own.
    var scriptLimit = Duration.seconds(10), answerLimit = Duration.seconds(4)
    /// Where files go; checks use a folder of their own.
    var filesFolder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
    var protectedPaths: () -> ProtectedPaths = { .app() }
    /// Downloads on their way, by the download.
    var downloads: [ObjectIdentifier: BrowserFileJob] = [:]

    // MARK: Tabs

    func key(for conversation: String?) -> String { isOnline ? Self.defaultKey : conversation ?? Self.defaultKey }

    /// The conversation's tab, made on first use (without a web view yet).
    func tab(for conversation: String?) -> Tab { tab(key: key(for: conversation)) }

    private func tab(key: String) -> Tab {
        if let tab = tabs[key] { return tab }
        let tab = Tab(key: key)
        tabs[key] = tab
        order.append(key)
        return tab
    }

    /// The tab the person sees, or will see when the chat shows its conversation: only it may open the panel.
    func isInFront(_ tab: Tab) -> Bool {
        !isOnline && (tab.key == displayedKey || tab.key == key(for: ChatModel.shared.currentID))
    }

    /// Shows `tab` and opens the panel when it belongs to the conversation on screen.
    func openIfInFront(_ tab: Tab) {
        guard isInFront(tab), !isTask(tab) else { return }
        if displayedKey != tab.key { displayedKey = tab.key }
        isOpen = true
    }

    func tab(of view: WKWebView) -> Tab? {
        tabs.values.first { $0.webView === view || $0.popupWebView === view }
    }

    /// Strictly increasing, so the least recently used tab is never a tie.
    private func touch(_ tab: Tab) {
        let now = Date()
        lastStamp = now > lastStamp ? now : lastStamp.addingTimeInterval(0.001)
        tab.lastUsedAt = lastStamp
    }

    /// The online session's one view (checks look at its configuration).
    var webView: WKWebView { materialize(tab(key: Self.defaultKey)) }

    /// The tab's live view, made now if it has none (after giving back the oldest idle tab's view when the pool is full).
    @discardableResult
    func materialize(_ tab: Tab) -> WKWebView {
        touch(tab)
        if let view = tab.webView { return view }
        if !isOnline { evictIfNeeded(keeping: tab) }
        let view = makeWebView()
        view.pageZoom = tab.zoom
        tab.webView = view
        if !isOnline {
            tab.progress = view.observe(\.estimatedProgress) { [weak self] _, _ in MainActor.assumeIsolated { self?.publish() } }
        }
        publish()
        return view
    }

    /// Before a new view: while the pool is full, the least recently used tab that is not `target`, not shown, not
    /// acting for Pippa, not waiting for the person, not a task's, without a file on its way and without an open popup gives its view back. Without such a tab
    /// the pool grows.
    private func evictIfNeeded(keeping target: Tab) {
        while tabs.values.filter({ $0.webView != nil }).count >= Self.maxActiveWebViews {
            let idle = tabs.values.filter {
                $0 !== target && $0.key != displayedKey && $0.webView != nil && $0.modelActions == 0
                    && $0.handoffMessage == nil && $0.popupWebView == nil && !$0.isWorking && $0.file?.isOnItsWay != true && !isTask($0)
            }
            guard let oldest = idle.min(by: { $0.lastUsedAt < $1.lastUsedAt }) else { return }
            evict(oldest)
        }
    }

    /// Releases the tab's web content (its RAM); its address and title stay, its refs go.
    func evict(_ tab: Tab) {
        if let view = tab.webView { sync(tab, from: view) }
        closePopupView(of: tab)
        cancelNavigations(of: tab)
        tab.webView?.stopLoading()
        tab.webView?.navigationDelegate = nil
        tab.webView?.uiDelegate = nil
        tab.webView?.removeFromSuperview()
        tab.webView = nil
        tab.progress = nil
        tab.sites.removeAll()
        tab.filledIn.removeAll()
        tab.exempt.removeAll()
        tab.comingExempt.removeAll()
        free(tab)
        tab.isStuck = false
        tab.leaves = nil
        tab.latestSnapshot = nil
        tab.place = nil
        publish()
    }

    private func cancelNavigations(of tab: Tab) {
        for task in tab.pendingPopupTasks.values { task.cancel() }
        tab.pendingPopupTasks.removeAll()
        tab.preapprovedPopupURL = nil
        tab.awaitingViews.removeAll()
        tab.arriving.removeAll()
        tab.ending.removeAll()
        tab.activeNavigations.removeAll()
    }

    /// Removes the tab: `browse close`, or the close button of its entry in the strip.
    private func discard(_ tab: Tab) {
        evict(tab)
        tab.lastURL = nil
        tab.lastTitle = ""
        tab.handoffMessage = nil
        tab.navigationProblem = nil
        dropFile(in: tab)
        tabs[tab.key] = nil
        order.removeAll { $0 == tab.key }
        publish()
    }

    private func makeWebView() -> WKWebView {
        let configuration: WKWebViewConfiguration
        if let onlineConfiguration {
            configuration = onlineConfiguration
        } else {
            configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = localStore
        }
        // Every tab has a controller of its own, shared with its popups: what a held step blocks concerns no other tab.
        configuration.userContentController.add(BrowserPlaceMessages(session: self), contentWorld: world, name: "pippaPlace")
        if let ruleList { configuration.userContentController.add(ruleList) }
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        ShutPage.shutSideDoors(configuration.preferences)
        // A page nobody looks at still needs a width: at none, half of it counts as invisible. The panel gives it its own.
        let view = BrowserPageView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768), configuration: configuration)
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = true
        listen(to: view)
        return view
    }

    /// A click or key in the page is the person's: Pippa's own steps never go through the view.
    private func listen(to view: BrowserPageView) {
        guard !isOnline else { return }
        view.onPersonsHand = { [weak self, weak view] isNew in
            guard let self, let view, let tab = self.tab(of: view) else { return }
            // The click or key that takes the page from her says nothing about what her step had planned; the next one does.
            let takes = tab.isWorking && tab.hand != .persons
            self.personsHand(in: tab)
            if isNew, !takes { self.free(tab); self.publish() }
        }
        view.onPersonsScroll = { [weak self, weak view] in
            guard let self, let view, let tab = self.tab(of: view), tab.hold != nil, !tab.isWorking || tab.hand == .persons else { return }
            self.free(tab)
            self.publish()
        }
    }

    /// Switching chats switches the panel to that conversation's tab, and reloads an evicted tab when the panel is open.
    func selectConversation(_ id: String?, autoRestore: Bool = true) {
        guard !isOnline else { return }
        let tab = tab(for: id)
        touch(tab)
        if displayedKey != tab.key { displayedKey = tab.key }
        publish()
        if autoRestore, isOpen, tab.webView == nil, let url = tab.lastURL, tab.modelActions == 0, !ChatModel.shared.isAnswering {
            Task { await self.loadManually(url, in: tab, quietly: true) }
        }
    }

    /// The conversation has another name now (`nil`: the one not begun yet): its page goes on under it, as it stands.
    func renameConversation(_ old: String?, to new: String?) {
        guard !isOnline, let tab = tabs[key(for: old)], !tab.isWorking, tab.modelActions == 0,
              tabs[key(for: new)]?.hasContent != true, let place = order.firstIndex(of: tab.key) else { return }
        let wasDisplayed = displayedKey == tab.key
        tabs[tab.key] = nil
        tab.key = key(for: new)
        order[place] = tab.key
        order = order.enumerated().filter { $0.offset == place || $0.element != tab.key }.map(\.element)
        tabs[tab.key] = tab
        if wasDisplayed { displayedKey = tab.key }
        publish()
    }

    /// Drops a deleted conversation's tab so its view and strip entry do not linger. A step that Stop left in a slow page
    /// finds it gone and ends.
    func forgetConversation(_ id: String) {
        guard !isOnline, let tab = tabs[id] else { return }
        let wasDisplayed = displayedKey == id
        discard(tab)
        if wasDisplayed {
            displayedKey = Self.defaultKey
            isOpen = false
            publish()
        }
    }

    /// The strip's close button. A tab Pippa is using stays.
    func closeTab(_ key: String) {
        guard let tab = tabs[key], tab.modelActions == 0 else { return }
        discard(tab)
        if taskTabs[key] != nil { onTaskTabClosed?() }
    }

    /// Closes the shown tab's popup and returns to its page.
    func closePopup() {
        guard let tab = tabs[displayedKey] else { return }
        closePopupView(of: tab)
    }

    private func closePopupView(of tab: Tab) {
        guard let popup = tab.popupWebView else { return }
        let popupID = ObjectIdentifier(popup)
        tab.awaitingViews.remove(popupID)
        tab.activeNavigations[popupID] = nil
        popup.stopLoading()
        popup.navigationDelegate = nil
        popup.uiDelegate = nil
        popup.removeFromSuperview()
        tab.sites[popupID] = nil
        tab.filledIn[popupID] = nil
        tab.exempt[popupID] = nil
        tab.arriving.remove(popupID)
        tab.setOff.remove(popupID)
        tab.hold?.views.remove(popupID)
        if tab.hold?.views.isEmpty == true { free(tab) }
        tab.place = nil
        tab.popupWebView = nil
        // The refs belonged to what was shown.
        tab.latestSnapshot = nil
        publish()
    }

    // MARK: Panel

    func showHandoff(_ message: String, conversation: String? = nil) {
        let tab = tab(for: conversation)
        tab.handoffMessage = message
        // The page is the person's now, not something they took from her.
        endWork(in: tab)
        openIfInFront(tab)
        publish()
    }

    /// The person clicked Done on the banner.
    func finishHandoff() {
        tabs[displayedKey]?.handoffMessage = nil
        publish()
        if taskTabs[displayedKey] != nil { onTaskHandoffDone?(displayedKey) }
    }

    /// A web address typed by the person uses the panel without requiring an active AI turn.
    func navigateManually(_ text: String) async {
        guard !isOnline else { return }
        let tab = tab(key: displayedKey)
        guard isFree(tab) else {
            return setProblem(T("Wait for Pippa to finish before opening a website.", table: "Views"), in: tab)
        }
        guard let url = Self.webAddress(text) else {
            return setProblem(T("Enter a public website address, such as https://example.com.", table: "Views"), in: tab, .blocked)
        }
        await loadManually(url, in: tab)
    }

    /// "Open in Pippa" for a page the answer read (`front_read`, a source chip): the same guards as a typed address,
    /// in that conversation's tab.
    func openFromBridge(_ url: URL, in conversationID: String?) async {
        guard !isOnline, ProcessInfo.processInfo.environment["PIPPA_DEMO"] != "1" else { return }
        selectConversation(conversationID, autoRestore: false)
        let tab = tab(for: conversationID)
        isOpen = true
        guard isFree(tab) else {
            return setProblem(T("Wait for Pippa to finish before opening a website.", table: "Views"), in: tab)
        }
        guard PippaMCPBrowserTool.isAllowedURL(url) else {
            return setProblem(T("Enter a public website address, such as https://example.com.", table: "Views"), in: tab, .blocked)
        }
        await loadManually(url, in: tab)
    }

    /// Nobody else is about to use this tab: no answer runs, or the person has the page.
    private func isFree(_ tab: Tab) -> Bool { tab.modelActions == 0 && (tab.hand == .persons || (isTask(tab) ? !tab.isWorking : !ChatModel.shared.isAnswering)) }

    /// The person's own load: allowed public address, then rules, then (still nobody acting) the page.
    func loadManually(_ url: URL, in tab: Tab, quietly: Bool = false) async {
        if !quietly { setProblem(nil, in: tab) }
        tab.wishes += 1
        let wish = tab.wishes
        guard let host = PippaMCPBrowserTool.normalizedHost(url), PippaMCPBrowserTool.isAllowedURL(url),
              !(await resolvesToPrivateAddress(host)) else {
            if !quietly { setProblem(T("Enter a public website address, such as https://example.com.", table: "Views"), in: tab, .blocked) }
            return
        }
        do { try await installRules() }
        catch { if !quietly { setProblem(T("The website couldn’t be loaded. Try again.", table: "Views"), in: tab) }; return }
        // A page that does not answer would keep the next one waiting.
        await makeWay(tab)
        if tab.trouble == .stopped { setProblem(nil, in: tab) }
        guard tabs[tab.key] === tab, tab.wishes == wish else { return }
        guard isFree(tab) else {
            if !quietly { setProblem(T("Wait for Pippa to finish before opening a website.", table: "Views"), in: tab) }
            return
        }
        if quietly {
            guard tab.key == displayedKey, isOpen, tab.webView == nil else { return }
        }
        tab.manualNavigation = true
        closePopupView(of: tab)
        if !quietly, tab.key == displayedKey { isOpen = true }
        let view = materialize(tab)
        if isCrossDocumentDestination(url, from: view) { tab.leaves = .other }
        view.load(URLRequest(url: url))
        sync(tab)
    }

    static func webAddress(_ text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: { $0.isWhitespace }) else { return nil }
        if let scheme = URLComponents(string: text)?.scheme, !["http", "https"].contains(scheme.lowercased()) {
            let hostAndPort = URLComponents(string: "https://" + text)
            guard hostAndPort?.port != nil, hostAndPort?.host?.contains(".") == true else { return nil }
        }
        let address = text.contains("://") ? text : "https://" + text
        guard let url = URL(string: address), PippaMCPBrowserTool.isAllowedURL(url) else { return nil }
        return url
    }

    // The person's buttons over the page are their hand in it, like a click.
    func goBack() {
        guard let tab = tabs[displayedKey], let view = tab.shownView, let url = view.backForwardList.backItem?.url else { return }
        go(.backForward, to: url, in: tab) { view.goBack() }
    }
    func goForward() {
        guard let tab = tabs[displayedKey], let view = tab.shownView, let url = view.backForwardList.forwardItem?.url else { return }
        go(.backForward, to: url, in: tab) { view.goForward() }
    }
    func reload() {
        guard let tab = tabs[displayedKey] else { return }
        if let url = tab.failedURL, tab.trouble != nil { Task { await self.loadManually(url, in: tab) } }
        else if let view = tab.shownView, let url = Self.pageURL(view) { go(.reload, to: url, in: tab) { view.reload() } }
        else if tab.webView == nil, let url = tab.lastURL { Task { await self.loadManually(url, in: tab) } }
    }
    /// Out of the page as WebKit does it. A page that hangs lets nobody out: then a new view loads the address.
    private func go(_ way: WKNavigationType, to url: URL, in tab: Tab, _ leave: () -> Void) {
        personsHand(in: tab)
        if way == .reload || tab.shownView.map({ isCrossDocumentHistoryDestination(url, from: $0) }) == true { tab.leaves = way }
        leave()
        tab.wishes += 1
        let wish = tab.wishes
        Task {
            await makeWay(tab)
            // The step that hung there ends first.
            for _ in 0..<40 where tab.modelActions > 0 { try? await Task.sleep(for: .milliseconds(50)) }
            guard tab.webView == nil, tab.trouble == .stopped, tab.wishes == wish else { return }
            await loadManually(url, in: tab)
        }
    }
    func stop() { if let tab = tabs[displayedKey], let view = tab.shownView, !endLoad(of: view, in: tab) { view.stopLoading() } }

    /// Ends the load of a page that is on its way; a page that is there stays, with everything in it. Before a load has begun
    /// `stopLoading` does not end it for certain: WebKit goes on showing its address, and it may still come (macOS 27.2). So it is
    /// refused when WebKit asks about it, or stopped in the moment it begins.
    @discardableResult
    func endLoad(of view: WKWebView, in tab: Tab) -> Bool {
        let id = ObjectIdentifier(view)
        if tab.arriving.contains(id) { view.stopLoading(); return true }
        guard tab.awaitingViews.contains(id) || tab.ending.contains(id) else { return false }
        tab.ending.insert(id)
        return true
    }

    func setProblem(_ problem: String?, in tab: Tab, _ trouble: BrowserTrouble? = nil) {
        tab.navigationProblem = problem
        tab.trouble = trouble
        if problem == nil || trouble == .blocked { tab.failedURL = nil }
        publish()
    }

    static func pageURL(_ view: WKWebView) -> URL? { view.url.flatMap { $0.scheme?.lowercased() == "about" ? nil : $0 } }

    /// A view's callback: the tab remembers its page's address and title (for after an eviction), then the panel.
    func sync(_ tab: Tab, from view: WKWebView? = nil) {
        if let page = tab.webView, view == nil || view === page, let url = Self.pageURL(page) {
            tab.lastURL = url
            tab.lastTitle = page.title ?? ""
        }
        publish()
    }

    /// The shown tab's state for SwiftUI. Navigation callbacks fire often with nothing new: only changes are assigned,
    /// so SwiftUI redraws only then.
    func publish() {
        let tab = tabs[displayedKey]
        let view = tab?.shownView
        let url = view.flatMap(Self.pageURL)
        let title = url == nil ? "" : view?.title ?? ""
        if currentURL != url { currentURL = url }
        if pageTitle != title { pageTitle = title }
        if isLoading != (tab?.isLoading ?? false) { isLoading = tab?.isLoading ?? false }
        if canGoBack != (view?.canGoBack ?? false) { canGoBack = view?.canGoBack ?? false }
        if canGoForward != (view?.canGoForward ?? false) { canGoForward = view?.canGoForward ?? false }
        let loaded = view?.estimatedProgress ?? 0
        if progress != loaded { progress = loaded }
        if trouble != tab?.trouble { trouble = tab?.trouble }
        let arrived = view.map { tab?.sites[ObjectIdentifier($0)] != nil } ?? false
        if hasPage != arrived { hasPage = arrived }
        // Another page or another tab: its text goes with it.
        if article != nil, articlePage?.view != view.map(ObjectIdentifier.init) || articlePage?.url != url { closeReader() }
        if moment != tab?.moment { moment = tab?.moment }
        if isWorking != (tab?.isWorking ?? false) { isWorking = tab?.isWorking ?? false }
        if isPaused != (tab?.hand == .persons) { isPaused = tab?.hand == .persons }
        if file != tab?.file { file = tab?.file }
        if zoom != (tab?.zoom ?? 1) { zoom = tab?.zoom ?? 1 }
        if isKeptBack != (tab?.hold?.wanted.isEmpty == false) { isKeptBack = tab?.hold?.wanted.isEmpty == false }
        if isStuck != (tab?.isStuck ?? false) { isStuck = tab?.isStuck ?? false }
        placeModel.show(tab?.hand == .persons ? nil : tab?.place)
        if handoffMessage != tab?.handoffMessage { handoffMessage = tab?.handoffMessage }
        if navigationProblem != tab?.navigationProblem { navigationProblem = tab?.navigationProblem }
        if shownWebView !== view { shownWebView = view }
        let popup = tab?.popupWebView.map { popup in
            popup.url.flatMap(PippaMCPBrowserTool.normalizedHost).map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? ""
        }
        if popupHost != popup { popupHost = popup }
        let restorable = tab?.webView == nil ? tab?.lastURL : nil
        if restorableURL != restorable { restorableURL = restorable }
        let items = order.compactMap { key -> TabItem? in
            guard let tab = tabs[key], tab.hasContent else { return nil }
            let host = tab.lastURL.flatMap(PippaMCPBrowserTool.normalizedHost).map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 }
            let title = tab.lastTitle.isEmpty ? host ?? "" : tab.lastTitle
            return TabItem(id: key, title: title, waiting: tab.handoffMessage != nil)
        }
        if tabItems != items { tabItems = items }
    }

    private var articlePage: (view: ObjectIdentifier, url: URL?)?
    func showArticle(_ text: BrowserArticle) {
        articlePage = shownWebView.map { (ObjectIdentifier($0), currentURL) }
        article = text
    }
    func closeReader() { article = nil; articlePage = nil }

    // MARK: BrowserOperating

    func currentSnapshot() async -> BrowserSnapshot? { await currentSnapshot(conversation: nil) }

    func currentSnapshot(conversation: String?) async -> BrowserSnapshot? { tabs[key(for: conversation)]?.latestSnapshot }

    func perform(_ action: BrowserAction) async throws -> BrowserSnapshot? { try await perform(action, conversation: nil) }

    func perform(_ action: BrowserAction, conversation: String?) async throws -> BrowserSnapshot? {
        let tab = tab(for: conversation)
        // They took the page a moment ago: whatever this was, it is not done to a page in their hands.
        if tab.hand == .persons { throw BrowserError.takenOver }
        tab.modelActions += 1
        defer { tab.modelActions -= 1; stepEnded(in: tab) }
        touch(tab)
        tab.manualNavigation = false
        setProblem(nil, in: tab)
        // Without the block no step goes without its card.
        if case .held = action { do { try await installHoldRules() } catch { throw BrowserError.leftSite } }
        do { return try await Self.$begun.withValue(tab.halts) { try begin(action, in: tab); return try await run(action, in: tab) } } catch {
            // Whatever ended the step: a file she asked about is still hers, so she waits for the answer and for the file.
            while waitsForFile(tab) { try? await Task.sleep(for: .milliseconds(50)) }
            throw error
        }
    }

    private func run(_ action: BrowserAction, in tab: Tab) async throws -> BrowserSnapshot? {
        switch action {
        case .open(let url):
            guard PippaMCPBrowserTool.isAllowedURL(url), let host = PippaMCPBrowserTool.normalizedHost(url) else {
                throw BrowserError.blockedAddress
            }
            if await resolvesToPrivateAddress(host) { throw BrowserError.blockedAddress }
            try await installRules()
            if tab.isStuck { await makeWay(tab) }
            if tab.isHalted { throw BrowserError.takenOver }
            guard tabs[tab.key] === tab else { throw BrowserError.failed }
            openIfInFront(tab)
            // Pippa opens addresses in the tab itself, never in a window the page opened.
            closePopupView(of: tab)
            let view = materialize(tab)
            tab.preapprovedPopupURL = nil
            let viewID = ObjectIdentifier(view)
            if isCrossDocumentDestination(url, from: view) { tab.awaitingViews.insert(viewID) } else { tab.awaitingViews.remove(viewID) }
            tab.blockedNavigation = false; tab.declinedNavigation = false; tab.navigationFailed = false
            if tab.awaitingViews.contains(viewID) { tab.leaves = .other }
            view.load(URLRequest(url: url))
            await settle(tab, after: .milliseconds(150), timeout: .seconds(15))
            if tab.isHalted { throw BrowserError.takenOver }
            if tab.blockedNavigation { throw BrowserError.blockedAddress }
            if tab.declinedNavigation { throw BrowserError.declinedNavigation }
            if tab.navigationFailed { throw BrowserError.failed }
        case .snapshot:
            break
        case .wait(let limit):
            guard let view = tab.shownView, Self.pageURL(view) != nil else { throw BrowserError.nothingOpen }
            await quiet(tab, first: min(limit, .milliseconds(2500)), limit: limit)
            await drainPending(tab, timeout: .seconds(5))
        case .scroll(let to, let ref, let snapshotId):
            let view = try await scroll(tab, to, ref: ref, snapshotId: snapshotId)
            var snapshot = try await capture(tab)
            snapshot.view = await onScreen(view)
            snapshot.unsent = tab.hold?.unsent
            tab.latestSnapshot = snapshot
            return snapshot
        case .press, .click, .fill, .select, .form:
            try await lifted(tab) { try await act(action, in: tab) }
        case .held(let step):
            try await act(step, in: tab)
        case .again(let step):
            try await again(step, in: tab, stays: false)
        case .freed(.again(let step)):
            try await again(step, in: tab, stays: true)
        case .freed(let step):
            try await freed(tab)
            try await act(step, in: tab)
        case .back:
            guard let view = tab.shownView, Self.pageURL(view) != nil else { throw BrowserError.nothingOpen }
            tab.blockedNavigation = false; tab.declinedNavigation = false; tab.navigationFailed = false
            if view.canGoBack {
                if let backURL = view.backForwardList.backItem?.url, isCrossDocumentHistoryDestination(backURL, from: view) {
                    tab.awaitingViews.insert(ObjectIdentifier(view))
                    tab.leaves = .backForward
                }
                view.goBack()
                await settle(tab, after: .milliseconds(150), timeout: .seconds(10))
            }
            if tab.blockedNavigation { throw BrowserError.blockedAddress }
            if tab.declinedNavigation { throw BrowserError.declinedNavigation }
        case .close:
            // Only this conversation's tab: other conversations keep theirs.
            if tab.key == displayedKey { isOpen = false }
            discard(tab)
            if isTask(tab) { onTaskTabClosed?() }
            return nil
        }
        if tab.isHalted { throw BrowserError.takenOver }
        if tab.leftFile { tab.leftFile = false; throw BrowserError.file }
        let files = filesOfStep(tab)
        // An address that is a file leaves no page behind.
        if !files.isEmpty, tab.shownView.flatMap(Self.pageURL) == nil, case .open(let url) = action {
            var snapshot = BrowserSnapshot(snapshotId: "file", url: url.absoluteString, title: "", text: "", refs: [])
            snapshot.files = files
            return snapshot
        }
        var snapshot = try await capture(tab)
        snapshot.files = files
        snapshot.unsent = tab.hold?.unsent
        return snapshot
    }

    func drainPending(_ tab: Tab, timeout: Duration) async {
        var deadline = ContinuousClock.now + timeout
        while !Task.isCancelled, !tab.isHalted {
            if !tab.pendingPopupTasks.isEmpty {
                for task in Array(tab.pendingPopupTasks.values) { await task.value }
                // Confirmation or popup waits do not consume the post-approval page-load timeout.
                deadline = ContinuousClock.now + timeout
                continue
            }
            if waitsForFile(tab) {
                try? await Task.sleep(for: .milliseconds(50))
                deadline = ContinuousClock.now + timeout
                continue
            }
            if tab.pendingPolicyDecisions > 0 {
                try? await Task.sleep(for: .milliseconds(50))
                deadline = ContinuousClock.now + timeout
                continue
            }
            let hasActiveNavigation = tab.activeNavigations.values.contains { !$0.isEmpty }
            if !tab.awaitingViews.isEmpty || hasActiveNavigation || tab.isLoading, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(50))
                continue
            }
            break
        }
    }

    /// Waits for confirmations, popups and page loads (bounded after approval), so the tool sees any navigation decision.
    func settle(_ tab: Tab, after delay: Duration, timeout: Duration) async {
        try? await Task.sleep(for: delay)
        await drainPending(tab, timeout: timeout)
        // Many pages draw themselves, or their cookie notice, only after they have loaded.
        await quiet(tab, first: .milliseconds(400), limit: .milliseconds(1500))
        await drainPending(tab, timeout: timeout)
        sync(tab)
    }

    func act(_ step: BrowserAction, in tab: Tab) async throws {
        switch step {
        case .press(let key, let ref, let id): try await act(tab, "press", ref: ref ?? "", snapshotId: id, text: key.rawValue)
        case .click(let ref, let id): try await act(tab, "click", ref: ref, snapshotId: id, text: "")
        case .fill(let ref, let text, let id): try await act(tab, "fill", ref: ref, snapshotId: id, text: text)
        case .select(let ref, let value, let id): try await act(tab, "select", ref: ref, snapshotId: id, text: value)
        case .form(let fields, let submit, let id): try await act(tab, "form", ref: submit ?? "", snapshotId: id, text: "", fields: fields)
        default: throw BrowserError.failed
        }
    }

    private func act(_ tab: Tab, _ kind: String, ref: String, snapshotId: String?, text: String, fields: [BrowserFormField] = []) async throws {
        guard let view = tab.shownView, Self.pageURL(view) != nil else { throw BrowserError.nothingOpen }
        guard let snapshotId = snapshotId ?? tab.latestSnapshot?.snapshotId else { throw BrowserError.staleRef }
        tab.awaitingViews.remove(ObjectIdentifier(view))
        tab.blockedNavigation = false; tab.declinedNavigation = false; tab.navigationFailed = false
        let steps: [[String: Any]] = fields.map { ["ref": $0.ref, "kind": $0.choose ? "select" : "fill", "text": $0.text, "isPrivate": $0.isPrivate] }
        let start = await pulse(view)
        await frame(tab, fields.first?.ref ?? ref, snapshotId: snapshotId)
        if tab.isHalted { throw BrowserError.takenOver }
        let arguments: [String: Any] = ["kind": kind, "ref": ref, "snapshotId": snapshotId, "text": text, "fields": steps, "shown": isSeen(tab), "halts": Self.begun ?? tab.halts]
        // Before the step: it may bring another page, and that one has none of it.
        let viewID = ObjectIdentifier(view), before = tab.filledIn[viewID], entries = fields.flatMap(\.entries)
        if !entries.isEmpty { tab.filledIn[viewID] = Array(Set((before ?? []) + entries)).sorted() }
        let reply = await ask(view, Self.actionScript, arguments)
        // Refused before the first letter.
        if ["stale", "password", "option"].contains(reply?["error"] as? String), tab.filledIn[viewID] != nil { tab.filledIn[viewID] = before }
        if reply == nil, tab.isHalted { throw BrowserError.takenOver }
        switch reply?["error"] as? String {
        case nil where reply?["ok"] as? Bool == true: break
        case "stale": throw BrowserError.staleRef
        case "password": throw BrowserError.passwordField
        case "option": throw BrowserError.noSuchOption
        case "halted": throw BrowserError.takenOver
        default:
            // The step may have changed the page before it stopped: its refs are no longer trusted.
            tab.latestSnapshot = nil
            throw BrowserError.failed
        }
        tab.latestSnapshot = nil
        await settle(tab, since: start, expects: ["click", "form", "press"].contains(kind))
        if tab.hold?.wantsAway == true { tab.hold?.wantsAway = false; throw BrowserError.leftSite }
        if tab.isHalted { throw BrowserError.takenOver }
        if tab.blockedNavigation { throw BrowserError.blockedAddress }
        if tab.declinedNavigation { throw BrowserError.declinedNavigation }
    }

    func capture(_ tab: Tab) async throws -> BrowserSnapshot {
        guard let view = tab.shownView, let url = Self.pageURL(view) else { throw tab.trouble == .stopped ? BrowserError.failed : .nothingOpen }
        counter += 1
        let id = "s\(counter)-" + UUID().uuidString.prefix(8).lowercased()
        let arguments: [String: Any] = ["snapshotId": id, "maxRefs": PippaMCPBrowserTool.maxRefs, "maxText": PippaMCPBrowserTool.maxPageText]
        guard let raw = await ask(view, Self.snapshotScript, arguments) else { throw tab.isHalted ? BrowserError.takenOver : .failed }
        // The tab was closed or evicted, or its popup came or went, while the page was read: these refs are not its own.
        guard tabs[tab.key] === tab, tab.shownView === view else { throw BrowserError.staleRef }
        let refs = (raw["refs"] as? [[String: Any]] ?? []).compactMap { item -> BrowserElementRef? in
            guard let ref = item["ref"] as? String else { return nil }
            let type = item["type"] as? String
            let sensitive = (item["sensitive"] as? Bool ?? false) || type?.lowercased() == "password"
            return BrowserElementRef(ref: ref, role: item["role"] as? String ?? "", name: item["name"] as? String ?? "", type: type,
                                     value: sensitive ? nil : item["value"] as? String, sensitive: sensitive,
                                     submitsForm: item["submitsForm"] as? Bool ?? false, formAction: item["formAction"] as? String,
                                     href: item["href"] as? String)
        }
        var snapshot = BrowserSnapshot(snapshotId: id, url: (raw["url"] as? String) ?? url.absoluteString, title: raw["title"] as? String ?? "",
                                       text: raw["text"] as? String ?? "", refs: refs, truncated: raw["truncated"] as? Bool ?? false,
                                       loginDetected: raw["loginDetected"] as? Bool ?? false,
                                       captchaDetected: raw["captchaDetected"] as? Bool ?? false)
        let facts = raw["facts"] as? [[String: Any]] ?? []
        if facts.count == snapshot.refs.count { for (index, item) in facts.enumerated() { snapshot.refs[index].facts = Self.facts(item) } }
        snapshot.filledIn = Array(Set(tab.filledIn.values.joined())).sorted()
        tab.latestSnapshot = snapshot
        sync(tab)
        return snapshot
    }

    // MARK: Guards

    static let localContentRuleJSON: String = {
        let quad = "\\\\.[0-9]+\\\\.[0-9]+\\\\.[0-9]+\\\\.*[:/]"
        let pair = "\\\\.[0-9]+\\\\.[0-9]+\\\\.*[:/]"
        let hosts = [
            "[^/]*@",
            "[^./:]+\\\\.*[:/]",
            "[^/]*\\\\.localhost\\\\.*[:/]",
            "[^/]*\\\\.local\\\\.*[:/]",
            "[^/]*\\\\.internal\\\\.*[:/]",
            "[^/]*\\\\.lan\\\\.*[:/]",
            "[^/]*\\\\.home\\\\.arpa\\\\.*[:/]",
            "[^/]*\\\\.arpa\\\\.*[:/]",
            "[^/]*\\\\.localdomain\\\\.*[:/]",
            "fritz\\\\.box\\\\.*[:/]",
            "[^/]*\\\\.fritz\\\\.box\\\\.*[:/]",
            "\\\\[",
            "[0-9]+\\\\.[0-9]+\\\\.*[:/]",
            "[0-9]+\\\\.[0-9]+\\\\.[0-9]+\\\\.*[:/]",
            "0[0-9]+\\\\.[0-9]+\\\\.[0-9]+\\\\.[0-9]+\\\\.*[:/]",
            "[0-9]+\\\\.0[0-9]+\\\\.[0-9]+\\\\.[0-9]+\\\\.*[:/]",
            "[0-9]+\\\\.[0-9]+\\\\.0[0-9]+\\\\.[0-9]+\\\\.*[:/]",
            "[0-9]+\\\\.[0-9]+\\\\.[0-9]+\\\\.0[0-9]+\\\\.*[:/]",
            "0x[0-9a-f]+\\\\.[0-9]+\\\\.*[:/]",
            "0x[0-9a-f]+\\\\.0x[0-9a-f]+\\\\.*[:/]",
            "[0-9]+\\\\.0x[0-9a-f]+\\\\.*[:/]",
            "0x[0-9a-f]+\\\\.[0-9]+\\\\.[0-9]+\\\\.*[:/]",
            "[0-9]+\\\\.0x[0-9a-f]+\\\\.[0-9]+\\\\.*[:/]",
            "[0-9]+\\\\.[0-9]+\\\\.0x[0-9a-f]+\\\\.*[:/]",
            "0x[0-9a-f]+\\\\.[0-9a-fx]+\\\\.[0-9a-fx]+\\\\.[0-9a-fx]+\\\\.*[:/]",
            "[0-9]+\\\\.0x[0-9a-f]+\\\\.[0-9a-fx]+\\\\.[0-9a-fx]+\\\\.*[:/]",
            "[0-9]+\\\\.[0-9]+\\\\.0x[0-9a-f]+\\\\.[0-9a-fx]+\\\\.*[:/]",
            "[0-9]+\\\\.[0-9]+\\\\.[0-9]+\\\\.0x[0-9a-f]+\\\\.*[:/]",
            "0" + quad, "10" + quad, "127" + quad, "192\\\\.168" + pair, "169\\\\.254" + pair,
            "172\\\\.1[6-9]" + pair, "172\\\\.2[0-9]" + pair, "172\\\\.3[01]" + pair,
            "100\\\\.6[4-9]" + pair, "100\\\\.[7-9][0-9]" + pair, "100\\\\.1[01][0-9]" + pair, "100\\\\.12[0-7]" + pair,
            "22[4-9]" + quad, "23[0-9]" + quad, "24[0-9]" + quad, "25[0-5]" + quad,
        ]
        let rules = hosts.map { #"{"trigger":{"url-filter":"^[a-z]+://"# + $0 + #""},"action":{"type":"block"}}"# }
        return "[" + rules.joined(separator: ",") + "]"
    }()

    /// Subresources (images, scripts, fetch) are not navigations: block this Mac and private networks for them too.
    private func installRules() async throws {
        guard ruleList == nil else { return }
        if let installingRules { return try await installingRules.value }
        let task = Task { @MainActor in
            guard let list = try await WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: "PippaBrowserLocalBlock", encodedContentRuleList: Self.localContentRuleJSON) else {
                throw BrowserError.failed
            }
            for tab in tabs.values { for content in contents(of: tab) { content.add(list) } }
            ruleList = list
        }
        installingRules = task
        // A failed compile is tried again by the next caller.
        defer { installingRules = nil }
        try await task.value
    }

    func allowNavigation(_ url: URL, in tab: Tab, mainFrame: Bool, isPopup: Bool, confirmHost: Bool = true, view: WKWebView? = nil) async -> Bool {
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "about" { return !isPopup }
        if !mainFrame && !isPopup && (scheme == "blob" || scheme == "data") { return true }
        guard PippaMCPBrowserTool.isAllowedURL(url), let host = PippaMCPBrowserTool.normalizedHost(url),
              !(await resolvesToPrivateAddress(host)) else {
            if mainFrame || isPopup {
                tab.blockedNavigation = true
                // Their own click led there: without a word it would look as if nothing had happened.
                if tab.manualNavigation { setProblem(BrowserTrouble.blocked.text, in: tab, .blocked) }
            }
            return false
        }
        // The person's own browsing (a typed address, Open in Pippa) needs no card; neither does their sign-in.
        // Out of their sight a task's page goes nowhere in their name, whoever loaded it.
        let isTheirs = isInSight(tab) || !isPopup && view.map { tab.setOff.contains(ObjectIdentifier($0)) } == true
        if confirmHost && (mainFrame || isPopup) && (!tab.manualNavigation || isTask(tab) && !isTheirs) {
            if let task = taskTabs[tab.key] {
                let goes = task.mayGo(to: url, personsStep: isTheirs && tab.handoffMessage != nil)
                if !goes { tab.declinedNavigation = true }
                return goes
            }
            guard let authorizeNavigation else {
                tab.declinedNavigation = true
                return false
            }
            if !(await authorizeNavigation(url, tab.key, tab.handoffMessage != nil)) {
                tab.declinedNavigation = true
                return false
            }
        }
        return true
    }

    private func isCrossDocumentDestination(_ url: URL, from view: WKWebView) -> Bool {
        let scheme = url.scheme?.lowercased() ?? ""
        guard scheme == "http" || scheme == "https" else { return false }
        guard url.fragment != nil,
              let current = view.url,
              var destination = URLComponents(url: url, resolvingAgainstBaseURL: true),
              var currentComponents = URLComponents(url: current, resolvingAgainstBaseURL: true) else { return true }
        destination.fragment = nil
        currentComponents.fragment = nil
        return destination.string != currentComponents.string
    }

    private func isCrossDocumentHistoryDestination(_ url: URL, from view: WKWebView) -> Bool {
        let scheme = url.scheme?.lowercased() ?? ""
        guard scheme == "http" || scheme == "https" else { return false }
        guard let current = view.url,
              url.fragment != nil || current.fragment != nil,
              var destination = URLComponents(url: url, resolvingAgainstBaseURL: true),
              var currentComponents = URLComponents(url: current, resolvingAgainstBaseURL: true) else { return true }
        destination.fragment = nil
        currentComponents.fragment = nil
        return destination.string != currentComponents.string
    }

    private func isCrossDocumentMainAction(_ action: WKNavigationAction, in view: WKWebView) -> Bool {
        guard !action.shouldPerformDownload, let url = action.request.url else { return false }
        let scheme = url.scheme?.lowercased() ?? ""
        guard scheme == "http" || scheme == "https" else { return false }
        if action.navigationType == .reload || action.navigationType == .formSubmitted
            || (action.request.httpMethod ?? "GET").uppercased() != "GET" { return true }
        return isCrossDocumentDestination(url, from: view)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        let policy = await policy(for: navigationAction, in: webView)
        if policy == .allow, navigationAction.targetFrame?.isMainFrame == true, let tab = tab(of: webView) { exempt(preferences, for: ObjectIdentifier(webView), in: tab) }
        return (policy, preferences)
    }

    private func policy(for navigationAction: WKNavigationAction, in webView: WKWebView) async -> WKNavigationActionPolicy {
        // A view that left the pool (evicted, closed) loads nothing more.
        guard let tab = tab(of: webView) else { return .cancel }
        tab.pendingPolicyDecisions += 1
        defer { tab.pendingPolicyDecisions -= 1 }
        let viewID = ObjectIdentifier(webView)
        let hasActiveForView = !(tab.activeNavigations[viewID]?.isEmpty ?? true)
        guard let url = navigationAction.request.url else {
            if !hasActiveForView { tab.awaitingViews.remove(viewID) }
            return .cancel
        }
        let isPopup = navigationAction.targetFrame == nil
        let mainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        if mainFrame, !isPopup, tab.ending.remove(viewID) != nil, [.other, .backForward, .reload].contains(navigationAction.navigationType) {
            tab.awaitingViews.remove(viewID); tab.leaves = nil
            return .cancel
        }
        guard holds(navigationAction, to: url, in: tab, view: webView) else {
            if !hasActiveForView { tab.awaitingViews.remove(viewID) }
            return .cancel
        }
        // A file the page made itself (`blob:`, `data:`): it comes from no address, and it never takes the page's place.
        if ["blob", "data"].contains(url.scheme?.lowercased()), mainFrame || navigationAction.shouldPerformDownload {
            if !hasActiveForView { tab.awaitingViews.remove(viewID) }
            return takesFile(tab) ? .download : .cancel
        }
        let skipConfirm = !isPopup && mainFrame && tab.preapprovedPopupURL == url, halts = tab.halts
        if skipConfirm { tab.preapprovedPopupURL = nil }
        // While that was looked up or asked about, Stop or the person's hand may have ended what wanted to load this.
        guard await allowNavigation(url, in: tab, mainFrame: mainFrame, isPopup: isPopup, confirmHost: !skipConfirm, view: webView), !mainFrame && !isPopup || tab.halts == halts,
              tab.webView === webView || tab.popupWebView === webView else {
            let stillActive = !(tab.activeNavigations[viewID]?.isEmpty ?? true)
            if mainFrame && !isPopup { tab.ending.remove(viewID); if !stillActive { tab.awaitingViews.remove(viewID); tab.leaves = nil } }
            // A popup whose first page is refused (still empty or about:blank) closes again, back to its tab.
            if webView === tab.popupWebView, Self.pageURL(webView) == nil { closePopupView(of: tab) }
            return .cancel
        }
        if navigationAction.shouldPerformDownload { return takesFile(tab) ? .download : .cancel }
        if isPopup {
            tab.preapprovedPopupURL = url
            // Online, and a popup's own popups: the same view, never a new window.
            if isOnline || webView === tab.popupWebView {
                tab.awaitingViews.insert(viewID)
                webView.load(navigationAction.request)
                return .cancel
            }
            // A local tab: WebKit asks for the popup's view next (`createWebViewWith`), so `window.opener` stays.
            return .allow
        }
        let stillActive = !(tab.activeNavigations[viewID]?.isEmpty ?? true)
        if mainFrame && !stillActive && isCrossDocumentMainAction(navigationAction, in: webView) {
            tab.awaitingViews.insert(viewID)
        }
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard let tab = tab(of: webView) else { return .cancel }
        tab.pendingPolicyDecisions += 1
        defer { tab.pendingPolicyDecisions -= 1 }
        guard let url = navigationResponse.response.url else { return .cancel }
        guard await allowNavigation(url, in: tab, mainFrame: navigationResponse.isForMainFrame, isPopup: false, view: webView) else { return .cancel }
        if Self.isFile(navigationResponse) {
            if tab.isHeld, tab.leaves == nil || !navigationResponse.isForMainFrame { tab.hold?.wantsAway = true; return .cancel }
            return takesFile(tab) ? .download : .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        if isOnline && challenge.protectionSpace.authenticationMethod != NSURLAuthenticationMethodServerTrust {
            return (.cancelAuthenticationChallenge, nil)
        }
        return (.performDefaultHandling, nil)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let tab = tab(of: webView) else { return nil }
        if tab.isHeld { tab.hold?.wantsAway = true; return nil }
        let url = navigationAction.request.url
        if isOnline || webView === tab.popupWebView {
            // Online browsing never opens a second view: the page loads in the same one, after the same checks.
            guard let url else { return nil }
            let id = UUID()
            tab.pendingPopupTasks[id] = Task { @MainActor [weak self, weak tab] in
                defer { tab?.pendingPopupTasks.removeValue(forKey: id) }
                guard let self, let tab, let view = tab.shownView, view === webView else { return }
                guard await self.allowNavigation(url, in: tab, mainFrame: true, isPopup: true), tab.shownView === view else { return }
                tab.preapprovedPopupURL = url
                tab.awaitingViews.insert(ObjectIdentifier(view))
                view.load(navigationAction.request)
            }
            return nil
        }
        // Checked now (the view is needed synchronously); its every navigation and redirect then passes
        // `allowNavigation` like the tab's own.
        if let url, url.absoluteString.lowercased() != "about:blank", !PippaMCPBrowserTool.isAllowedURL(url) {
            tab.blockedNavigation = true
            return nil
        }
        closePopupView(of: tab)
        // WebKit's own configuration: the popup shares the opener's process, so `window.opener` and `postMessage` work.
        let popup = BrowserPageView(frame: webView.frame, configuration: configuration)
        listen(to: popup)
        popup.navigationDelegate = self
        popup.uiDelegate = self
        popup.allowsBackForwardNavigationGestures = true
        if let ruleList, popup.configuration.userContentController !== tab.webView?.configuration.userContentController {
            popup.configuration.userContentController.add(ruleList)
        }
        tab.popupWebView = popup
        tab.latestSnapshot = nil
        if tab.key == displayedKey, !isTask(tab) { isOpen = true }
        publish()
        return popup
    }

    /// `window.close()` in the popup (a sign-in that finished): back to the tab's page.
    func webViewDidClose(_ webView: WKWebView) {
        guard let tab = tab(of: webView), tab.popupWebView === webView else { return }
        closePopupView(of: tab)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard let tab = tab(of: webView) else { return }
        let viewID = ObjectIdentifier(webView)
        tab.awaitingViews.remove(viewID)
        tab.arriving.insert(viewID)
        if isTask(tab), isInSight(tab) { tab.setOff.insert(viewID) }
        if tab.ending.remove(viewID) != nil { webView.stopLoading() }
        if let navigation { tab.activeNavigations[viewID, default: []].insert(ObjectIdentifier(navigation)) }
        sync(tab, from: webView)
    }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard let tab = tab(of: webView) else { return }
        tab.awaitingViews.remove(ObjectIdentifier(webView))
        tab.setOff.remove(ObjectIdentifier(webView))
        tab.navigationProblem = nil
        tab.trouble = nil
        tab.failedURL = nil
        // A new document: refs of the old one are gone, and so is the element the frame stood on.
        tab.latestSnapshot = nil
        tab.place = nil
        let viewID = ObjectIdentifier(webView)
        tab.arriving.remove(viewID)
        tab.exempt[viewID] = tab.comingExempt.removeValue(forKey: viewID)
        tab.filledIn[viewID] = nil
        tab.leaves = nil
        tab.isStuck = false
        tab.hold?.views.remove(viewID)
        if tab.hold?.views.isEmpty != false { free(tab) }
        arrived(webView, in: tab)
        sync(tab, from: webView)
    }
    /// The one moment a view moves to another address, or another site: its page has arrived. A tab's page and its popup
    /// each come here on their own; inside one document no page can change its site.
    private func arrived(_ view: WKWebView, in tab: Tab) {
        guard let url = Self.pageURL(view) else { return }
        tab.sites[ObjectIdentifier(view)] = url
        onArrival?(url, tab.key)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard let tab = tab(of: webView) else { return }
        tab.latestSnapshot = nil
        tab.place = nil
        tab.awaitingViews.remove(ObjectIdentifier(webView))
        tab.arriving.remove(ObjectIdentifier(webView))
        tab.setOff.remove(ObjectIdentifier(webView))
        tab.activeNavigations[ObjectIdentifier(webView)] = nil
        tab.navigationFailed = true
        tab.failedURL = Self.pageURL(webView) ?? tab.lastURL
        tab.trouble = .stopped
        tab.navigationProblem = BrowserTrouble.stopped.text
        sync(tab, from: webView)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let tab = tab(of: webView) else { return }
        let viewID = ObjectIdentifier(webView)
        tab.awaitingViews.remove(viewID)
        if let navigation { tab.activeNavigations[viewID]?.remove(ObjectIdentifier(navigation)) }
        sync(tab, from: webView)
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard let tab = tab(of: webView) else { return }
        let viewID = ObjectIdentifier(webView)
        tab.awaitingViews.remove(viewID)
        if let navigation { tab.activeNavigations[viewID]?.remove(ObjectIdentifier(navigation)) }
        failed(error, in: tab, from: webView)
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard let tab = tab(of: webView) else { return }
        let viewID = ObjectIdentifier(webView)
        tab.awaitingViews.remove(viewID)
        if let navigation { tab.activeNavigations[viewID]?.remove(ObjectIdentifier(navigation)) }
        failed(error, in: tab, from: webView)
    }

    /// A load replaced by another one (a redirect by script, a policy decision) is no failure.
    private func failed(_ error: Error, in tab: Tab, from view: WKWebView) {
        tab.setOff.remove(ObjectIdentifier(view))
        let error = error as NSError
        tab.leaves = nil
        tab.arriving.remove(ObjectIdentifier(view))
        let replaced = (error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled)
            || (error.domain == "WebKitErrorDomain" && error.code == 102)
        if !replaced {
            tab.navigationFailed = true
            tab.trouble = BrowserTrouble(error)
            tab.failedURL = (error.userInfo[NSURLErrorFailingURLErrorKey] as? URL) ?? Self.pageURL(view)
            tab.navigationProblem = tab.trouble?.text
        }
        sync(tab, from: view)
    }

    // MARK: Page scripts (isolated content world)

    private static let sharedPageHelpers = BrowserPageScripts.structure + #"""

    const clean = (text, limit) => String(text || '').replace(/\s+/g, ' ').trim().slice(0, limit);
    const visible = (el) => {
      const box = el.getBoundingClientRect();
      if (box.width <= 0 || box.height <= 0) return false;
      const style = getComputedStyle(el);
      return style.visibility !== 'hidden' && style.display !== 'none' && Number(style.opacity) !== 0;
    };
    const typeOf = (el) => el.tagName === 'INPUT' ? String(el.type || 'text').toLowerCase() : null;
    const roleOf = (el) => {
      const role = el.getAttribute('role');
      if (role) return role;
      switch (el.tagName) {
        case 'A': return 'link';
        case 'BUTTON': return 'button';
        case 'SELECT': return 'combobox';
        case 'TEXTAREA': return 'textbox';
      }
      const type = typeOf(el);
      if (['button', 'submit', 'reset', 'image'].includes(type)) return 'button';
      if (type === 'checkbox' || type === 'radio') return type;
      return type === null && !el.isContentEditable ? 'button' : 'textbox';
    };
    const textFromIds = (el, attr) => {
      const ids = el.getAttribute(attr);
      if (!ids) return '';
      return ids.split(/\s+/).map((id) => {
        const target = document.getElementById(id);
        return target ? (target.innerText || target.textContent || '') : '';
      }).join(' ').trim();
    };
    const labelOf = (el) => {
      const aria = el.getAttribute('aria-label');
      if (aria) return aria;
      const by = textFromIds(el, 'aria-labelledby');
      if (by) return by;
      if (el.labels && el.labels.length) {
        const text = Array.from(el.labels).map((label) => label.innerText || label.textContent || '').join(' ').trim();
        if (text) return text;
      }
      const type = typeOf(el);
      const own = type && ['submit', 'button', 'reset'].includes(type) ? el.value : el.innerText;
      return own || el.getAttribute('placeholder') || el.getAttribute('title') || el.getAttribute('alt') || pictureName(el) || el.getAttribute('name') || '';
    };
    const isSensitive = (el) => {
      const type = typeOf(el);
      if (type === 'password') return true;
      const ac = String(el.getAttribute('autocomplete') || '').toLowerCase().split(/\s+/).filter(Boolean);
      if (ac.some((token) => token === 'one-time-code' || token === 'current-password' || token === 'new-password')) return true;
      const nonText = ['hidden', 'button', 'submit', 'reset', 'image', 'checkbox', 'radio', 'file'];
      const isTextControl = el.tagName === 'TEXTAREA' || el.isContentEditable || (el.tagName === 'INPUT' && !nonText.includes(type));
      if (!isTextControl) return false;
      const hints = [
        labelOf(el),
        textFromIds(el, 'aria-labelledby'),
        textFromIds(el, 'aria-describedby'),
        el.getAttribute('name'),
        el.id,
        el.getAttribute('aria-label'),
        el.getAttribute('aria-description'),
        el.getAttribute('placeholder'),
        el.getAttribute('title'),
        el.labels ? Array.from(el.labels).map((l) => l.innerText || l.textContent || '').join(' ') : ''
      ].join(' ');
      return /(^|[^a-z0-9])(otp|totp|2fa|mfa|two[-_ ]?factor|2[-_ ]?factor|zwei[-_ ]?faktor|one[-_ ]?time[-_ ]?code|passcode|security[-_ ]?(code|pin)|verification[-_ ]?(code|pin)|auth[-_ ]?code|best[aä]tigungscode|einmalcode|sicherheitscode|tan)([^a-z0-9]|$)/i.test(hints);
    };
    const selectSignature = (el) => el.tagName === 'SELECT'
      ? Array.from(el.options).map((o) => o.value + ':' + o.text.trim()).join('\n')
      : null;
    const resolvedHref = (el) => {
      if (!el) return null;
      if (typeof el.href === 'string') return el.href;
      return el.href && typeof el.href.baseVal === 'string' ? el.href.baseVal : null;
    };
    const resolvedFormAction = (el) => {
      if (typeof el.formAction === 'string' && el.hasAttribute('formaction')) return el.formAction;
      if (el.form) return String(Object.getOwnPropertyDescriptor(HTMLFormElement.prototype, 'action')?.get?.call(el.form) ?? '');
      if (typeof el.action === 'string') return el.action;
      return null;
    };
    const metaOf = (el) => ({
      url: location.href,
      baseURI: document.baseURI,
      baseTarget: document.querySelector('base[target]')?.getAttribute('target') ?? null,
      tagName: el.tagName,
      role: roleOf(el),
      type: typeOf(el),
      buttonType: el.tagName === 'BUTTON' ? String(el.type || 'submit').toLowerCase() : null,
      name: clean(labelOf(el), 80),
      hrefAttr: el.getAttribute('href'),
      href: resolvedHref(el),
      ancestorHref: resolvedHref(el.closest('a[href]')),
      formactionAttr: el.getAttribute('formaction'),
      formAction: resolvedFormAction(el),
      formActionAttr: el.form ? (el.form.getAttribute('action') ?? '') : null,
      target: el.getAttribute('target'),
      formTarget: el.getAttribute('formtarget'),
      formTargetAttr: el.form ? (el.form.getAttribute('target') ?? '') : null,
      options: selectSignature(el),
      structure: JSON.stringify(factsOf(el)),
    });
    """#

    /// Up to `maxRefs` visible interactive elements, bounded readable text, login/2FA and CAPTCHA signs. Sensitive
    /// values (passwords and verification codes) are never read.
    static let snapshotScript = sharedPageHelpers + #"""
    const refs = new Map();
    const meta = new Map();
    const out = [];
    const facts = [];
    let login = false;
    const candidates = deep(controls + ', ' + clickable).filter((el) => typeOf(el) !== 'hidden' && !el.disabled && usable(el) && isTarget(el));
    // More than fit: what is on screen first, still in the page's order.
    let chosen = new Set(candidates);
    if (candidates.length > maxRefs) {
      const near = new Set(candidates.filter(onScreen));
      chosen = new Set([...near, ...candidates.filter((el) => !near.has(el))].slice(0, maxRefs));
    }
    for (const el of candidates) {
      const type = typeOf(el);
      const sensitive = isSensitive(el);
      if (sensitive) login = true;
      if (!chosen.has(el)) continue;
      const ref = '@e' + (out.length + 1);
      const captured = metaOf(el);
      refs.set(ref, el);
      meta.set(ref, captured);
      let name = captured.name;
      let value = null;
      if (sensitive) value = null;
      else if (el.tagName === 'SELECT') {
        value = el.options[el.selectedIndex]?.text ?? null;
        const options = Array.from(el.options).slice(0, 8).map((option) => clean(option.text, 30)).filter(Boolean);
        if (options.length) name = clean(name + ' [' + options.join(' | ') + ']', 160);
      } else if (type === 'checkbox' || type === 'radio') value = el.checked ? 'checked' : 'unchecked';
      else if (el.tagName === 'TEXTAREA' || (type && !['submit', 'button', 'reset', 'image'].includes(type))) value = el.value || null;
      const submitsForm = Boolean(
        (el.form || captured.formactionAttr !== null) &&
        ((el.tagName === 'BUTTON' && captured.buttonType === 'submit') ||
         (el.tagName === 'INPUT' && (captured.type === 'submit' || captured.type === 'image'))));
      out.push({
        ref, role: captured.role, name, type, sensitive, value: value == null ? null : clean(value, 80),
        submitsForm, formAction: submitsForm ? captured.formAction : null, href: captured.href || captured.ancestorHref || null,
      });
      facts.push({ ...JSON.parse(captured.structure), inView: onScreen(el) });
    }
    window.__pippaRefs = refs;
    window.__pippaRefMeta = meta;
    window.__pippaSnapshot = snapshotId;
    const body = (String(document.body ? document.body.innerText : '') + '\n' + shadowText()).replace(/[ \t\f\v\u00a0]+/g, ' ').replace(/\s*\n\s*/g, '\n').trim().slice(0, maxText + 1);
    // Only a check the person can see is theirs to do. Many ordinary pages carry one that never asks anything, with a badge.
    const asksForCheck = (el) => { const box = el.getBoundingClientRect(); return visible(el) && box.width >= 40 && box.height >= 40 && !el.closest('.grecaptcha-badge') && !el.querySelector('.grecaptcha-badge'); };
    const captcha = Array.from(document.querySelectorAll('iframe')).some((frame) =>
      /recaptcha|hcaptcha|turnstile|challenges\.cloudflare\.com|captcha/i.test(frame.src || '') && asksForCheck(frame))
      || Array.from(document.querySelectorAll('.g-recaptcha, .h-captcha, .cf-turnstile, [id*="captcha" i], [class*="captcha" i]')).some(asksForCheck);
    return {
      url: location.href, title: clean(document.title, 200), text: body.slice(0, maxText), truncated: body.length > maxText,
      refs: out, loginDetected: login, captchaDetected: captcha, facts,
    };
    """#

    /// One click, fill or select, or a whole form (`kind` "form": every field of `fields`, then a click on `ref` when it
    /// is set), on elements of exactly this snapshot whose meaning hasn't changed. Every element is checked before the
    /// first one changes. Never fills password or verification-code fields.
    static let actionScript = sharedPageHelpers + #"""
    if (window.__pippaSnapshot !== snapshotId || !window.__pippaRefs || !window.__pippaRefMeta) return { error: 'stale' };
    const resolve = (key) => {
      if (window.__pippaSnapshot !== snapshotId) return null;
      const el = window.__pippaRefs.get(key);
      const expected = window.__pippaRefMeta.get(key);
      if (!el || !expected || !el.isConnected || el.disabled || !usable(el)) return null;
      const current = metaOf(el);
      for (const name of Object.keys(expected)) {
        if (current[name] !== expected[name]) return null;
      }
      return el;
    };
    const optionFor = (el, wanted) => Array.from(el.options).find((o) => o.value === wanted || o.text.trim() === wanted.trim());
    // Something from the Vault goes into a field that is in sight. Against mistakes, not against a hostile site: it gets the value anyway.
    const isInSight = (el) => {
      el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
      const box = el.getBoundingClientRect();
      if (box.width < 20 || box.height < 8 || !el.checkVisibility({ opacityProperty: true, visibilityProperty: true })) return false;
      const hit = el.getRootNode().elementFromPoint(box.left + box.width / 2, box.top + box.height / 2);
      return hit === el || el.contains(hit);
    };
    const problem = (el, step) => {
      if (step.kind === 'fill') {
        if (isSensitive(el)) return 'password';
        if (step.isPrivate && !isInSight(el)) return 'stale';
        if (el.isContentEditable) return null;
        const setter = Object.getOwnPropertyDescriptor(el.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype, 'value')?.set;
        return setter && (el instanceof HTMLInputElement || el instanceof HTMLTextAreaElement) ? null : 'failed';
      }
      if (step.kind === 'select') return el.tagName === 'SELECT' && optionFor(el, step.text) ? null : 'option';
      return null;
    };
    const fire = (el) => {
      el.dispatchEvent(new Event('input', { bubbles: true }));
      el.dispatchEvent(new Event('change', { bubbles: true }));
    };
    const apply = (el, step) => {
      if (step.kind === 'fill') {
        el.focus();
        if (el.isContentEditable) el.textContent = step.text;
        else Object.getOwnPropertyDescriptor(el.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype, 'value').set.call(el, step.text);
        fire(el);
      } else if (step.kind === 'select') {
        el.value = optionFor(el, step.text).value;
        fire(el);
      } else {
        el.scrollIntoView({ block: 'center', behavior: 'instant' });
        pressPointer(el);
      }
    };
    // What a mouse does, in its order: some menus open on the press, not on the click.
    const pressPointer = (el) => {
      const box = el.getBoundingClientRect();
      const at = { bubbles: true, cancelable: true, composed: true, view: window, button: 0, clientX: box.left + box.width / 2, clientY: box.top + box.height / 2 };
      const pointer = { ...at, pointerId: 1, pointerType: 'mouse', isPrimary: true };
      el.dispatchEvent(new PointerEvent('pointerdown', { ...pointer, buttons: 1 }));
      if (el.dispatchEvent(new MouseEvent('mousedown', { ...at, buttons: 1, detail: 1 }))) el.focus?.({ preventScroll: true });
      el.dispatchEvent(new PointerEvent('pointerup', pointer));
      el.dispatchEvent(new MouseEvent('mouseup', { ...at, detail: 1 }));
      el.click();
    };
    const pressKey = (el, key) => {
      const code = { Enter: 13, Escape: 27, ArrowUp: 38, ArrowDown: 40, ArrowLeft: 37, ArrowRight: 39 }[key];
      const send = (type, charCode = 0) => el.dispatchEvent(new KeyboardEvent(type, { key, code: key, keyCode: code, which: code, charCode, bubbles: true, cancelable: true, composed: true, view: window }));
      const goesOn = send('keydown') && (key !== 'Enter' || send('keypress', 13));
      if (goesOn && key === 'Enter') {
        if (el.tagName === 'TEXTAREA') { el.setRangeText('\n', el.selectionStart, el.selectionEnd, 'end'); fire(el); }
        else if (el.form) {
          // As in a browser: Return is a click on the form's first submit button.
          const button = Array.from(el.form.elements).find((item) => ['submit', 'image'].includes(String(item.type)));
          if (!button) HTMLFormElement.prototype.requestSubmit.call(el.form);
          else if (!button.disabled) button.click();
        }
      } else if (goesOn && key === 'Escape') {
        const open = deep('dialog[open], [popover]').filter((item) => item.tagName === 'DIALOG' || item.matches(':popover-open')).pop();
        if (open?.tagName === 'DIALOG') { if (open.dispatchEvent(new Event('cancel', { cancelable: true }))) open.close(); }
        else if (open?.getAttribute('popover') !== 'manual') open?.hidePopover();
      }
      send('keyup');
    };
    // Counted, so that nothing that happens after Stop or the person's hand can wake this step again.
    const isHalted = () => (window.__pippaHalts ?? 0) > halts;
    if (isHalted()) return { error: 'halted' };
    if (kind === 'press') {
      let el = ref ? resolve(ref) : (document.activeElement ?? document.body);
      if (!el) return { error: 'stale' };
      if (ref) { if (isSensitive(el)) return { error: 'password' }; el.focus({ preventScroll: true }); }
      while (!ref && el.shadowRoot?.activeElement) el = el.shadowRoot.activeElement;
      pressKey(el, text);
      return { ok: true };
    }
    const steps = kind === 'form' ? fields.map((field) => ({ ...field })) : [{ ref, kind, text }];
    const submit = kind === 'form' && ref ? { ref, kind: 'click', text: '' } : null;
    const targets = [];
    for (const step of submit ? steps.concat([submit]) : steps) {
      const el = resolve(step.ref);
      if (!el) return { error: 'stale' };
      const why = problem(el, step);
      if (why) return { error: why };
      targets.push([el, step]);
    }
    const button = submit ? targets.pop()[0] : null;
    // Typing runs the page's own scripts: before each further step the element must still be the one the card
    // named (same meaning, still not a password or code field), or the step stops there.
    // Somebody watches: the frame stands on each field for a moment before it changes, and stopping still helps.
    const show = async (step) => {
      if (kind !== 'form' || !shown || document.visibilityState !== 'visible') return;
      window.webkit?.messageHandlers?.pippaPlace?.postMessage({ step: step.ref });
      window.__pippaRefs.get(step.ref)?.scrollIntoView({ block: 'center', behavior: 'instant' });
      await new Promise((done) => setTimeout(done, 240));
    };
    for (const [index, [el, step]] of targets.entries()) {
      await show(step);
      if (isHalted()) return { error: 'halted' };
      if ((index > 0 || shown) && (resolve(step.ref) !== el || problem(el, step))) return { error: index > 0 ? 'failed' : 'stale' };
      apply(el, step);
    }
    if (submit) {
      // Pages often re-render after typing: give them a moment, then click only the very same, unchanged button.
      await new Promise((done) => setTimeout(done, 150));
      await show(submit);
      if (isHalted()) return { error: 'halted' };
      if (resolve(submit.ref) !== button) return { error: 'failed' };
      apply(button, submit);
    }
    return { ok: true };
    """#
}
