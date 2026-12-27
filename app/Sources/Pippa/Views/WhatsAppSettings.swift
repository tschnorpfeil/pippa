import AppKit
import PippaCore
import SwiftUI

/// "WhatsApp" in Settings → Permissions: off until the person chooses WhatsApp's folder themselves. That click is what lets
/// macOS open it to Pippa; there is no wider permission behind it.
struct WhatsAppSettings: View {
    @ObservedObject private var settings = SettingsModel.shared
    private let failureState = State<String?>(initialValue: nil)

    var body: some View {
        let on = settings.inferenceSettings.whatsAppFolder != nil
        SettingsSection(title: T("Messages", table: "Settings"),
                        footer: failureState.wrappedValue ?? T("Only the AI on this Mac can search your chats, never an online AI.", table: "Settings")) {
            SettingsRow(title: "WhatsApp",
                        detail: T("Finds messages in your chats when you ask. Never sends anything.", table: "Settings"),
                        info: T("Reads what WhatsApp for Mac keeps on this Mac. After an update of WhatsApp, the search may stop working until Pippa is updated too.", table: "Settings")) {
                Toggle("WhatsApp", isOn: Binding(get: { on }, set: { $0 ? turnOn() : save(nil) })).labelsHidden().toggleStyle(.switch)
            }
            if on, settings.inferenceSettings.usesOnlineAI {
                SettingsDivider()
                Text(T("%@ answers you now. To search WhatsApp, switch to the AI on this Mac.", table: "Settings", OnlineServiceNames.activeLabel(for: settings.inferenceSettings)))
                    .font(Typo.footnote).foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                    .settingsBlock()
            }
        }
    }

    private func turnOn() {
        failureState.wrappedValue = nil
        guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: "net.whatsapp.WhatsApp") != nil else {
            failureState.wrappedValue = T("Install WhatsApp for Mac first and link it with your phone.", table: "Settings")
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.directoryURL = WhatsAppChats.usualFolder()
        panel.message = T("This folder holds your WhatsApp chats. Click Allow so Pippa can read them.", table: "Settings")
        panel.prompt = T("Allow", table: "Settings")
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        do {
            // Only this one place is closed to the shell and the file tools (`ProtectedPaths`).
            guard folder.resolvingSymlinksInPath().path == WhatsAppChats.usualFolder().resolvingSymlinksInPath().path else { throw WhatsAppChats.Problem.noAccess }
            let bookmark = try folder.bookmarkData()
            try WhatsAppChats(bookmark: bookmark).check()
            save(bookmark)
        } catch {
            failureState.wrappedValue = switch error as? WhatsAppChats.Problem {
            case .changed: T("WhatsApp now stores its chats in a way this version of Pippa can’t read.", table: "Settings")
            case .busy: T("WhatsApp is busy just now. Please try again.", table: "Settings")
            case .noAccess, nil: T("Pippa found no chats there. Try again and click Allow without opening another folder.", table: "Settings")
            }
        }
    }

    private func save(_ folder: Data?) {
        do { try settings.saveWhatsApp(folder: folder); failureState.wrappedValue = nil } catch { failureState.wrappedValue = error.localizedDescription }
    }
}
