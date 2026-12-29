import AppKit
import PippaCore
import SwiftUI

/// Where the online-AI settings save, and whether an answer is running (then they wait).
@MainActor
final class SettingsModel: ObservableObject {
    static let shared = SettingsModel()
    @Published private(set) var inferenceSettings = InferenceSettings.load(from: PiSession.settingsDirectory)
    /// One off-main lookup for every view. Display only: sending, granting access and picking a
    /// photo check the live recipient again. Never carry a grant across a change of route.
    @Published private(set) var activeDestination: ShareDestination?
    private var lookup: Task<Void, Never>?
    var hasMacAccess: Bool { inferenceSettings.usesOnlineAI && inferenceSettings.allowsMacAccess(activeDestination) }
    var isRestrictedOnline: Bool { inferenceSettings.isRestrictedOnline(activeDestination) }

    func refreshDestination(accountChanged: Bool = false) {
        if accountChanged {
            lookup?.cancel()
            lookup = nil
            activeDestination = nil
        }
        let settings = inferenceSettings
        guard settings.usesOnlineAI, lookup == nil else { return }
        lookup = Task {
            let destination = await Task.detached { ShareDestination.active(settings) }.value
            guard !Task.isCancelled else { return }
            lookup = nil
            if activeDestination != destination { activeDestination = destination }
        }
    }

    var isActiveWork: Bool { ChatModel.shared.isAnswering }

    func saveInferenceSettings(_ settings: InferenceSettings) throws {
        guard !isActiveWork else { throw InferenceError.busy }
        try settings.save(to: PiSession.settingsDirectory)
        inferenceSettings = settings
        refreshDestination(accountChanged: true)
        PiSession.shared.settingsChanged()
        SetupModel.shared.objectWillChange.send()
    }

    /// Conversations go to this model of a signed-in service from the next question on.
    func use(_ provider: PiProvider, _ model: PiProvider.Model) throws {
        try saveInferenceSettings(FirstRunSetup.activated(inferenceSettings, provider: provider, model: model))
        if let (roots, agent) = try? PiSession.installation(ProcessInfo.processInfo.environment) {
            PiInstaller(roots: roots).writeOnlineModelEffort(providerID: provider.id, modelID: model.id,
                                                             supportedEfforts: model.supportedEfforts, agentDirectory: agent)
        }
    }

    /// Conversations go to the person's own model server on this Mac from the next question on.
    func useLocalServer(_ server: LocalServerConnection) throws {
        try saveInferenceSettings(try inferenceSettings.usingLocalServer(server))
        SetupModel.shared.stopDownload()
        Task { await PiSession.shared.stopOwnedLocalServer() }
    }

    /// Conversations go to Pippa's built-in AI on this Mac; a saved model server stays switched off.
    func useBuiltInLocalAI() throws {
        try saveInferenceSettings(inferenceSettings.usingBuiltInLocalAI())
        if !SetupModel.shared.isReady {
            SetupModel.shared.begin()
        }
    }

    /// Sharing rules and the single-question recipient save like the capabilities: the next online Pi starts with them.
    func saveSharing(_ sharing: SourceSharing, removeRecipient: Bool) throws {
        var settings = removeRecipient ? inferenceSettings.withoutHandoff() : inferenceSettings
        settings.sharing = sharing
        try settings.save(to: PiSession.settingsDirectory)
        inferenceSettings = settings
        ChatModel.shared.updateReview { plan in
            let permitted = SharePlan(destination: plan.destination, question: plan.question, candidates: plan.pieces, rules: sharing)
            plan.pieces = permitted.pieces
            plan.withheld += permitted.withheld
        }
        SetupModel.shared.objectWillChange.send()
    }

    /// Recheck the account named in the confirmation sheet without blocking the main thread.
    func grantMacAccess(to shown: ShareDestination) async throws {
        let settings = inferenceSettings
        let live = await Task.detached { ShareDestination.active(settings) }.value
        guard shown.isVerified, live == shown, settings == inferenceSettings else {
            refreshDestination(accountChanged: true)
            throw InferenceError.invalidConnection(T("The online AI changed. Check it and try again.", table: "Settings"))
        }
        try saveMacAccess(shown)
    }

    func revokeMacAccess() throws { try saveMacAccess(nil) }

    private func saveMacAccess(_ destination: ShareDestination?) throws {
        var settings = inferenceSettings
        settings.macAccess = destination
        try settings.save(to: PiSession.settingsDirectory)
        inferenceSettings = settings
        PiSession.shared.settingsChanged()
    }

    /// Optional capabilities save even while an answer runs: that answer keeps its Pi, the next question starts one
    /// with the new choice (`PiSession.LaunchRoute.key`). The route itself stays as it is.
    func saveCapabilities(_ capabilities: OptionalCapabilities) throws {
        var settings = inferenceSettings
        settings.capabilities = capabilities
        try settings.save(to: PiSession.settingsDirectory)
        inferenceSettings = settings
    }

    /// "Let Pippa use other apps". On: the next question starts a Pi with `app_use`. Off: also the running answer stops
    /// using apps (`PippaMCPHost.appUseAllowed` reads the saved choice before every step).
    func saveAppUse(_ on: Bool) throws {
        var settings = inferenceSettings
        settings.appUse = on
        try settings.save(to: PiSession.settingsDirectory)
        inferenceSettings = settings
        if !on { AppUsePresenter.shared.end() }
    }

    /// "WhatsApp": the folder the person chose, or `nil` for off. The next question starts a Pi with or without
    /// `whatsapp_search`; off also ends it in the running answer (`PippaMCPHost.whatsAppAllowed`).
    func saveWhatsApp(folder: Data?) throws {
        var settings = inferenceSettings
        settings.whatsAppFolder = folder
        try settings.save(to: PiSession.settingsDirectory)
        inferenceSettings = settings
        // Off and on again brings another folder permission: a Pi that is still running would keep the old one.
        PiSession.shared.settingsChanged()
    }

    /// Snapshots only: sets in-memory inference settings without writing to disk.
    func showForSnapshot(_ settings: InferenceSettings, destination: ShareDestination? = nil) {
        lookup?.cancel()
        lookup = nil
        activeDestination = destination
        inferenceSettings = settings
        SetupModel.shared.objectWillChange.send()
    }
}

/// The pages of the settings window, in toolbar order.
enum SettingsTab: String, CaseIterable {
    case general, ai, permissions, vault, updates

    /// The tab chosen last, so the window opens where the person left it.
    static let defaultsKey = "settingsTab"

    var title: String {
        switch self {
        case .general: T("General", table: "Settings")
        case .ai: T("AI", table: "Settings")
        case .permissions: T("Permissions", table: "Settings")
        case .vault: T("Vault", table: "Vault")
        case .updates: T("Updates", table: "Settings")
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .ai: "sparkles"
        case .permissions: "hand.raised"
        case .vault: "lock.rectangle"
        case .updates: "arrow.down.circle"
        }
    }
}

/// Settings like the Mac's own apps: one window, a tab per page in the toolbar, the window as tall as the page.
@MainActor
final class SettingsWindow {
    static let shared = SettingsWindow()
    static let width: CGFloat = 600
    private(set) var window: NSWindow?
    private var tabs: SettingsTabsController?
    var isVisible: Bool { window?.isVisible == true }

    /// Opens on `tab`, or where the person left it.
    func show(_ tab: SettingsTab? = nil) {
        SettingsModel.shared.refreshDestination()
        if window == nil {
            let tabs = SettingsTabsController()
            let window = NSWindow(contentViewController: tabs)
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.toolbarStyle = .preference
            window.isReleasedWhenClosed = false
            // The chat's background behind the toolbar and while the window resizes between pages.
            window.backgroundColor = Theme.chatTint
            self.window = window
            self.tabs = tabs
            tabs.fitWindow(animated: false)
            window.center()
        }
        if let tab, let index = SettingsTab.allCases.firstIndex(of: tab) { tabs?.selectedTabViewItemIndex = index }
        NSApp.unhide(nil)
        NSApp.activate()
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
        // A closed window keeps its pages, and SwiftUI does not show them again (no onAppear): the page may have grown or
        // shrunk meanwhile, and the permissions may have changed in System Settings.
        tabs?.fitWindow(animated: false)
        if tabs?.selectedTab == .permissions { PermissionStatus.shared.refresh() }
        if tabs?.selectedTab == .vault { VaultPage.shared.load(); SavedPasswords.shared.refresh() }
    }
}

/// Toolbar tabs, each page a SwiftUI form. The window takes the title and the height of the chosen page.
private final class SettingsTabsController: NSTabViewController {
    init() {
        super.init(nibName: nil, bundle: nil)
        tabStyle = .toolbar
        for tab in SettingsTab.allCases {
            let page = SettingsPage(rootView: SettingsView(tab: tab, settings: .shared, setup: .shared))
            page.sizingOptions = [.preferredContentSize]
            page.tabs = self
            page.title = tab.title
            let item = NSTabViewItem(viewController: page)
            item.identifier = tab.rawValue
            item.label = tab.title
            item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: nil)
            addTabViewItem(item)
        }
        let saved = Pippa.defaults.string(forKey: SettingsTab.defaultsKey).flatMap(SettingsTab.init(rawValue:)) ?? .general
        selectedTabViewItemIndex = SettingsTab.allCases.firstIndex(of: saved) ?? 0
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    var selectedTab: SettingsTab { SettingsTab.allCases[selectedTabViewItemIndex] }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.title = tabViewItems[selectedTabViewItemIndex].label
    }

    override func tabView(_ tabView: NSTabView, didSelect item: NSTabViewItem?) {
        super.tabView(tabView, didSelect: item)
        guard let item, let id = item.identifier as? String else { return }
        Pippa.defaults.set(id, forKey: SettingsTab.defaultsKey)
        view.window?.title = item.label
        fitWindow(animated: true)
    }

    /// The most a page may ask for: the screen's height and, while the window is on screen, the room below its top edge
    /// (never less than it has), so a page that grows while open scrolls instead of reaching under the Dock.
    var pageLimit: CGFloat? {
        guard let window = view.window, let content = window.contentView,
              let visible = (window.screen ?? NSScreen.main)?.visibleFrame else { return nil }
        let room = window.isVisible ? max(window.frame.maxY - visible.minY, window.frame.height) : visible.height
        return room - (window.frame.height - content.frame.height)
    }

    /// As tall as the page, at most as tall as the screen (then the page scrolls). The top edge stays where it is unless
    /// the page would reach below the Dock; then the window moves up as far as needed.
    func fitWindow(animated: Bool) {
        guard let window = view.window, let page = tabViewItems[selectedTabViewItemIndex].viewController as? SettingsPage,
              let content = window.contentView else { return }
        var height = ceil(max(page.naturalHeight, 1)) + window.frame.height - content.frame.height
        var top = window.frame.maxY
        if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
            height = min(height, visible.height)
            top = min(max(top, visible.minY + height), visible.maxY)
        }
        let frame = NSRect(x: window.frame.minX, y: top - height, width: SettingsWindow.width, height: height)
        guard frame != window.frame else { return }
        window.setFrame(frame, display: true, animate: animated && !Theme.reduceMotion)
    }
}

/// One page. While it is shown, AppKit sizes the window from its preferred size whenever the content grows, without
/// asking the controller, so the page itself keeps to the controller's limit.
private final class SettingsPage: NSHostingController<SettingsView> {
    weak var tabs: SettingsTabsController?

    /// The height the page would like, without the limit.
    var naturalHeight: CGFloat { super.preferredContentSize.height }

    override var preferredContentSize: NSSize {
        get {
            var size = super.preferredContentSize
            if let limit = tabs?.pageLimit { size.height = min(size.height, limit) }
            return size
        }
        set { super.preferredContentSize = newValue }
    }
}

/// One page of the settings window.
struct SettingsView: View {
    var tab: SettingsTab
    @ObservedObject var settings: SettingsModel
    @ObservedObject var setup: SetupModel
    /// The permissions page reads the real state; snapshots pass a fixed one.
    var permissions = PermissionStatus.shared
    var vault = VaultPage.shared

    var body: some View {
        Group {
            switch tab {
            case .general: GeneralSettings()
            case .ai: AISettings(settings: settings, setup: setup)
            case .permissions: PermissionSettings(status: permissions)
            case .vault: VaultSettings(page: vault)
            case .updates: UpdateSettings()
            }
        }
        .tint(Theme.accent)
        .frame(width: SettingsWindow.width)
    }
}
