import AppKit
import PippaCore
import SwiftUI

private let focusSettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Focus")!

/// What Pippa may use on this Mac, as macOS keeps it.
/// Reading status (`read()`) is strictly read-only and never launches Mail or Notes or shows a prompt.
/// Requesting access (`request()`) runs only after an explicit click on an Allow button.
enum MacPermission: CaseIterable {
    case mail, calendar, reminders, notes, contacts, photos, files, microphone, accessibility

    static let macAppsAndFiles: [MacPermission] = [.mail, .calendar, .reminders, .notes, .contacts, .photos, .files]
    static let checkableMacApps: [MacPermission] = [.mail, .calendar, .reminders, .notes, .contacts, .photos]
    static let voiceAndScreen: [MacPermission] = [.microphone, .accessibility]

    var name: String {
        switch self {
        case .mail: Integration.mail.appName
        case .calendar: Integration.calendar.appName
        case .reminders: Integration.reminders.appName
        case .notes: NotesScript.appName
        case .contacts: ContactsStore.appName
        case .photos: PhotosLibrary.appName
        case .files: T("Files & Folders", table: "Settings")
        case .microphone: T("Microphone", table: "Settings")
        case .accessibility: T("Reading open windows", table: "Settings")
        }
    }

    /// What Pippa does with it, in one short line.
    var brief: String {
        switch self {
        case .mail: T("Reads mails and saves drafts.", table: "Settings")
        case .calendar: T("Checks, adds and changes events.", table: "Settings")
        case .reminders: T("Checks, adds and changes reminders.", table: "Settings")
        case .notes: T("Reads unlocked notes, never locked ones.", table: "Settings")
        case .contacts: T("Looks up names, emails and numbers.", table: "Settings")
        case .photos: T("Finds photos to attach in chat.", table: "Settings")
        case .files: T("Reads and sorts folders you choose.", table: "Settings")
        case .microphone: T("Dictate questions on this Mac.", table: "Settings")
        case .accessibility: T("Reads text in the open app.", table: "Settings")
        }
    }

    /// What the line leaves out, where there is a limit worth knowing.
    var caveat: String? {
        switch self {
        case .mail:
            T("Reads mails you ask about and saves drafts. Never sends without asking.", table: "Settings")
        case .files:
            T("Reads or organizes folders you choose. macOS asks the first time for each folder.", table: "Settings")
        case .accessibility:
            T("Reads text in the open app when you ask. Changes selected text only when you press Replace. Never reads passwords.", table: "Settings")
        case .calendar, .reminders, .notes, .contacts, .photos, .microphone: nil
        }
    }

    var symbol: String {
        switch self {
        case .mail: "envelope"
        case .calendar: "calendar"
        case .reminders: "checklist"
        case .notes: "note.text"
        case .contacts: "person.crop.circle"
        case .photos: "photo.on.rectangle"
        case .files: "folder"
        case .microphone: "mic"
        case .accessibility: "macwindow.on.rectangle"
        }
    }

    /// The matching area in System Settings → Privacy & Security.
    var settingsURL: URL {
        switch self {
        case .mail: Integration.mail.settingsURL
        case .calendar: Integration.calendar.settingsURL
        case .reminders: Integration.reminders.settingsURL
        case .notes: PermissionRepairTarget.automation.settingsURL
        case .contacts: ContactsStore.settingsURL
        case .photos: PhotosLibrary.settingsURL
        case .files: PermissionRepairTarget.filesAndFolders.settingsURL
        case .microphone: PermissionRepairTarget.microphone.settingsURL
        case .accessibility: PermissionRepairTarget.accessibility.settingsURL
        }
    }

    /// Strictly read-only status check: never triggers a TCC prompt and never launches Mail or Notes.
    func read() async -> IntegrationAccess? {
        switch self {
        case .calendar: await SystemIntegrations().access(.calendar)
        case .reminders: await SystemIntegrations().access(.reminders)
        case .mail: await SystemIntegrations().access(.mail)
        case .notes: await SystemNotesReader.nonLaunchingAccess()
        case .photos: await PhotosLibrary.libraryAccess(ask: false)
        case .contacts: await SystemContactsStore().access(ask: false)
        case .microphone: VoiceMicrophoneAccess.accessStatus()
        case .accessibility: SystemAccessibilityFrontReader().accessibilityAccess(ask: false)
        case .files: nil
        }
    }

    /// Explicit user-gesture permission request triggered by clicking Allow or Open & Allow in Settings.
    func request() async -> IntegrationAccess? {
        switch self {
        case .calendar:
            return await SystemIntegrations().requestAccess(.calendar)
        case .reminders:
            return await SystemIntegrations().requestAccess(.reminders)
        case .mail:
            return await SystemIntegrations().requestAccess(.mail)
        case .notes:
            return await SystemNotesReader().access(ask: true)
        case .photos:
            return await PhotosLibrary.libraryAccess(ask: true)
        case .contacts:
            return await SystemContactsStore().access(ask: true)
        case .microphone:
            let granted = await VoiceMicrophoneAccess.requestAccess()
            return granted ? .granted : VoiceMicrophoneAccess.accessStatus()
        case .accessibility:
            let result = SystemAccessibilityFrontReader().accessibilityAccess(ask: true)
            await MainActor.run { _ = NSWorkspace.shared.open(settingsURL) }
            return result
        case .files:
            return nil
        }
    }
}

@MainActor
final class PermissionStatus: ObservableObject {
    static let shared = PermissionStatus()
    @Published private(set) var access: [MacPermission: IntegrationAccess] = [:]
    @Published private(set) var requesting: Set<MacPermission> = []
    /// False for snapshots: they show fixed states and never prompt macOS.
    private let live: Bool
    private var reading: Task<Void, Never>?

    var isLive: Bool { live }

    init() { live = true }

    init(sample: [MacPermission: IntegrationAccess]) {
        live = false
        access = sample
    }

    /// Reads every state again strictly read-only; Apple Events checks (Mail, Notes) run last.
    func refresh() {
        guard live else { return }
        reading?.cancel()
        reading = Task {
            let order: [MacPermission] = [.calendar, .reminders, .photos, .contacts, .microphone, .accessibility, .mail, .notes]
            for permission in order {
                let value = await permission.read()
                guard !Task.isCancelled else { return }
                access[permission] = value
            }
        }
    }

    /// Runs the native permission request after an explicit click, then refreshes all statuses.
    func request(_ permission: MacPermission) {
        guard live, !requesting.contains(permission) else { return }
        requesting.insert(permission)
        Task {
            let value = await permission.request()
            requesting.remove(permission)
            if let value { access[permission] = value }
            refresh()
        }
    }
}

/// Permissions: a summary, then one line per app with its state and one button, so the states read as a column.
struct PermissionSettings: View {
    @ObservedObject var status: PermissionStatus
    @ObservedObject private var settings = SettingsModel.shared
    @ObservedObject private var proactivity = ProactivityCoordinator.shared

    private var showsFocusRow: Bool {
        !TaskEngine.shared.overviews.isEmpty
            || proactivity.focusAuthorization == .denied
            || proactivity.focusAuthorization == .restricted
    }

    private var connectedAppCount: Int {
        MacPermission.checkableMacApps.filter { status.access[$0] == .granted }.count
    }

    private var deniedCount: Int {
        let base = MacPermission.allCases.filter { status.access[$0] == .denied }.count
        let focusDenied = showsFocusRow
            && (proactivity.focusAuthorization == .denied || proactivity.focusAuthorization == .restricted)
        return base + (focusDenied ? 1 : 0)
    }

    var body: some View {
        SettingsScroll(tab: .permissions) {
            healthBanner

            SettingsSection(title: T("Your Mac apps & files", table: "Settings")) {
                rows(MacPermission.macAppsAndFiles)
            }

            SettingsSection(title: T("Voice & screen", table: "Settings")) {
                rows(MacPermission.voiceAndScreen)
                if showsFocusRow {
                    SettingsDivider()
                    focusRow
                }
            }

            SettingsSection(title: T("Messages & other apps", table: "Settings")) {
                WhatsAppSettings()
                SettingsDivider()
                AppUseSettings(access: effectiveAccess(for: .accessibility), isRequesting: status.requesting.contains(.accessibility)) { status.request(.accessibility) }
            }

            SettingsSection(title: T("More", table: "Today")) {
                SelectionAppsSettings()
                BrowserDataSettings()
            }
        }
        .onAppear {
            status.refresh()
            if status.isLive { proactivity.refreshFocusAuthorization() }
        }
        // Back from System Settings: read again, but only while the window is open (a closed one keeps its pages).
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if SettingsWindow.shared.isVisible {
                status.refresh()
                if status.isLive { proactivity.refreshFocusAuthorization() }
            }
        }
    }

    /// In snapshot mode (`!status.isLive`), omitted permissions show as `.notDetermined` instead of an endless spinner.
    private func effectiveAccess(for permission: MacPermission) -> IntegrationAccess? {
        if let value = status.access[permission] { return value }
        if !status.isLive && permission != .files { return .notDetermined }
        return nil
    }

    private func rows(_ permissions: [MacPermission]) -> some View {
        ForEach(Array(permissions.enumerated()), id: \.element) { index, permission in
            if index > 0 { SettingsDivider() }
            row(permission)
        }
    }

    private func row(_ permission: MacPermission) -> some View {
        let appUse = settings.inferenceSettings.appUse, isAccessibility = permission == .accessibility
        return PermissionRow(symbol: permission.symbol, name: permission.name,
                             detail: isAccessibility && appUse ? T("Reads and works in apps you allow.", table: "Computer") : permission.brief,
                             info: isAccessibility ? AppUseWords.accessibilityWhy(on: appUse) : permission.caveat,
                             state: permission == .files ? .perFolder : .init(effectiveAccess(for: permission)),
                             isRequesting: status.requesting.contains(permission),
                             asksInSystemSettings: isAccessibility,
                             onAllow: { status.request(permission) },
                             onManage: { NSWorkspace.shared.open(permission.settingsURL) })
    }

    private var focusRow: some View {
        PermissionRow(symbol: "moon.fill", name: T("Focus status", table: "Settings"),
                      detail: T("Notices wait during a Focus.", table: "Settings"),
                      state: .init(proactivity.focusAuthorization), isRequesting: false,
                      onAllow: {
                          Task {
                              _ = await SystemFocusStatusReader.requestAuthorizationIfNeeded()
                              proactivity.refreshFocusAuthorization()
                          }
                      },
                      onManage: { NSWorkspace.shared.open(focusSettingsURL) })
    }

    private var healthBanner: some View {
        // A no is the person's choice, not a problem.
        let allConnected = connectedAppCount == MacPermission.checkableMacApps.count
        let title = T("%lld of %lld Mac apps connected", table: "Settings", connectedAppCount, MacPermission.checkableMacApps.count)
        return SettingsBanner(symbol: allConnected ? "checkmark.shield.fill" : "lock.shield.fill", color: Theme.ok,
                              ground: allConnected ? Theme.okTint : Theme.chatCard,
                              edge: allConnected ? Theme.ok.opacity(0.22) : Theme.hairline) {
            HStack(spacing: Space.s) {
                Text(title)
                    .font(Typo.callout.weight(.semibold))
                    .foregroundStyle(Theme.ink)
                    .monospacedDigit()
                InfoButton(title: title, text: [
                    T("For email and appointments, Pippa works with Apple’s Mail and Calendar. Add your Google, Outlook or Exchange account there and she can use it too.", table: "Settings"),
                    AppUseWords.permissionsFooter(on: settings.inferenceSettings.appUse),
                ].joined(separator: "\n\n"))
                if deniedCount > 0 {
                    Text(T("%lld not allowed", table: "Settings", deniedCount))
                        .font(Typo.caption.weight(.medium))
                        .foregroundStyle(Theme.ink2)
                        .padding(.horizontal, Space.m)
                        .padding(.vertical, Space.xxs)
                        .background(Theme.fill2, in: Capsule())
                        .fixedSize()
                }
            }
            if settings.isRestrictedOnline {
                SettingsNote(T("These permissions apply to Pippa. %@ can’t read your apps directly.", table: "Settings",
                               OnlineServiceNames.activeLabel(for: settings.inferenceSettings)))
                Button(T("Check Mac access in AI settings…", table: "Settings")) { SettingsWindow.shared.show(.ai) }
                    .pippa(.quiet).font(Typo.footnote)
            } else {
                SettingsNote(T("Pippa never asks for Full Disk Access. You decide per app.", table: "Settings"))
            }
        }
    }
}

/// One permission: what it is for, its state, one button. The states and the buttons keep a column of their own, as wide
/// as the longest of them in this language, so all rows line up.
private struct PermissionRow: View {
    enum Standing: Hashable {
        case checking, allowed, notYet, denied, closed, perFolder, unavailable

        init(_ access: IntegrationAccess?) {
            self = switch access {
            case nil: .checking
            case .granted?: .allowed
            case .notDetermined?: .notYet
            case .denied?: .denied
            case .unavailable?: .closed
            }
        }

        init(_ focus: FocusAuthorizationState) {
            self = switch focus {
            case .authorized: .allowed
            case .notDetermined: .notYet
            case .denied, .restricted: .denied
            case .unavailable: .unavailable
            }
        }

        /// A sign and the words for it: the colour is never the only signal.
        func words(_ app: String) -> String {
            switch self {
            case .checking: T("Checking…", table: "Settings")
            case .allowed: T("Allowed", table: "Settings")
            case .notYet: T("Not allowed yet", table: "Settings")
            case .denied: T("Not allowed", table: "Settings")
            case .closed: T("Open %@", table: "Settings", app)
            case .perFolder: T("Per folder", table: "Settings")
            case .unavailable: T("Unavailable", table: "Settings")
            }
        }

        var sign: (symbol: String, color: Color)? {
            switch self {
            case .checking: nil
            case .allowed: ("checkmark.circle.fill", Theme.ok)
            case .notYet: ("circle.dashed", Theme.ink3)
            case .denied: ("xmark.circle.fill", Theme.bad)
            case .closed: ("minus.circle", Theme.ink3)
            case .perFolder: ("ellipsis.circle", Theme.ink3)
            case .unavailable: ("minus.circle", Theme.ink3)
            }
        }
    }

    var symbol: String
    var name: String
    var detail: String
    var info: String?
    var state: Standing
    var isRequesting: Bool
    /// The click only opens System Settings, where the person switches it on.
    var asksInSystemSettings = false
    var onAllow: () -> Void
    var onManage: () -> Void
    @Environment(\.settingsAreNarrow) private var isNarrow

    var body: some View {
        HStack(spacing: Space.l) {
            if isNarrow {
                // No room for a column of its own: the state stands below what it is about.
                VStack(alignment: .leading, spacing: Space.xs) {
                    SettingsLabel(symbol: symbol, title: name, detail: detail, info: info)
                    spokenState.padding(.leading, 28 + Space.l)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                action.fixedSize()
            } else {
                columns
            }
        }
        .settingsBlock()
    }

    @ViewBuilder private var columns: some View {
        SettingsLabel(symbol: symbol, title: name, detail: detail, info: info)
            .frame(maxWidth: .infinity, alignment: .leading)
        ZStack(alignment: .leading) {
            reserve { ForEach([Standing.allowed, .notYet, .denied], id: \.self) { stateLabel($0) } }
            spokenState
        }
        .fixedSize()
        ZStack(alignment: .trailing) {
            reserve {
                Button(T("Allow", table: "App")) {}.pippa(.secondary)
                Button(T("Open & Allow", table: "Settings")) {}.pippa(.secondary)
            }
            action
        }
        .fixedSize()
    }

    private var spokenState: some View {
        stateLabel(state)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(name): \(state.words(name))")
    }

    /// Takes its room and is neither seen nor read.
    private func reserve<V: View>(@ViewBuilder _ view: () -> V) -> some View {
        ZStack { view() }.frame(height: 0).hidden().accessibilityHidden(true).allowsHitTesting(false)
    }

    private func stateLabel(_ state: Standing) -> some View {
        HStack(spacing: Space.xs) {
            if let sign = state.sign { Image(systemName: sign.symbol).foregroundStyle(sign.color) }
            else { ProgressView().controlSize(.mini) }
            Text(state.words(name)).foregroundStyle(Theme.ink2)
        }
        .font(Typo.footnote)
        .fixedSize()
    }

    @ViewBuilder private var action: some View {
        if isRequesting {
            ProgressView().controlSize(.small)
        } else {
            switch state {
            case .checking, .unavailable: EmptyView()
            case .notYet: button(asksInSystemSettings ? T("Allow…", table: "Settings") : T("Allow", table: "App"), .secondary, onAllow)
            case .closed: button(T("Open & Allow", table: "Settings"), .secondary, onAllow)
            // The whole sentence would push the column apart; the tooltip and VoiceOver say where the click leads.
            case .denied: button(T("Fix…", table: "Settings"), .secondary, says: T("Fix in System Settings…", table: "Settings"), onManage)
            case .allowed, .perFolder: button(T("Manage…", table: "Settings"), .quiet, says: T("Open System Settings…", table: "App"), onManage)
            }
        }
    }

    private func button(_ title: String, _ kind: ButtonKind, says: String? = nil, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .pippa(kind)
            .help(says ?? title)
            .accessibilityLabel("\(name), \(says ?? title)")
    }
}
