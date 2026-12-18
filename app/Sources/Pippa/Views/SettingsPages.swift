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

/// General: Applications nudge (if needed), shortcut, login item, Pippa Island, and Calm notices.
struct GeneralSettings: View {
    @ObservedObject var island = Island.shared
    @ObservedObject private var hotkeys = HotkeyCenter.shared
    private let hotkeyState = State(initialValue: Hotkey.current)
    private let loginStatusState = State(initialValue: SMAppService.mainApp.status)

    private var loginStatus: SMAppService.Status {
        get { loginStatusState.wrappedValue }
        nonmutating set { loginStatusState.wrappedValue = newValue }
    }

    var body: some View {
        SettingsScroll {
            if AppBundleLocation.outsideApplications {
                MoveToApplicationsCard()
            }
            SettingsSection {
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
                SettingsDivider()
                SettingsRow(title: T("Show Pippa Island", table: "Settings"),
                            detail: T("Sits at the top of your screen for quick questions and live status.", table: "Settings")) {
                    Toggle(T("Show Pippa Island", table: "Settings"), isOn: $island.isShown)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
            }
            CalmNoticeSettings()
        }
        .onAppear { loginStatus = SMAppService.mainApp.status }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginStatus = SMAppService.mainApp.status
        }
    }
}

/// Calm notices (opt-in proactivity): off by default; when on, 3 calm rows plus one collapsed disclosure.
struct CalmNoticeSettings: View {
    @ObservedObject private var coordinator = ProactivityCoordinator.shared
    private let editingQuietHoursState = State(initialValue: false)
    private let detailsExpandedState = State(initialValue: false)

    private var editingQuietHours: Bool {
        get { editingQuietHoursState.wrappedValue }
        nonmutating set { editingQuietHoursState.wrappedValue = newValue }
    }

    var body: some View {
        let settings = coordinator.settings
        let footer = settings.enabled
            ? T("Notices pause during quiet hours, Focus, and while your Mac is locked.", table: "Settings")
            : T("Off by default. Everything stays on this Mac.", table: "Settings")
        SettingsSection(title: T("Calm notices", table: "Settings"), footer: footer) {
            SettingsRow(title: T("Calm notices", table: "Settings"),
                        detail: T("Pippa prepares helpful updates quietly in the background.", table: "Settings")) {
                Toggle(T("Calm notices", table: "Settings"), isOn: Binding(
                    get: { settings.enabled },
                    set: { coordinator.setEnabled($0) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            if settings.enabled {
                SettingsDivider()
                SettingsRow(title: T("For You & routines", table: "Settings"), detail: routinesSummary) {
                    Button(T("Open For You…", table: "Settings")) { coordinator.openDesk() }.pippa(.secondary)
                }
                SettingsDivider()
                quietAtNight(settings)
                SettingsDivider()
                DisclosureGroup(isExpanded: detailsExpandedState.projectedValue) {
                    VStack(alignment: .leading, spacing: 0) {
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
                    .padding(.top, Space.xs)
                } label: {
                    Text(T("Schedule, folder & notice limits", table: "Settings"))
                        .font(Typo.callout)
                        .foregroundStyle(Theme.ink)
                }
                .settingsBlock()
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
                    detail: T("How many notices may appear in Pippa Island each day. Everything else waits quietly in For You.", table: "Settings")) {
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

/// AI: calm privacy banner, where Pippa thinks (local-only default vs online AI), sharing rules, and abilities.
struct AISettings: View {
    @ObservedObject var settings: SettingsModel
    @ObservedObject var setup: SetupModel
    @ObservedObject private var chat = ChatModel.shared

    private let activeDestinationState = State<ShareDestination?>(initialValue: nil)
    private let showsOnlineSetupState = State(initialValue: false)
    private let showsMemorySheetState = State(initialValue: false)
    private let accountOptionsExpandedState = State(initialValue: false)
    private let memoryCountState = State(initialValue: 0)
    private let failureState = State<String?>(initialValue: nil)

    private var showsOnlineSetup: Bool {
        get { showsOnlineSetupState.wrappedValue }
        nonmutating set { showsOnlineSetupState.wrappedValue = newValue }
    }
    private var showsMemorySheet: Bool {
        get { showsMemorySheetState.wrappedValue }
        nonmutating set { showsMemorySheetState.wrappedValue = newValue }
    }
    private var accountOptionsExpanded: Bool {
        get { accountOptionsExpandedState.wrappedValue }
        nonmutating set { accountOptionsExpandedState.wrappedValue = newValue }
    }
    private var busy: Bool { settings.isActiveWork || chat.isAnswering }

    private var usesOnlineAI: Bool { settings.inferenceSettings.usesOnlineAI }
    private var handoff: ShareDestination? { ShareDestination.handoff(settings.inferenceSettings, recipients: .unresolved) }
    private var hasLegacyConnection: Bool {
        settings.inferenceSettings.activePiModel == nil && settings.inferenceSettings.connection != nil
    }
    private var isLocalOnlyDefault: Bool { !usesOnlineAI && handoff == nil && !hasLegacyConnection }
    private var activeDestination: ShareDestination? { usesOnlineAI ? activeDestinationState.wrappedValue : nil }
    private var activeServiceName: String { OnlineServiceNames.activeLabel(for: settings.inferenceSettings) }
    private var macAccess: Bool { settings.inferenceSettings.allowsMacAccess(activeDestination) }

    private var bannerMode: PrivacyModeBanner.Mode {
        guard usesOnlineAI else { return .localOnly }
        return macAccess
            ? .onlineWithMacAccess(serviceName: activeServiceName)
            : .online(serviceName: activeServiceName)
    }

    var body: some View {
        SettingsScroll {
            if usesOnlineAI || setup.lead != .online {
                PrivacyModeBanner(
                    mode: bannerMode,
                    canSwitchToMac: !busy,
                    onSwitchToMac: setup.lead == .online ? nil : { useLocal() }
                )
            } else {
                connectOnlineBanner
            }

            wherePippaThinks

            if let failure = failureState.wrappedValue {
                Text(failure)
                    .font(Typo.footnote)
                    .foregroundStyle(Theme.need)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Keep existing Keychain connections usable until the person switches to a newer sign-in.
            if hasLegacyConnection {
                ModelConnectionSettings(model: settings)
            }

            if !isLocalOnlyDefault {
                SharingSettings(settings: settings, active: activeDestination, handoff: handoff) {
                    await resolveDestination()
                }
            }

            OptionalCapabilitySettings(
                settings: settings,
                showsOnlineWeb: !isLocalOnlyDefault,
                memoryCount: memoryCountState.wrappedValue,
                onViewMemory: { showsMemorySheet = true }
            )
        }
        .task(id: settings.inferenceSettings) { await resolveDestination() }
        .onAppear { reloadMemoryCount() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            reloadMemoryCount()
        }
        .sheet(isPresented: showsOnlineSetupState.projectedValue) {
            OnlineSetupSheet(settings: settings, setup: setup) { showsOnlineSetup = false }
        }
        .sheet(isPresented: showsMemorySheetState.projectedValue) {
            MemorySettingsSheet(close: { showsMemorySheet = false }, onChange: { reloadMemoryCount() })
        }
    }

    @ViewBuilder private var wherePippaThinks: some View {
        if !usesOnlineAI && !setup.isReady && setup.lead != .online {
            // The setup card is a raised surface itself: keep it out of a second card box.
            VStack(alignment: .leading, spacing: Space.m) {
                Text(T("Where Pippa thinks", table: "Settings"))
                    .font(Typo.callout.weight(.semibold))
                    .foregroundStyle(Theme.ink)
                    .accessibilityAddTraits(.isHeader)
                SetupCard(setup: setup, showsOnlineOption: false, showsPDFHint: false)
            }
            SettingsSection {
                onlineAIRow
                if !isLocalOnlyDefault {
                    SettingsDivider()
                    accountOptionsDisclosure
                }
            }
        } else {
            SettingsSection(title: T("Where Pippa thinks", table: "Settings")) {
                localAIRow
                SettingsDivider()
                onlineAIRow
                if !isLocalOnlyDefault {
                    SettingsDivider()
                    accountOptionsDisclosure
                }
            }
        }
    }

    @ViewBuilder private var localAIRow: some View {
        if !usesOnlineAI {
            if setup.isReady {
                SettingsRow(title: T("On this Mac", table: "App"),
                            detail: T("Ready · Chosen automatically for your Mac", table: "Settings")) {
                    ActiveBadge()
                }
            } else {
                SettingsRow(title: T("On this Mac", table: "App"),
                            detail: T("Needs 16 GB memory · Use an online AI below", table: "Settings")) {
                    SettingsStatus(symbol: "info.circle", color: Theme.ink3, text: T("Unavailable", table: "Settings"))
                }
            }
        } else {
            if setup.isReady {
                SettingsRow(title: T("On this Mac", table: "App"),
                            detail: T("Ready · Chosen automatically for your Mac", table: "Settings")) {
                    Button(T("Use this Mac", table: "Settings")) { useLocal() }
                        .pippa(.secondary)
                        .disabled(busy)
                }
            } else if setup.lead == .online {
                SettingsRow(title: T("On this Mac", table: "App"),
                            detail: T("Needs 16 GB memory · Online AI is active", table: "Settings")) {
                    SettingsStatus(symbol: "info.circle", color: Theme.ink3, text: T("Unavailable", table: "Settings"))
                }
            } else {
                SettingsRow(title: T("On this Mac", table: "App"),
                            detail: T("Not set up yet", table: "Settings")) {
                    Button(T("Use this Mac", table: "Settings")) { useLocal() }
                        .pippa(.quiet)
                        .disabled(busy)
                }
            }
        }
    }

    @ViewBuilder private var onlineAIRow: some View {
        if usesOnlineAI {
            HStack(spacing: Space.l) {
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(T("Online AI", table: "Settings"))
                        .font(Typo.callout)
                        .foregroundStyle(Theme.ink)
                    HStack(spacing: Space.s) {
                        Text(activeServiceName)
                            .font(Typo.footnote.weight(.medium))
                            .foregroundStyle(Theme.ink2)
                        SettingsStatus(symbol: "checkmark.circle.fill", color: Theme.ok, text: T("Connected", table: "Settings"))
                    }
                }
                .layoutPriority(1)
                Spacer(minLength: Space.m)
                Button(T("Change…", table: "Settings")) { showsOnlineSetup = true }
                    .pippa(.secondary)
                    .disabled(busy)
                    .fixedSize()
            }
            .settingsBlock()
        } else {
            SettingsRow(title: T("Online AI", table: "Settings"),
                        detail: T("Off · Optional. Connect ChatGPT, Claude, or another service.", table: "Settings")) {
                Button(T("Connect…", table: "Settings")) { showsOnlineSetup = true }
                    .pippa(.secondary)
                    .disabled(busy)
            }
        }
    }

    private var accountOptionsDisclosure: some View {
        DisclosureGroup(isExpanded: accountOptionsExpandedState.projectedValue) {
            if accountOptionsExpanded {
                PiProviderSettings(settings: settings, embedded: true)
                    .padding(.top, Space.xs)
            }
        } label: {
            Text(T("Account & options", table: "Settings"))
                .font(Typo.callout)
                .foregroundStyle(Theme.ink)
        }
        .settingsBlock()
    }

    /// Calm banner shown on Macs that can't run the local AI yet have no online AI connected.
    private var connectOnlineBanner: some View {
        HStack(spacing: Space.l) {
            Image(systemName: "cloud")
                .font(Typo.body.weight(.semibold))
                .foregroundStyle(Theme.accent)
                .frame(width: 30, height: 30)
                .background(Theme.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(T("Connect an online AI to start", table: "Settings"))
                    .font(Typo.callout.weight(.semibold))
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text(T("This Mac doesn’t have enough memory for the built-in AI. Connect ChatGPT, Claude, or another service below.", table: "Settings"))
                    .font(Typo.footnote)
                    .foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .layoutPriority(1)

            Spacer(minLength: Space.m)
        }
        .padding(.horizontal, Space.xl)
        .padding(.vertical, Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.accentTint, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .strokeBorder(Theme.accent.opacity(0.22), lineWidth: 1)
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

    private func resolveDestination() async {
        let current = settings.inferenceSettings
        guard current.usesOnlineAI else {
            activeDestinationState.wrappedValue = nil
            return
        }
        let resolved = await Task.detached { ShareDestination.active(current) }.value
        guard !Task.isCancelled, settings.inferenceSettings == current else { return }
        activeDestinationState.wrappedValue = resolved
    }

    private func reloadMemoryCount() {
        let url = PiConversationDefault.memoryFile(support: Pippa.supportDirectory)
        memoryCountState.wrappedValue = PersonalMemoryStore.load(from: url).count
    }
}

/// What may go to an online AI: 2 plain choices, per-app disclosure, and Mac access with explicit confirmation.
struct SharingSettings: View {
    @ObservedObject var settings: SettingsModel
    var active: ShareDestination?
    var handoff: ShareDestination?
    var onRefreshDestination: () async -> Void

    private let failureState = State<String?>(initialValue: nil)
    private let perAppExpandedState = State(initialValue: false)
    private let pendingMacAccessState = State<ShareDestination?>(initialValue: nil)

    private var sharing: SourceSharing { settings.inferenceSettings.sharing }
    private var allAsk: Bool { SharingSource.allCases.allSatisfy { sharing[$0] == .ask } }
    private var allLocalOnly: Bool { SharingSource.allCases.allSatisfy { sharing[$0] == .localOnly } }
    private var isCustomMix: Bool { !allAsk && !allLocalOnly }
    private var macAccess: Bool { settings.inferenceSettings.allowsMacAccess(active) }

    private var serviceName: String {
        if settings.inferenceSettings.usesOnlineAI {
            return OnlineServiceNames.activeLabel(for: settings.inferenceSettings)
        }
        if let handoff {
            return handoffDisplayName(handoff)
        }
        return T("Online AI", table: "Settings")
    }

    var body: some View {
        SettingsSection(title: T("What may go to %@", table: "Settings", serviceName), footer: failureState.wrappedValue) {
            sharingChoiceRow(
                selected: allAsk,
                title: T("Ask before sharing (recommended)", table: "Settings"),
                detail: T("Pippa shows you the exact text before sending anything from your apps or files.", table: "Settings")
            ) {
                applyToAll(.ask)
            }
            SettingsDivider()
            sharingChoiceRow(
                selected: allLocalOnly,
                title: T("Never share Mac data", table: "Settings"),
                detail: T("Only what you type goes online.", table: "Settings")
            ) {
                applyToAll(.localOnly)
            }
            SettingsDivider()
            DisclosureGroup(isExpanded: perAppExpandedState.projectedValue) {
                VStack(alignment: .leading, spacing: 0) {
                    if macAccess {
                        SettingsNote(T("While Mac access is on, these rules only apply when you manually share via +.", table: "Settings"))
                            .padding(.top, Space.s)
                            .padding(.bottom, Space.s)
                    }
                    sourceRows
                }
                .opacity(macAccess ? 0.6 : 1)
            } label: {
                HStack(spacing: Space.s) {
                    Text(T("Choose per app", table: "Settings"))
                        .font(Typo.callout)
                        .foregroundStyle(Theme.ink)
                    if isCustomMix {
                        Text(T("Custom", table: "Views"))
                            .font(Typo.caption)
                            .foregroundStyle(Theme.ink2)
                    }
                }
                .opacity(macAccess ? 0.6 : 1)
            }
            .settingsBlock()

            if let active, settings.inferenceSettings.usesOnlineAI {
                SettingsDivider()
                macAccessRow(active, allowed: macAccess)
            }

            if let handoff {
                let handoffName = handoffDisplayName(handoff)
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
        .onAppear {
            if isCustomMix { perAppExpandedState.wrappedValue = true }
        }
        .onChange(of: sharing) { _, _ in
            if isCustomMix { perAppExpandedState.wrappedValue = true }
        }
        .sheet(isPresented: Binding(
            get: { pendingMacAccessState.wrappedValue != nil },
            set: { if !$0 { pendingMacAccessState.wrappedValue = nil } })) {
            if let pending = pendingMacAccessState.wrappedValue {
                MacAccessConfirmationSheet(
                    settings: settings,
                    destination: pending,
                    serviceName: serviceName,
                    close: { pendingMacAccessState.wrappedValue = nil },
                    onSuccess: {
                        failureState.wrappedValue = nil
                        Task { await onRefreshDestination() }
                    },
                    onFailure: { message in
                        failureState.wrappedValue = message
                        Task { await onRefreshDestination() }
                    }
                )
            }
        }
    }

    private func sharingChoiceRow(selected: Bool, title: String, detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: Space.m) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .font(Typo.body)
                    .foregroundStyle(selected ? Theme.accent : Theme.ink3)
                    .padding(.top, 1)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(title)
                        .font(Typo.callout)
                        .foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(detail)
                        .font(Typo.footnote)
                        .foregroundStyle(Theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .settingsBlock()
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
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
        let title = T("Let %@ use your Mac apps & files", table: "Settings", serviceName)
        let detail = active.isVerified
            ? T("%@ can read Mail, Calendar, Reminders, Notes, Contacts, Photos, and your files when you ask. Confirmations and macOS permissions still apply, and you can turn this off anytime.", table: "Settings", serviceName)
            : T("Pippa can’t confirm which account %@ uses, so Mac access isn’t available.", table: "Settings", serviceName)
        return SettingsRow(title: title, detail: detail) {
            Toggle(title, isOn: Binding(get: { allowed }, set: { on in
                if on {
                    guard active.isVerified else { return }
                    pendingMacAccessState.wrappedValue = active
                } else {
                    do {
                        try settings.saveMacAccess(active, allowed: false)
                        failureState.wrappedValue = nil
                    } catch {
                        failureState.wrappedValue = error.localizedDescription
                        Task { await onRefreshDestination() }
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

    private func handoffDisplayName(_ handoff: ShareDestination) -> String {
        if let model = settings.inferenceSettings.handoffModel {
            return OnlineServiceNames.displayName(for: model.providerID, fallback: model.providerName)
        }
        if let conn = settings.inferenceSettings.handoffLegacyConnection {
            return OnlineServiceNames.displayName(for: conn.provider.rawValue, fallback: conn.provider.displayName)
        }
        return handoff.provider
    }
}

/// Calm explicit confirmation sheet before granting an online AI access to Mac apps and files.
private struct MacAccessConfirmationSheet: View {
    @ObservedObject var settings: SettingsModel
    var destination: ShareDestination
    var serviceName: String
    var close: () -> Void
    var onSuccess: () -> Void
    var onFailure: (String) -> Void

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
                       text: T("What %@ reads from your apps, files, and saved details goes directly to %@.", table: "Settings", serviceName, serviceName))
                bullet(symbol: "hand.raised",
                       text: T("Pippa still asks before sending emails, editing files, or updating your calendar and reminders.", table: "Settings"))
                bullet(symbol: "person.crop.circle.badge.checkmark",
                       text: T("Only applies to this account. You can turn it off in one click anytime.", table: "Settings"))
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
        let expected = destination
        let currentSettings = settings.inferenceSettings
        Task { @MainActor in
            let live = await Task.detached { ShareDestination.active(currentSettings) }.value
            verifying = false
            guard let live, live.isVerified, live == expected else {
                onFailure(T("The online AI changed. Check it and try again.", table: "Settings"))
                close()
                return
            }
            do {
                try settings.saveMacAccess(live, allowed: true)
                onSuccess()
                close()
            } catch {
                onFailure(error.localizedDescription)
                close()
            }
        }
    }
}

/// Web search and personal memory, simplified for local-only vs online mode.
struct OptionalCapabilitySettings: View {
    @ObservedObject var settings: SettingsModel
    var showsOnlineWeb = false
    var memoryCount = 0
    var onViewMemory: () -> Void = {}
    private let failureState = State<String?>(initialValue: nil)

    private var memoryDetail: String {
        if memoryCount == 1 {
            return T("1 saved detail", table: "Settings")
        }
        return T("%lld saved details", table: "Settings", memoryCount)
    }

    var body: some View {
        SettingsSection(title: T("What Pippa can use", table: "Settings"),
                        footer: failureState.wrappedValue ?? T("Changes apply from your next question.", table: "Settings")) {
            if showsOnlineWeb {
                SettingsRow(title: T("Web search", table: "Settings"),
                            detail: T("Look things up online when you ask. Pippa always asks first.", table: "Settings")) {
                    VStack(alignment: .trailing, spacing: Space.xs) {
                        labeledToggle(T("On this Mac", table: "App"), title: T("Web search", table: "Settings"), online: false, \.web)
                        labeledToggle(T("Online", table: "Settings"), title: T("Web search", table: "Settings"), online: true, \.web)
                    }
                }
            } else {
                SettingsRow(title: T("Web search", table: "Settings"),
                            detail: T("Look things up online when you ask. Pippa always asks first.", table: "Settings")) {
                    Toggle(T("Web search", table: "Settings"), isOn: binding(online: false, \.web))
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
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

    private func labeledToggle(_ label: String, title: String, online: Bool, _ key: WritableKeyPath<OptionalCapabilities.Choice, Bool>) -> some View {
        Toggle(label, isOn: binding(online: online, key))
            .toggleStyle(.switch)
            .controlSize(.small)
            .accessibilityLabel("\(title), \(label)")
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
        SettingsScroll {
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
