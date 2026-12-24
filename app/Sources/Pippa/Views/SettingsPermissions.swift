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

    var why: String {
        switch self {
        case .mail:
            T("Reads emails you ask about and saves drafts. Never sends without asking.", table: "Settings")
        case .calendar:
            T("Checks your schedule and adds or updates events when you ask.", table: "Settings")
        case .reminders:
            T("Checks your lists and adds or updates reminders when you ask.", table: "Settings")
        case .notes:
            T("Searches and reads unlocked notes you ask about. Never reads locked notes.", table: "Settings")
        case .contacts:
            T("Looks up names, email addresses, and phone numbers when you ask.", table: "Settings")
        case .photos:
            T("Finds photos you ask for and lets you attach them in chat.", table: "Settings")
        case .files:
            T("Reads or organizes folders you choose. macOS asks the first time for each folder.", table: "Settings")
        case .microphone:
            T("Lets you dictate questions directly on this Mac.", table: "Settings")
        case .accessibility:
            T("Reads text in the open app when you ask. Changes selected text only when you press Replace. Never reads passwords.", table: "Settings")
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

/// Permissions: top health banner, two grouped cards with plain explanations and 1-click Allow / Fix buttons.
/// Saved PDF passwords by file name, as the Keychain lists them; the passwords themselves are never read here.
@MainActor
final class SavedPasswords: ObservableObject {
    static let shared = SavedPasswords()
    @Published private(set) var entries: [DocumentPasswords.Saved] = []
    @Published private(set) var problem: String?

    func refresh() { Task { entries = await DocumentPasswords.shared.saved(); problem = nil } }

    func remove(_ id: UUID) {
        Task {
            do { try await DocumentPasswords.shared.remove(id); refresh() }
            catch { problem = T("The password couldn’t be removed. Please try again.", table: "Settings") }
        }
    }

    func showForSnapshot(_ entries: [DocumentPasswords.Saved]) { self.entries = entries }
}

struct PermissionSettings: View {
    @ObservedObject private var passwords = SavedPasswords.shared
    @ObservedObject var status: PermissionStatus
    @ObservedObject private var settings = SettingsModel.shared
    @ObservedObject private var proactivity = ProactivityCoordinator.shared

    private var showsFocusRow: Bool {
        proactivity.settings.enabled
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
        SettingsScroll {
            healthBanner

            SettingsSection(title: T("Your Mac apps & files", table: "Settings")) {
                ForEach(Array(MacPermission.macAppsAndFiles.enumerated()), id: \.element) { index, permission in
                    if index > 0 { SettingsDivider() }
                    PermissionRow(permission: permission,
                                  access: effectiveAccess(for: permission),
                                  isRequesting: status.requesting.contains(permission),
                                  onAllow: { status.request(permission) })
                }
            }

            SettingsSection(title: T("Voice & screen", table: "Settings"),
                            footer: AppUseWords.permissionsFooter(on: settings.inferenceSettings.appUse)) {
                ForEach(Array(MacPermission.voiceAndScreen.enumerated()), id: \.element) { index, permission in
                    if index > 0 { SettingsDivider() }
                    PermissionRow(permission: permission,
                                  access: effectiveAccess(for: permission),
                                  isRequesting: status.requesting.contains(permission),
                                  appUse: settings.inferenceSettings.appUse,
                                  onAllow: { status.request(permission) })
                }
                if showsFocusRow {
                    SettingsDivider()
                    FocusPermissionRow(authorization: proactivity.focusAuthorization) {
                        Task {
                            _ = await SystemFocusStatusReader.requestAuthorizationIfNeeded()
                            proactivity.refreshFocusAuthorization()
                        }
                    }
                }
            }

            SelectionAppsSettings()
            AppUseSettings(access: effectiveAccess(for: .accessibility), isRequesting: status.requesting.contains(.accessibility)) { status.request(.accessibility) }

            if !passwords.entries.isEmpty {
                SettingsSection(title: T("Saved PDF passwords", table: "Settings"),
                                footer: passwords.problem ?? T("In your macOS Keychain. Pippa tries them on locked PDFs; the AI never sees them.", table: "Settings")) {
                    ForEach(Array(passwords.entries.enumerated()), id: \.element.id) { index, entry in
                        if index > 0 { SettingsDivider() }
                        HStack(spacing: Space.l) {
                            Image(systemName: "lock.doc").foregroundStyle(Theme.ink2).accessibilityHidden(true)
                            Text(entry.fileName).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: Space.m)
                            Button(T("Remove", table: "Settings")) { passwords.remove(entry.id) }
                                .accessibilityLabel(T("Remove the password for %@", table: "Settings", entry.fileName))
                        }
                        .padding(.vertical, Space.ml)
                    }
                }
            }
        }
        .onAppear {
            status.refresh()
            if status.isLive { passwords.refresh() }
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

    private var healthBanner: some View {
        let hasAttention = deniedCount > 0
        let allConnected = connectedAppCount == MacPermission.checkableMacApps.count
        let tint: Color = hasAttention ? Theme.needTint : (allConnected ? Theme.okTint : Theme.chatCard)
        let border: Color = hasAttention ? Theme.need.opacity(0.28) : (allConnected ? Theme.ok.opacity(0.22) : Theme.hairline)
        let iconColor: Color = hasAttention ? Theme.need : Theme.ok
        let iconSymbol = hasAttention ? "exclamationmark.shield.fill" : (allConnected ? "checkmark.shield.fill" : "lock.shield.fill")

        return HStack(spacing: Space.l) {
            Image(systemName: iconSymbol)
                .font(Typo.body.weight(.semibold))
                .foregroundStyle(iconColor)
                .frame(width: 30, height: 30)
                .background(iconColor.opacity(0.14), in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: Space.xxs) {
                HStack(spacing: Space.m) {
                    Text(T("%lld of %lld Mac apps connected", table: "Settings",
                           connectedAppCount, MacPermission.checkableMacApps.count))
                        .font(Typo.callout.weight(.semibold))
                        .foregroundStyle(Theme.ink)
                        .monospacedDigit()
                    if hasAttention {
                        Text(deniedCount == 1
                             ? T("1 needs attention", table: "Settings")
                             : T("%lld need attention", table: "Settings", deniedCount))
                            .font(Typo.caption.weight(.medium))
                            .foregroundStyle(Theme.need)
                            .padding(.horizontal, Space.m)
                            .padding(.vertical, Space.xxs)
                            .background(Theme.need.opacity(0.16), in: Capsule())
                            .fixedSize()
                    }
                }
                if settings.isRestrictedOnline {
                    Text(T("These permissions apply to Pippa. %@ can’t read your apps directly.", table: "Settings",
                           OnlineServiceNames.activeLabel(for: settings.inferenceSettings)))
                        .font(Typo.footnote).foregroundStyle(Theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(T("Check Mac access in AI settings…", table: "Settings")) { SettingsWindow.shared.show(.ai) }
                        .buttonStyle(.link).font(Typo.footnote)
                } else {
                    Text(T("Pippa never asks for Full Disk Access. You decide per app.", table: "Settings"))
                        .font(Typo.footnote).foregroundStyle(Theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .layoutPriority(1)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, Space.xl)
        .padding(.vertical, Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .strokeBorder(border, lineWidth: 1)
        }
    }
}

private struct PermissionRow: View {
    var permission: MacPermission
    var access: IntegrationAccess?
    var isRequesting: Bool
    /// "Let Pippa use other apps": then Accessibility is for more than reading.
    var appUse = false
    var onAllow: () -> Void

    var body: some View {
        HStack(spacing: Space.l) {
            HStack(alignment: .top, spacing: Space.l) {
                Image(systemName: permission.symbol)
                    .font(Typo.callout.weight(.medium))
                    .foregroundStyle(Theme.ink2)
                    .frame(width: 28, height: 28)
                    .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(permission.name)
                        .font(Typo.callout)
                        .foregroundStyle(Theme.ink)
                    Text(permission == .accessibility ? AppUseWords.accessibilityWhy(on: appUse) : permission.why)
                        .font(Typo.footnote)
                        .foregroundStyle(Theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                    state.font(Typo.footnote)
                        .padding(.top, 1)
                }
            }
            .accessibilityElement(children: .combine)
            .layoutPriority(1)

            Spacer(minLength: Space.m)

            actionControl.fixedSize()
        }
        .settingsBlock()
    }

    @ViewBuilder private var actionControl: some View {
        if isRequesting {
            ProgressView().controlSize(.small)
        } else if permission == .files {
            Button(T("Open Settings…", table: "Settings")) {
                NSWorkspace.shared.open(permission.settingsURL)
            }
            .pippa(.secondary)
        } else {
            switch access {
            case nil:
                EmptyView()
            case .notDetermined?:
                Button(permission == .accessibility ? T("Allow…", table: "Settings") : T("Allow", table: "App")) {
                    onAllow()
                }
                .pippa(.secondary)
            case .unavailable?:
                Button(T("Open & Allow", table: "Settings")) {
                    onAllow()
                }
                .pippa(.secondary)
            case .denied?:
                Button(T("Fix in System Settings…", table: "Settings")) {
                    NSWorkspace.shared.open(permission.settingsURL)
                }
                .pippa(.secondary)
            case .granted?:
                Button(T("Manage…", table: "Settings")) {
                    NSWorkspace.shared.open(permission.settingsURL)
                }
                .pippa(.quiet)
            }
        }
    }

    @ViewBuilder private var state: some View {
        if permission == .files {
            sign("info.circle", Theme.ink3, T("Managed per folder by macOS", table: "Settings"))
        } else {
            switch access {
            case nil:
                HStack(spacing: Space.xs) {
                    ProgressView().controlSize(.mini)
                    Text(T("Checking…", table: "Settings")).foregroundStyle(Theme.ink2)
                }
            case .granted?:
                sign("checkmark.circle.fill", Theme.ok, T("Allowed", table: "Settings"))
            case .notDetermined?:
                sign("circle.dashed", Theme.ink3, T("Not connected yet", table: "Settings"))
            case .denied?:
                sign("xmark.circle.fill", Theme.bad, T("Not allowed", table: "Settings"))
            case .unavailable?:
                sign("minus.circle", Theme.ink3, T("Open %@ to connect", table: "Settings", permission.name))
            }
        }
    }

    /// A sign and the words for it: the color is never the only signal.
    private func sign(_ symbol: String, _ color: Color, _ text: String) -> some View {
        HStack(spacing: Space.xs) {
            Image(systemName: symbol).foregroundStyle(color).accessibilityHidden(true)
            Text(text).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct FocusPermissionRow: View {
    var authorization: FocusAuthorizationState
    var onAllow: () -> Void

    var body: some View {
        HStack(spacing: Space.l) {
            HStack(alignment: .top, spacing: Space.l) {
                Image(systemName: "moon.fill")
                    .font(Typo.callout.weight(.medium))
                    .foregroundStyle(Theme.ink2)
                    .frame(width: 28, height: 28)
                    .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(T("Focus status", table: "Settings"))
                        .font(Typo.callout)
                        .foregroundStyle(Theme.ink)
                    Text(T("Pauses calm notices while a macOS Focus is active.", table: "Settings"))
                        .font(Typo.footnote)
                        .foregroundStyle(Theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                    statusLine.font(Typo.footnote)
                        .padding(.top, 1)
                }
            }
            .accessibilityElement(children: .combine)
            .layoutPriority(1)

            Spacer(minLength: Space.m)

            actionControl.fixedSize()
        }
        .settingsBlock()
    }

    @ViewBuilder private var statusLine: some View {
        switch authorization {
        case .authorized:
            sign("checkmark.circle.fill", Theme.ok, T("Allowed", table: "Settings"))
        case .notDetermined:
            sign("circle.dashed", Theme.ink3, T("Not connected yet", table: "Settings"))
        case .denied, .restricted:
            sign("xmark.circle.fill", Theme.bad, T("Not allowed", table: "Settings"))
        case .unavailable:
            sign("minus.circle", Theme.ink3, T("Unavailable", table: "Settings"))
        }
    }

    @ViewBuilder private var actionControl: some View {
        switch authorization {
        case .authorized:
            Button(T("Manage…", table: "Settings")) { NSWorkspace.shared.open(focusSettingsURL) }.pippa(.quiet)
        case .notDetermined:
            Button(T("Allow", table: "App"), action: onAllow).pippa(.secondary)
        case .denied, .restricted:
            Button(T("Fix in System Settings…", table: "Settings")) { NSWorkspace.shared.open(focusSettingsURL) }.pippa(.secondary)
        case .unavailable:
            EmptyView()
        }
    }

    private func sign(_ symbol: String, _ color: Color, _ text: String) -> some View {
        HStack(spacing: Space.xs) {
            Image(systemName: symbol).foregroundStyle(color).accessibilityHidden(true)
            Text(text).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
        }
    }
}
