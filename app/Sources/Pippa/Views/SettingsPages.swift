import AppKit
import PippaCore
import ServiceManagement
import SwiftUI

private let focusPrivacySettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Focus")!

/// Asked once: whether the running app bundle sits outside /Applications or ~/Applications.
private enum AppBundleLocation {
    static let outsideApplications = Bundle.main.bundleURL.pathExtension == "app" && !AppLocation.isInApplications()
}

/// Calm banner nudging people who opened Pippa from Downloads or a disk image to move her into Applications.
private struct MoveToApplicationsCard: View {
    var body: some View {
        SettingsSection {
            SettingsRow(title: T("Pippa isn’t in Applications", table: "App"),
                        detail: T("From there she stays up to date by herself and can open at login.", table: "App")) {
                Button(T("Move to Applications…", table: "App")) { AppMover.moveNow() }.pippa(.secondary)
            }
        }
    }
}

/// General: Applications nudge (if needed), shortcut and login item, Pippa Island, the start page.
struct GeneralSettings: View {
    @ObservedObject var island = Island.shared
    @ObservedObject private var activities = IslandActivities.shared
    @ObservedObject private var hotkeys = HotkeyCenter.shared
    @ObservedObject private var today = TodayModel.shared
    private let hotkeyState = State(initialValue: Hotkey.current)
    private let loginStatusState = State(initialValue: SMAppService.mainApp.status)

    private var loginStatus: SMAppService.Status {
        get { loginStatusState.wrappedValue }
        nonmutating set { loginStatusState.wrappedValue = newValue }
    }

    var body: some View {
        SettingsScroll(tab: .general) {
            if AppBundleLocation.outsideApplications {
                MoveToApplicationsCard()
            }
            SettingsSection(title: T("App", table: "Settings")) {
                SettingsRow(title: T("Keyboard shortcut", table: "Settings")) {
                    Picker(T("Keyboard shortcut", table: "Settings"), selection: hotkeyState.projectedValue) {
                        ForEach(Hotkey.allCases) { Text($0.display).tag($0) }
                    }
                    .labelsHidden()
                    .onChange(of: hotkeyState.wrappedValue) { _, value in
                        Hotkey.current = value
                        HotkeyCenter.shared.apply(value)
                    }
                }
                if hotkeys.mainTaken {
                    Text(HotkeyCenter.takenText)
                        .font(Typo.footnote)
                        .foregroundStyle(Theme.need)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, Space.ml)
                }
                SettingsDivider()
                SettingsRow(title: T("Open at login", table: "App")) {
                    Toggle(T("Open at login", table: "App"), isOn: Binding(
                        get: { loginStatus == .enabled },
                        set: { on in
                            if on { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
                            loginStatus = SMAppService.mainApp.status
                        }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                if loginStatus == .requiresApproval {
                    HStack(spacing: Space.m) {
                        Text(T("Approve Pippa in System Settings → General → Login Items to finish.", table: "Settings"))
                            .font(Typo.footnote)
                            .foregroundStyle(Theme.need)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: Space.m)
                        Button(T("Open Login Items…", table: "Settings")) {
                            SMAppService.openSystemSettingsLoginItems()
                        }
                        .pippa(.quiet)
                        .fixedSize()
                    }
                    .padding(.bottom, Space.ml)
                }
            }
            SettingsSection(title: "Pippa Island") {
                SettingsRow(title: T("Show Pippa Island", table: "Settings"),
                            detail: T("Sits at the top of your screen for quick questions and live status.", table: "Settings")) {
                    Toggle(T("Show Pippa Island", table: "Settings"), isOn: $island.isShown)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                if island.isShown {
                    SettingsDivider()
                    SettingsRow(title: T("Next event in Pippa Island", table: "Settings"),
                                detail: today.settings.showsDay == true ? T("From ten minutes before it starts.", table: "Settings")
                                    : T("Turn on “Show my day” below to use this.", table: "Settings")) {
                        Toggle(T("Next event in Pippa Island", table: "Settings"), isOn: $activities.showsEvents)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            // Without the day there is no event to show.
                            .disabled(today.settings.showsDay != true)
                    }
                    SettingsDivider()
                    SettingsRow(title: T("Names in the closed island", table: "Settings"),
                                detail: T("Shows events, files and searches by name.", table: "Settings"),
                                info: T("Others may see your screen, and macOS doesn’t tell Pippa when it is shared or recorded.", table: "Settings")) {
                        Toggle(T("Names in the closed island", table: "Settings"), isOn: $activities.namesWhenClosed)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                }
            }
            StartPageSettings()
        }
        .onAppear { loginStatus = SMAppService.mainApp.status }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginStatus = SMAppService.mainApp.status
        }
    }
}

/// For You (opt-in proactivity): off by default and then one switch; when on, the routines, the quiet hours and the rest folded.
struct ForYouSettings: View {
    @ObservedObject private var coordinator = ProactivityCoordinator.shared
    private let editingQuietHoursState = State(initialValue: false)
    private let detailsExpandedState: State<Bool>

    /// `showsDetails`: pictures cannot click, so the folded rows start open.
    init(showsDetails: Bool = false) { detailsExpandedState = State(initialValue: showsDetails) }

    private var editingQuietHours: Bool {
        get { editingQuietHoursState.wrappedValue }
        nonmutating set { editingQuietHoursState.wrappedValue = newValue }
    }

    var body: some View {
        let settings = coordinator.settings
        SettingsScroll(tab: .forYou) {
            SettingsSection(footer: settings.enabled ? nil : T("Off by default. Everything stays on this Mac.", table: "Settings")) {
                SettingsRow(title: T("Turn on For You", table: "Settings"),
                            detail: T("Pippa prepares helpful updates quietly in the background.", table: "Settings")) {
                    Toggle(T("Turn on For You", table: "Settings"), isOn: Binding(
                        get: { settings.enabled },
                        set: { coordinator.setEnabled($0) }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                if settings.enabled {
                    SettingsDivider()
                    SettingsRow(title: T("Routines", table: "Views"), detail: routinesSummary) {
                        Button(T("Open For You…", table: "Settings")) { coordinator.openDesk() }.pippa(.secondary)
                    }
                }
            }
            if settings.enabled {
                SettingsSection(title: T("Notices", table: "Settings"),
                                footer: T("Notices pause during quiet hours, Focus, and while your Mac is locked.", table: "Settings")) {
                    quietAtNight(settings)
                    SettingsDivider()
                    SettingsDisclosure(title: T("Schedule, folder & notice limits", table: "Settings"), isExpanded: detailsExpandedState.projectedValue) {
                        SettingsDivider()
                        morningOverview(settings)
                        SettingsDivider()
                        watchedFolder
                        SettingsDivider()
                        dailyLimit(settings)
                        SettingsDivider()
                        focusRow
                        if !settings.mutedKinds.isEmpty {
                            SettingsDivider()
                            mutedRow(count: settings.mutedKinds.count)
                        }
                    }
                }
            }
        }
        .onAppear { coordinator.refreshFocusAuthorization() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            coordinator.refreshFocusAuthorization()
        }
    }

    private var routinesSummary: String {
        let activeCount = coordinator.routines.filter(\.enabled).count
        let readyCount = coordinator.openMatters.count
        var parts: [String] = []
        if activeCount == 1 {
            parts.append(T("1 active routine", table: "Settings"))
        } else if activeCount > 1 {
            parts.append(T("%lld active routines", table: "Settings", activeCount))
        }
        if readyCount == 1 {
            parts.append(T("1 item ready", table: "Settings"))
        } else if readyCount > 1 {
            parts.append(T("%lld items ready", table: "Settings", readyCount))
        }
        if parts.isEmpty {
            return T("See what Pippa prepared and choose what she checks regularly.", table: "Settings")
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private func quietAtNight(_ settings: ProactivitySettings) -> some View {
        SettingsRow(title: T("Quiet at night", table: "Settings"),
                    detail: T("No notices from %@ to %@.", table: "Settings",
                              Self.hour(settings.quietStartHour), Self.hour(settings.quietEndHour))) {
            HStack(spacing: Space.l) {
                if settings.quietHoursEnabled {
                    Button(editingQuietHours ? T("Done", table: "Views") : T("Change…", table: "Settings")) {
                        editingQuietHours.toggle()
                    }
                    .pippa(.quiet)
                }
                Toggle(T("Quiet at night", table: "Settings"), isOn: Binding(
                    get: { settings.quietHoursEnabled },
                    set: { on in
                        if !on { editingQuietHours = false }
                        coordinator.setQuietHours(enabled: on)
                    }))
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
        }
        if settings.quietHoursEnabled && editingQuietHours {
            SettingsRow(title: T("Between", table: "Settings")) {
                HStack(spacing: Space.s) {
                    hourPicker(T("Between", table: "Settings"), selection: Binding(
                        get: { settings.quietStartHour },
                        set: { coordinator.setQuietHours(enabled: true, startHour: $0, endHour: settings.quietEndHour) }))
                    Text(T("and", table: "Settings")).foregroundStyle(Theme.ink2)
                    hourPicker(T("and", table: "Settings"), selection: Binding(
                        get: { settings.quietEndHour },
                        set: { coordinator.setQuietHours(enabled: true, startHour: settings.quietStartHour, endHour: $0) }))
                }
            }
        }
    }

    @ViewBuilder private func morningOverview(_ settings: ProactivitySettings) -> some View {
        SettingsRow(title: T("Morning overview", table: "Settings"),
                    detail: T("Today’s appointments and reminders from Calendar and Reminders.", table: "Settings")) {
            Toggle(T("Morning overview", table: "Settings"), isOn: Binding(
                get: { settings.morningBriefEnabled },
                set: { coordinator.setMorningBrief(enabled: $0) }))
                .labelsHidden()
                .toggleStyle(.switch)
        }
        if settings.morningBriefEnabled {
            SettingsRow(title: T("From", table: "Settings")) {
                HStack(spacing: Space.l) {
                    Picker(T("From", table: "Settings"), selection: Binding(
                        get: {
                            min(max(settings.morningBriefHour, ProactivityCoordinator.morningBriefHours.lowerBound),
                                ProactivityCoordinator.morningBriefHours.upperBound)
                        },
                        set: { coordinator.setMorningBrief(hour: $0) })) {
                        ForEach(Array(ProactivityCoordinator.morningBriefHours), id: \.self) { hour in
                            Text(verbatim: Self.hour(hour)).tag(hour)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    Button(T("Preview now", table: "Settings")) { coordinator.previewMorningBriefNow() }
                        .pippa(.secondary)
                        .disabled(coordinator.isPreviewing)
                }
            }
            if let preview = coordinator.previewText {
                SettingsNote(preview).padding(.bottom, Space.ml)
            }
        }
    }

    private var watchedFolder: some View {
        SettingsRow(title: T("Watched folder", table: "Settings"),
                    detail: coordinator.watchedFolderName
                        ?? T("None. Pippa summarizes new files placed in a folder you choose.", table: "Settings")) {
            HStack(spacing: Space.s) {
                if coordinator.watchedFolderName != nil {
                    Button(T("Remove", table: "Settings")) { coordinator.removeFolder() }.pippa(.quiet)
                }
                Button(T("Choose…", table: "Settings")) { coordinator.chooseFolder() }.pippa(.secondary)
            }
        }
    }

    private func dailyLimit(_ settings: ProactivitySettings) -> some View {
        SettingsRow(title: T("Daily Island limit", table: "Settings"),
                    detail: T("Everything else waits quietly in For You.", table: "Settings")) {
            Picker(T("Daily Island limit", table: "Settings"), selection: Binding(
                get: { ProactivitySettings.clampDailyCap(settings.dailyCap) },
                set: { coordinator.setDailyCap($0) })) {
                Text(T("1 per day", table: "Settings")).tag(1)
                Text(T("2 per day", table: "Settings")).tag(2)
            }
            .labelsHidden()
            .fixedSize()
        }
    }

    private var focusRow: some View {
        SettingsRow(title: T("Focus status", table: "Settings"), detail: focusDetail) {
            switch coordinator.focusAuthorization {
            case .notDetermined:
                Button(T("Allow", table: "App")) {
                    Task {
                        _ = await SystemFocusStatusReader.requestAuthorizationIfNeeded()
                        coordinator.refreshFocusAuthorization()
                    }
                }
                .pippa(.secondary)
            case .authorized:
                Button(T("Manage…", table: "Settings")) {
                    NSWorkspace.shared.open(focusPrivacySettingsURL)
                }
                .pippa(.quiet)
            case .denied, .restricted:
                Button(T("Manage…", table: "Settings")) {
                    NSWorkspace.shared.open(focusPrivacySettingsURL)
                }
                .pippa(.secondary)
            case .unavailable:
                EmptyView()
            }
        }
    }

    private var focusDetail: String {
        switch coordinator.focusAuthorization {
        case .authorized:
            T("Connected · Notices pause automatically during Focus.", table: "Settings")
        case .notDetermined:
            T("Allow Focus access so notices pause while you’re in a Focus.", table: "Settings")
        case .denied, .restricted:
            T("Not allowed · Turn on in System Settings to pause notices during Focus.", table: "Settings")
        case .unavailable:
            T("Focus status isn’t available on this Mac.", table: "Settings")
        }
    }

    private func mutedRow(count: Int) -> some View {
        let detail = count == 1
            ? T("1 type of notice is muted.", table: "Settings")
            : T("%lld types of notices are muted.", table: "Settings", count)
        return SettingsRow(title: T("Muted updates", table: "Settings"), detail: detail) {
            Button(T("Show all again", table: "Settings")) { coordinator.resetMuted() }.pippa(.quiet)
        }
    }

    private func hourPicker(_ label: String, selection: Binding<Int>) -> some View {
        Picker(label, selection: selection) {
            ForEach(0..<24, id: \.self) { hour in Text(verbatim: Self.hour(hour)).tag(hour) }
        }
        .labelsHidden()
        .fixedSize()
    }

    /// Locale-aware hour label (for example `10:00 PM` or `22:00`, following the Mac's locale and clock format).
    private static func hour(_ hour: Int) -> String {
        let clamped = min(max(hour, 0), 23)
        var components = DateComponents()
        components.year = 2026
        components.month = 1
        components.day = 1
        components.hour = clamped
        components.minute = 0
        let date = Calendar.autoupdatingCurrent.date(from: components) ?? Date()
        return date.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(.autoupdatingCurrent))
    }
}

/// AI: a summary, the three places Pippa can think in, what may go to an online AI while there is one, and abilities.
struct AISettings: View {
    @ObservedObject var settings: SettingsModel
    @ObservedObject var setup: SetupModel
    @ObservedObject private var chat = ChatModel.shared

    private let showsOnlineSetupState = State(initialValue: false)
    private let showsLocalServerState = State(initialValue: false)
    private let showsMemorySheetState = State(initialValue: false)
    private let accountOptionsExpandedState = State(initialValue: false)
    private let memoryCountState = State(initialValue: 0)
    private let failureState = State<String?>(initialValue: nil)

    private var showsOnlineSetup: Bool {
        get { showsOnlineSetupState.wrappedValue }
        nonmutating set { showsOnlineSetupState.wrappedValue = newValue }
    }
    private var showsLocalServer: Bool {
        get { showsLocalServerState.wrappedValue }
        nonmutating set { showsLocalServerState.wrappedValue = newValue }
    }
    private var showsMemorySheet: Bool {
        get { showsMemorySheetState.wrappedValue }
        nonmutating set { showsMemorySheetState.wrappedValue = newValue }
    }
    private var busy: Bool { chat.isAnswering }

    private var usesOnlineAI: Bool { settings.inferenceSettings.usesOnlineAI }
    private var enabledLocalServer: LocalServerConnection? {
        guard let server = settings.inferenceSettings.localServer, server.enabled else { return nil }
        return try? server.validated()
    }
    private var handoff: ShareDestination? { ShareDestination.handoff(settings.inferenceSettings, recipients: .unresolved) }
    private var hasLegacyConnection: Bool {
        settings.inferenceSettings.activePiModel == nil && settings.inferenceSettings.connection != nil
    }
    private var isLocalOnlyDefault: Bool { !usesOnlineAI && handoff == nil && !hasLegacyConnection }
    private var activeServiceName: String { OnlineServiceNames.activeLabel(for: settings.inferenceSettings) }

    private var bannerMode: PrivacyModeBanner.Mode {
        guard usesOnlineAI else {
            return .localOnly(web: settings.inferenceSettings.capabilities.local.web,
                              serverName: settings.inferenceSettings.activeLocalServer?.serverDisplayName)
        }
        return settings.hasMacAccess
            ? .onlineWithMacAccess(serviceName: activeServiceName)
            : .online(serviceName: activeServiceName)
    }

    var body: some View {
        SettingsScroll(tab: .ai) {
            if usesOnlineAI || setup.hasLocalAI {
                PrivacyModeBanner(mode: bannerMode)
            } else if setup.lead == .online {
                connectOnlineBanner
            }

            wherePippaThinks

            if let failure = failureState.wrappedValue { SettingsProblem(failure) }

            // Keep existing Keychain connections usable until the person switches to a newer sign-in.
            if hasLegacyConnection {
                ModelConnectionSettings(model: settings)
            }

            if !isLocalOnlyDefault {
                SharingSettings(settings: settings, handoff: handoff)
            }

            OptionalCapabilitySettings(
                settings: settings,
                onlineService: isLocalOnlyDefault ? nil : handoff.map(OnlineServiceNames.displayName(for:)) ?? activeServiceName,
                memoryCount: memoryCountState.wrappedValue,
                onViewMemory: { showsMemorySheet = true }
            )
        }
        .onAppear { reloadMemoryCount() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            reloadMemoryCount()
        }
        .sheet(isPresented: showsOnlineSetupState.projectedValue) {
            OnlineSetupSheet(settings: settings, setup: setup) { showsOnlineSetup = false }
        }
        .sheet(isPresented: showsLocalServerState.projectedValue) {
            LocalServerSheet(settings: settings, setup: setup) { showsLocalServer = false }
        }
        .sheet(isPresented: showsMemorySheetState.projectedValue) {
            MemorySettingsSheet(close: { showsMemorySheet = false }, onChange: { reloadMemoryCount() })
        }
    }

    /// The three places, always in the same order. The one that answers now has the badge, the others one button.
    @ViewBuilder private var wherePippaThinks: some View {
        let needsSetup = !usesOnlineAI && !setup.hasLocalAI && setup.lead != .online
        let title = T("Where Pippa thinks", table: "Settings")
        if needsSetup {
            VStack(alignment: .leading, spacing: Space.m) {
                Text(title).font(Typo.callout.weight(.semibold)).foregroundStyle(Theme.ink)
                    .accessibilityAddTraits(.isHeader)
                SetupCard(setup: setup, showsOnlineOption: false, showsPDFHint: false)
            }
        }
        SettingsSection(title: needsSetup ? nil : title) {
            // The setup card is the built-in AI until it is there.
            if !needsSetup {
                builtInRow
                SettingsDivider()
            }
            localServerRow
            SettingsDivider()
            onlineRow
            if !isLocalOnlyDefault {
                SettingsDivider()
                SettingsDisclosure(title: T("Account & options", table: "Settings"), isExpanded: accountOptionsExpandedState.projectedValue) {
                    PiProviderSettings(settings: settings, embedded: true)
                }
            }
        }
        if setup.upgrade != nil && !usesOnlineAI && !setup.usesLocalServer {
            SetupCard(setup: setup, showsOnlineOption: false, showsPDFHint: false)
        }
    }

    private var builtInRow: some View {
        let title = T("On this Mac", table: "App"), isUnavailable = !setup.isReady && setup.lead == .online
        return SettingsRow(symbol: "laptopcomputer", title: title,
                           detail: isUnavailable ? T("Needs 16 GB memory", table: "Settings")
                               : setup.isReady ? T("Ready · Chosen automatically for your Mac", table: "Settings")
                               : T("Not set up yet", table: "Settings")) {
            if isUnavailable {
                SettingsStatus(symbol: "info.circle", color: Theme.ink3, text: T("Unavailable", table: "Settings"))
            } else if enabledLocalServer != nil {
                button(T("Use Built-in AI", table: "Settings"), for: title) { useBuiltInLocal() }
            } else if usesOnlineAI {
                button(T("Use this Mac", table: "Settings"), for: title) { useLocal() }
            } else {
                ActiveBadge()
            }
        }
    }

    @ViewBuilder private var localServerRow: some View {
        let title = T("Local model server", table: "Settings")
        if let server = enabledLocalServer {
            SettingsRow(symbol: "server.rack", title: server.displayName,
                        detail: T("Tools are only tested with the built-in AI.", table: "Settings")) {
                HStack(spacing: Space.l) {
                    // Without a built-in AI to go back to, this is the way out while the local server is active.
                    if setup.lead == .online && !usesOnlineAI {
                        button(T("Disconnect", table: "Settings"), for: title, .quiet) { useBuiltInLocal() }
                    }
                    if usesOnlineAI {
                        button(T("Use this Mac", table: "Settings"), for: title) { useLocal() }
                    } else {
                        ActiveBadge()
                    }
                    button(T("Change…", table: "Settings"), for: title) { showsLocalServer = true }
                }
            }
        } else {
            SettingsRow(symbol: "server.rack", title: title,
                        // One that was in use before stays saved, switched off.
                        detail: settings.inferenceSettings.localServer?.displayName ?? T("LM Studio, Ollama, or custom", table: "Settings"),
                        info: T("Use an OpenAI-compatible server already running on this Mac instead of downloading Pippa’s built-in AI.", table: "Settings")) {
                button(T("Connect…", table: "Settings"), for: title) { showsLocalServer = true }
            }
        }
    }

    private var onlineRow: some View {
        let title = T("Online AI", table: "Settings")
        return SettingsRow(symbol: "cloud", title: title,
                           detail: usesOnlineAI ? settings.activeDestination?.label ?? activeServiceName
                               : T("Off · Optional. Connect ChatGPT, Claude, or another service.", table: "Settings")) {
            HStack(spacing: Space.l) {
                if usesOnlineAI { ActiveBadge() }
                button(usesOnlineAI ? T("Change…", table: "Settings") : T("Connect…", table: "Settings"), for: title) { showsOnlineSetup = true }
            }
        }
    }

    /// A row's button. VoiceOver also hears which row: “Connect…” stands here twice.
    private func button(_ label: String, for row: String, _ kind: ButtonKind = .secondary, _ action: @escaping () -> Void) -> some View {
        Button(label, action: action)
            .pippa(kind)
            .disabled(busy)
            .accessibilityLabel("\(row), \(label)")
    }

    /// Calm banner shown on Macs that can't run the local AI yet have no online AI connected.
    private var connectOnlineBanner: some View {
        SettingsBanner(symbol: "cloud", color: Theme.accent, ground: Theme.accentTint, edge: Theme.accent.opacity(0.22)) {
            Text(T("Connect an online AI to start", table: "Settings"))
                .font(Typo.callout.weight(.semibold))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            SettingsNote(T("This Mac doesn’t have enough memory for the built-in AI. Connect ChatGPT, Claude, or another service below.", table: "Settings"))
        }
    }

    private func useLocal() {
        do {
            try settings.saveInferenceSettings(settings.inferenceSettings.onThisMac())
            failureState.wrappedValue = nil
        } catch {
            failureState.wrappedValue = error.localizedDescription
        }
    }

    private func useBuiltInLocal() {
        do {
            try settings.useBuiltInLocalAI()
            failureState.wrappedValue = nil
        } catch {
            failureState.wrappedValue = error.localizedDescription
        }
    }

    private func reloadMemoryCount() {
        let url = PiConversationDefault.memoryFile(support: Pippa.supportDirectory)
        memoryCountState.wrappedValue = PersonalMemoryStore.load(from: url).count
    }
}

/// What may go to an online AI: 2 plain choices, per-app disclosure, and Mac access with explicit confirmation.
struct SharingSettings: View {
    @ObservedObject var settings: SettingsModel
    var handoff: ShareDestination?

    private let failureState = State<String?>(initialValue: nil)
    private let perAppExpandedState = State(initialValue: false)
    private let pendingMacAccessState = State<ShareDestination?>(initialValue: nil)

    private var sharing: SourceSharing { settings.inferenceSettings.sharing }
    private var commonRule: SharingRule? {
        SharingSource.allCases.allSatisfy { sharing[$0] == sharing.mail } ? sharing.mail : nil
    }
    private var serviceName: String {
        if let handoff { return OnlineServiceNames.displayName(for: handoff) }
        return OnlineServiceNames.activeLabel(for: settings.inferenceSettings)
    }

    var body: some View {
        SettingsSection(title: T("What may go to %@", table: "Settings", serviceName), footer: failureState.wrappedValue) {
            if settings.inferenceSettings.usesOnlineAI {
                if let active = settings.activeDestination {
                    macAccessRow(active, allowed: settings.hasMacAccess)
                } else {
                    SettingsRow(title: T("Mac access", table: "Settings"), detail: T("Checking…", table: "Settings")) {
                        ProgressView().controlSize(.small)
                    }
                }
                SettingsDivider()
            }
            SettingsRow(title: settings.hasMacAccess ? T("Manual sharing with +", table: "Settings") : T("Apps and files", table: "Settings"),
                        detail: sharingDetail) {
                Picker(T("Apps and files", table: "Settings"), selection: Binding(
                    get: { commonRule }, set: { if let rule = $0 { applyToAll(rule) } }
                )) {
                    Text(T("Ask before sharing", table: "Settings")).tag(SharingRule.ask as SharingRule?)
                    Text(T("Only on this Mac", table: "Settings")).tag(SharingRule.localOnly as SharingRule?)
                    if commonRule == nil {
                        Text(T("Custom", table: "Views")).tag(nil as SharingRule?).disabled(true)
                    }
                }
                .labelsHidden()
            }
            SettingsDivider()
            SettingsDisclosure(title: T("Choose per app", table: "Settings"), isExpanded: perAppExpandedState.projectedValue) {
                SettingsDivider()
                sourceRows
            }

            if let handoff {
                let handoffName = OnlineServiceNames.displayName(for: handoff)
                SettingsDivider()
                SettingsRow(title: T("Single questions", table: "Settings"),
                            detail: T("While Pippa uses this Mac, “Ask %@…” in chat sends one reviewed question to %@.", table: "Settings",
                                      handoffName, handoffName)) {
                    Button(T("Remove", table: "Settings")) {
                        save(sharing, removeRecipient: true)
                    }
                    .pippa(.quiet)
                }
            }
        }
        .onChange(of: commonRule, initial: true) { _, rule in
            if rule == nil { perAppExpandedState.wrappedValue = true }
        }
        .sheet(isPresented: Binding(
            get: { pendingMacAccessState.wrappedValue != nil },
            set: { if !$0 { pendingMacAccessState.wrappedValue = nil } })) {
            if let pending = pendingMacAccessState.wrappedValue {
                MacAccessConfirmationSheet(
                    settings: settings,
                    destination: pending,
                    serviceName: OnlineServiceNames.displayName(for: pending),
                    close: { pendingMacAccessState.wrappedValue = nil },
                    onResult: { failureState.wrappedValue = $0 }
                )
            }
        }
    }

    private var sharingDetail: String {
        if settings.hasMacAccess {
            return T("Applies only to what you share with +.", table: "Settings")
        }
        switch commonRule {
        case .ask: return T("Review the exact text before sharing it.", table: "Settings")
        case .localOnly: return T("Only what you type goes online.", table: "Settings")
        case nil: return T("Review the rules for each app below.", table: "Settings")
        }
    }

    private var sourceRows: some View {
        ForEach(Array(SharingSource.allCases.enumerated()), id: \.element) { index, source in
            if index > 0 { SettingsDivider() }
            SettingsRow(title: source.displayName) {
                Picker(source.displayName, selection: Binding(
                    get: { sharing[source] },
                    set: { rule in
                        var updated = sharing
                        updated[source] = rule
                        save(updated)
                    })) {
                    Text(T("Ask before sharing", table: "Settings")).tag(SharingRule.ask)
                    Text(T("Only on this Mac", table: "Settings")).tag(SharingRule.localOnly)
                }
                .labelsHidden()
                .fixedSize()
            }
        }
    }

    /// Turning OFF is 1 immediate click; turning ON requires explicit confirmation with re-verification.
    private func macAccessRow(_ active: ShareDestination, allowed: Bool) -> some View {
        let title = T("Mac access", table: "Settings")
        let detail: String
        if !active.isVerified {
            detail = T("Pippa can’t confirm which account %@ uses, so Mac access isn’t available.", table: "Settings", serviceName)
        } else if allowed {
            detail = T("%@ can read Mail, your other apps and files directly when you ask.", table: "Settings", serviceName)
        } else if settings.inferenceSettings.macAccess != nil {
            detail = T("Off, because your permission was for another AI or account.", table: "Settings")
        } else {
            detail = T("Lets %@ read Mail, your other apps and files when you ask.", table: "Settings", serviceName)
        }
        return SettingsRow(title: title, detail: detail) {
            Toggle(title, isOn: Binding(get: { allowed }, set: { on in
                if on {
                    guard active.isVerified else { return }
                    pendingMacAccessState.wrappedValue = active
                } else {
                    do {
                        try settings.revokeMacAccess()
                        failureState.wrappedValue = nil
                    } catch {
                        failureState.wrappedValue = error.localizedDescription
                    }
                }
            }))
            .labelsHidden()
            .toggleStyle(.switch)
            .disabled(!allowed && !active.isVerified)
        }
    }

    private func applyToAll(_ rule: SharingRule) {
        var updated = sharing
        for source in SharingSource.allCases {
            updated[source] = rule
        }
        save(updated)
    }

    private func save(_ updated: SourceSharing, removeRecipient: Bool = false) {
        do {
            try settings.saveSharing(updated, removeRecipient: removeRecipient)
            failureState.wrappedValue = nil
        } catch {
            failureState.wrappedValue = error.localizedDescription
        }
    }
}

/// Calm explicit confirmation sheet before granting an online AI access to Mac apps and files.
private struct MacAccessConfirmationSheet: View {
    @ObservedObject var settings: SettingsModel
    var destination: ShareDestination
    var serviceName: String
    var close: () -> Void
    var onResult: (String?) -> Void

    private let verifyingState = State(initialValue: false)
    private var verifying: Bool {
        get { verifyingState.wrappedValue }
        nonmutating set { verifyingState.wrappedValue = newValue }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xl) {
            HStack(spacing: Space.ml) {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(Typo.body.weight(.semibold))
                    .foregroundStyle(Theme.need)
                    .frame(width: 30, height: 30)
                    .background(Theme.needTint, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                    .accessibilityHidden(true)
                Text(T("Allow %@ to use your Mac?", table: "Settings", serviceName))
                    .font(Typo.headline)
                    .foregroundStyle(Theme.ink)
            }

            VStack(alignment: .leading, spacing: Space.m) {
                bullet(symbol: "arrow.up.right.circle",
                       text: T("What %@ reads from your apps, files, and saved facts goes directly to %@.", table: "Settings", serviceName, serviceName))
                bullet(symbol: "hand.raised",
                       text: T("macOS permissions still apply. Sending a mail always requires your confirmation.", table: "Settings"))
                bullet(symbol: "person.crop.circle.badge.checkmark",
                       text: T("This replaces any previous grant and applies only to %@ on this account.", table: "Settings", destination.label))
            }
            .padding(Space.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.chatCard, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 1)
            }

            HStack(spacing: Space.l) {
                Spacer()
                Button(T("Cancel", table: "Settings")) { close() }
                    .keyboardShortcut(.cancelAction)
                    .pippa(.secondary)
                    .disabled(verifying)
                Button(T("Allow Mac Access", table: "Settings")) { confirm() }
                    .pippa(.primary)
                    .disabled(verifying)
            }
        }
        .font(Typo.callout)
        .foregroundStyle(Theme.ink)
        .padding(Space.x3)
        .frame(width: 460)
        .background(Color(nsColor: Theme.chatTint))
    }

    private func bullet(symbol: String, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.m) {
            Image(systemName: symbol)
                .font(Typo.callout)
                .foregroundStyle(Theme.ink2)
                .frame(width: 18, alignment: .center)
                .accessibilityHidden(true)
            Text(text)
                .font(Typo.callout)
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func confirm() {
        guard !verifying else { return }
        verifying = true
        Task {
            do {
                try await settings.grantMacAccess(to: destination)
                onResult(nil)
            } catch {
                onResult(error.localizedDescription)
            }
            close()
        }
    }
}

/// Web search and personal memory, simplified for local-only vs online mode.
struct OptionalCapabilitySettings: View {
    @ObservedObject var settings: SettingsModel
    /// The online AI beside the one on this Mac, by name.
    var onlineService: String?
    var memoryCount = 0
    var onViewMemory: () -> Void = {}
    private let failureState = State<String?>(initialValue: nil)

    private var memoryDetail: String {
        switch memoryCount {
        case 0: T("Nothing saved yet", table: "Settings")
        case 1: T("1 saved fact", table: "Settings")
        default: T("%lld saved facts", table: "Settings", memoryCount)
        }
    }

    var body: some View {
        SettingsSection(title: T("What Pippa can use", table: "Settings"),
                        footer: failureState.wrappedValue ?? T("Changes apply from your next question.", table: "Settings")) {
            SettingsRow(title: T("Web search", table: "Settings"),
                        detail: T("Asks you before the first search in each conversation.", table: "Settings")) {
                if onlineService == nil {
                    Toggle(T("Web search", table: "Settings"), isOn: binding(online: false, \.web))
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
            }
            // One line for each AI, its switch in the column of all the others.
            if let onlineService {
                VStack(spacing: Space.m) {
                    perAI(T("With the AI on this Mac", table: "Settings"), online: false)
                    perAI(T("With %@", table: "Settings", onlineService), online: true)
                }
                .padding(.bottom, Space.l)
            }
            SettingsDivider()
            SettingsRow(title: T("What Pippa remembers", table: "Settings"), detail: memoryDetail) {
                HStack(spacing: Space.l) {
                    Button(T("View…", table: "Settings"), action: onViewMemory).pippa(.quiet)
                    Toggle(T("What Pippa remembers", table: "Settings"), isOn: binding(online: false, \.memory))
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
            }
        }
    }

    private func perAI(_ label: String, online: Bool) -> some View {
        HStack(spacing: Space.l) {
            Text(label).font(Typo.callout).foregroundStyle(Theme.ink).accessibilityHidden(true)
            Spacer(minLength: Space.m)
            Toggle(label, isOn: binding(online: online, \.web))
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel("\(T("Web search", table: "Settings")), \(label)")
        }
        .padding(.leading, Space.l)
        .overlay(alignment: .leading) { Capsule().fill(Theme.hairlineLifted).frame(width: 2) }
    }

    private func binding(online: Bool, _ key: WritableKeyPath<OptionalCapabilities.Choice, Bool>) -> Binding<Bool> {
        Binding(
            get: { settings.inferenceSettings.capabilities[online: online][keyPath: key] },
            set: { on in
                var capabilities = settings.inferenceSettings.capabilities
                capabilities[online: online][keyPath: key] = on
                do {
                    try settings.saveCapabilities(capabilities)
                    failureState.wrappedValue = nil
                } catch {
                    failureState.wrappedValue = error.localizedDescription
                }
            }
        )
    }
}

/// Updates: Pippa's icon, version, calm automatic-update status, and Check Now / Install and Restart.
struct UpdateSettings: View {
    @ObservedObject private var updates = Updates.shared

    var body: some View {
        SettingsScroll(tab: .updates) {
            if AppBundleLocation.outsideApplications {
                MoveToApplicationsCard()
            }
            SettingsSection(footer: T("Pippa checks for updates automatically and installs them quietly when you quit.", table: "Settings")) {
                HStack(spacing: Space.l) {
                    appIcon
                    VStack(alignment: .leading, spacing: Space.xs) {
                        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                            Text(verbatim: "Pippa")
                                .font(Typo.headline)
                                .foregroundStyle(Theme.ink)
                            Text(AppVersion.label)
                                .font(Typo.footnote)
                                .foregroundStyle(Theme.ink2)
                                .monospacedDigit()
                        }
                        statusView
                    }
                    .layoutPriority(1)
                    Spacer(minLength: Space.m)
                    actionButton.fixedSize()
                }
                .settingsBlock()

                if updates.readyVersion != nil {
                    SettingsDivider()
                    SettingsNote(T("Pippa restarts and is back in a few seconds.", table: "Settings"))
                        .settingsBlock()
                }
            }
        }
    }

    @ViewBuilder private var appIcon: some View {
        if Bundle.main.bundleURL.pathExtension == "app", let icon = NSApplication.shared.applicationIconImage {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: 40, height: 40)
                .accessibilityHidden(true)
        } else {
            PippaMark(size: 38, state: .ruht)
                .frame(width: 40, height: 40)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var statusView: some View {
        if let ready = updates.readyVersion {
            SettingsStatus(symbol: "arrow.down.circle.fill", color: Theme.ok,
                           text: T("Pippa %@ is ready to install", table: "Settings", ready))
        } else if Updates.available {
            SettingsStatus(symbol: "checkmark.circle.fill", color: Theme.ok,
                           text: T("Automatic updates are on", table: "Settings"))
        } else {
            SettingsStatus(symbol: "info.circle", color: Theme.ink3,
                           text: T("Automatic updates are available in the installed app", table: "Settings"))
        }
    }

    @ViewBuilder private var actionButton: some View {
        if updates.readyVersion != nil {
            Button(T("Install and Restart", table: "App")) { updates.installReadyNow() }
                .pippa(.primary)
                .disabled(updates.isChecking)
        } else {
            Button(updates.isChecking ? T("Checking…", table: "Settings") : T("Check Now", table: "Settings")) {
                updates.checkNow()
            }
            .pippa(.secondary)
            .disabled(!Updates.available || updates.isChecking)
        }
    }
}
