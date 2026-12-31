import AppKit
import Combine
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

/// The pages of the settings window, in the order of its list.
enum SettingsTab: String, CaseIterable {
    case general, ai, permissions, forYou, vault, updates

    /// The tab chosen last, so the window opens where the person left it.
    static let defaultsKey = "settingsTab"

    var title: String {
        switch self {
        case .general: T("General", table: "Settings")
        case .ai: T("AI", table: "Settings")
        case .permissions: T("Permissions", table: "Settings")
        case .forYou: T("For You", table: "Views")
        case .vault: T("Vault", table: "Vault")
        case .updates: T("Updates", table: "Settings")
        }
    }

    /// One sentence below the page's title.
    var subtitle: String {
        switch self {
        case .general: T("Shortcut, Pippa Island and start page.", table: "Settings")
        case .ai: T("Choose where Pippa thinks and what she can use.", table: "Settings")
        case .permissions: T("What Pippa may use on this Mac. Change it anytime.", table: "Settings")
        case .forYou: T("Optional: what Pippa does by herself, and quiet hours.", table: "Settings")
        case .vault: T("Private details Pippa fills into forms for you.", table: "Vault")
        case .updates: T("Your version and automatic updates.", table: "Settings")
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .ai: "sparkles"
        case .permissions: "hand.raised"
        case .forYou: "sun.horizon"
        case .vault: "lock.rectangle"
        case .updates: "arrow.down.circle"
        }
    }
}

/// Which page shows. The window's own one remembers it; pictures and checks use one of their own.
@MainActor
final class SettingsNavigation: ObservableObject {
    @Published var tab: SettingsTab {
        didSet { if remembers, tab != oldValue { Pippa.defaults.set(tab.rawValue, forKey: SettingsTab.defaultsKey) } }
    }
    private let remembers: Bool

    /// Where the person left it.
    init() {
        remembers = true
        tab = Pippa.defaults.string(forKey: SettingsTab.defaultsKey).flatMap(SettingsTab.init(rawValue:)) ?? .general
    }

    init(showing tab: SettingsTab) {
        remembers = false
        self.tab = tab
    }

    /// The page above or below in the list.
    func step(_ by: Int) {
        let all = SettingsTab.allCases
        guard let index = all.firstIndex(of: tab), all.indices.contains(index + by) else { return }
        tab = all[index + by]
    }
}

/// One window with the list of pages on the left and the chosen page on the right. Its size is the person's: it never
/// changes with the page.
@MainActor
final class SettingsWindow {
    static let shared = SettingsWindow()
    static let size = NSSize(width: 840, height: 620)
    static let minSize = NSSize(width: 720, height: 480)
    static let sidebar: CGFloat = 208
    /// A page beside the list in a new window; pictures and checks draw a page this wide.
    static let width: CGFloat = size.width - sidebar
    /// Space left and right of a page's column, and the widest it gets.
    static let margin: CGFloat = 28
    static let measure: CGFloat = width - 2 * margin

    private(set) var window: NSWindow?
    private let navigation = SettingsNavigation()
    private var titles: AnyCancellable?
    var isVisible: Bool { window?.isVisible == true }

    /// Opens on `tab`, or where the person left it.
    func show(_ tab: SettingsTab? = nil) {
        SettingsModel.shared.refreshDestination()
        let isNew = window == nil
        if let tab, window?.attachedSheet == nil { navigation.tab = tab }
        if isNew { window = makeWindow() }
        NSApp.unhide(nil)
        NSApp.activate()
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
        // A closed window keeps its page, and SwiftUI does not show it again (no onAppear): the permissions may have
        // changed in System Settings meanwhile.
        if !isNew, navigation.tab == .permissions { PermissionStatus.shared.refresh() }
        if !isNew, navigation.tab == .vault { VaultPage.shared.load(); SavedPasswords.shared.refresh() }
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        // The list runs up under the window's buttons; the page names itself.
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.isReleasedWhenClosed = false
        window.backgroundColor = Theme.chatTint
        let host = NSHostingView(rootView: SettingsShellView(navigation: navigation, settings: .shared, setup: .shared))
        // The window's size is its own, never the page's.
        host.sizingOptions = []
        window.contentView = host
        window.contentMinSize = Self.minSize
        window.setContentSize(Self.size)
        window.center()
        window.setFrameAutosaveName("PippaSettings")
        // Read by VoiceOver, the Window menu and Mission Control.
        titles = navigation.$tab.sink { [weak window] in window?.title = $0.title }
        return window
    }
}

/// The settings window's content: the list of pages, a hairline, the chosen page.
struct SettingsShellView: View {
    @ObservedObject var navigation: SettingsNavigation
    @ObservedObject var settings: SettingsModel
    @ObservedObject var setup: SetupModel
    var permissions = PermissionStatus.shared
    var vault = VaultPage.shared

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(navigation: navigation)
                .frame(width: SettingsWindow.sidebar)
            SettingsView(tab: navigation.tab, settings: settings, setup: setup, permissions: permissions, vault: vault, fills: true)
        }
        .background(Color(nsColor: Theme.chatTint))
    }
}

/// The list of pages. Updates stands apart at the bottom, with a dot while one waits.
private struct SettingsSidebar: View {
    @ObservedObject var navigation: SettingsNavigation
    @ObservedObject private var updates = Updates.shared
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xxs) {
            ForEach(SettingsTab.allCases.filter { $0 != .updates }, id: \.self) { item($0) }
            Spacer(minLength: Space.m)
            SettingsDivider().padding(.bottom, Space.m)
            item(.updates)
        }
        .padding(.horizontal, Space.ml)
        .padding(.top, Space.xl)
        .padding(.bottom, Space.ml)
        .frame(maxHeight: .infinity, alignment: .top)
        .background { (colorScheme == .dark ? Theme.sideTint : Theme.chatInset).ignoresSafeArea() }
        .overlay(alignment: .trailing) { Rectangle().fill(Theme.hairline).frame(width: 1).ignoresSafeArea() }
        // Arrow keys go through the pages, as in any list at a window's side.
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onMoveCommand { direction in
            switch direction {
            case .up: navigation.step(-1)
            case .down: navigation.step(1)
            default: break
            }
        }
        .onAppear { isFocused = true }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(T("Settings", table: "Composer"))
    }

    private func item(_ tab: SettingsTab) -> some View {
        SettingsSidebarItem(tab: tab, isSelected: navigation.tab == tab,
                            waiting: tab == .updates ? updates.readyVersion.map { T("Pippa %@ is ready to install", table: "Settings", $0) } : nil) {
            navigation.tab = tab
            isFocused = true
        }
    }
}

private struct SettingsSidebarItem: View {
    var tab: SettingsTab
    var isSelected: Bool
    /// What waits on this page, in words; a dot shows it.
    var waiting: String?
    var action: () -> Void
    private let hoverState = State(initialValue: false)

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
        Button(action: action) {
            HStack(spacing: Space.m) {
                Image(systemName: tab.symbol)
                    .font(Typo.callout.weight(.medium))
                    .foregroundStyle(isSelected ? Theme.ink : Theme.ink2)
                    .frame(width: 20)
                    .accessibilityHidden(true)
                Text(tab.title)
                    .font(Typo.callout.weight(isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected ? Theme.ink : Theme.ink2)
                    .lineLimit(1)
                Spacer(minLength: Space.xs)
                if waiting != nil {
                    Circle().fill(Theme.accent).frame(width: 7, height: 7).accessibilityHidden(true)
                }
            }
            .padding(.horizontal, Space.m)
            .frame(height: 32)
            .background(isSelected ? Theme.rowSelected : hoverState.wrappedValue ? Theme.rowHover : .clear, in: shape)
            .overlay { if isSelected { shape.strokeBorder(Theme.hairline, lineWidth: 1) } }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering } }
        .accessibilityLabel(tab.title)
        .accessibilityValue(waiting ?? "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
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
    /// In the window the page takes the room beside the list; alone it is as wide as in a new window.
    var fills = false

    var body: some View {
        Group {
            switch tab {
            case .general: GeneralSettings()
            case .ai: AISettings(settings: settings, setup: setup)
            case .permissions: PermissionSettings(status: permissions)
            case .forYou: ForYouSettings()
            case .vault: VaultSettings(page: vault)
            case .updates: UpdateSettings()
            }
        }
        .tint(Theme.accent)
        .frame(width: fills ? nil : SettingsWindow.width)
    }
}
