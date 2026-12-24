import AppKit
import PippaCore
import SwiftUI

/// Also run by `Pippa --check-approvals`: what the settings pages claim and offer, read from the real pages off screen.
/// Made-up accounts and permissions; nothing is asked of macOS and nothing of the person's is read.
@MainActor
enum SettingsPageChecks {
    static func run() async -> Int32 {
        var failures: Int32 = 0
        func check(_ ok: Bool, _ name: String) {
            print("\(ok ? "PASS" : "FAIL") settings: \(name)")
            if !ok { failures += 1 }
        }
        Snapshots.reset()
        await ai(check)
        await access(check)
        await general(check)
        await vault(check)
        Snapshots.reset()
        return failures == 0 ? 0 : 1
    }

    /// The page in a window off screen, once `label` is on it.
    private static func page<V: View>(_ view: V, until label: String, _ read: @MainActor ([TodayPageChecks.Element], NSWindow) async -> Void) async {
        let window = TodayPageChecks.window(view, NSSize(width: SettingsWindow.width, height: 1400))
        _ = await TodayPageChecks.holds { TodayPageChecks.elements(in: window).contains { $0.label == label } }
        await read(TodayPageChecks.elements(in: window), window)
        window.orderOut(nil); window.contentView = nil
    }

    private static func ai(_ check: (Bool, String) -> Void) async {
        let settings = SettingsModel.shared, setup = SetupModel.shared
        func labels() async -> [String] {
            var labels: [String] = []
            await page(AISettings(settings: settings, setup: setup), until: T("Changes apply from your next question.", table: "Settings")) { found, _ in labels = found.map(\.label) }
            return labels
        }
        let claims = T("The AI runs on this Mac. Your questions, files, and notes go to no online AI unless you send them there yourself.", table: "Settings")
        setup.showForSnapshot(.askDownload(bytes: 5_400_000_000))
        let before = await labels()
        setup.showForSnapshot(.downloading(progress: 0.4, remaining: 300))
        let during = await labels()
        setup.showForSnapshot(.ready(adoptedFrom: nil))
        let after = await labels()
        check(!(before + during).contains { $0.contains(claims) } && after.contains { $0.contains(claims) }, "the page says that the AI runs on this Mac only once it does")
        check(after.contains(T("Nothing saved yet", table: "Settings")), "without a saved fact the page counts none")

        let model = PiModelSelection(providerID: "anthropic", modelID: "m", providerName: "Anthropic", modelName: "M")
        settings.showForSnapshot(InferenceSettings(piModel: model), destination: ShareDestination(model, recipient: "account"))
        let online = await labels(), search = T("Web search", table: "Settings")
        check(online.contains("\(search), \(T("With the AI on this Mac", table: "Settings"))") && online.contains("\(search), \(T("With %@", table: "Settings", "Claude"))"),
              "the two switches of the web search name the AI each is for")
        settings.showForSnapshot(InferenceSettings())
    }

    /// A no is the person's choice: the page counts it and stays as calm as before.
    private static func access(_ check: (Bool, String) -> Void) async {
        func look(_ photos: IntegrationAccess) async -> (labels: [String], banner: NSColor?) {
            var seen: (labels: [String], banner: NSColor?) = ([], nil)
            await page(PermissionSettings(status: PermissionStatus(sample: [.calendar: .granted, .photos: photos])), until: MacPermission.photos.name) { found, window in
                guard let view = window.contentView, let picture = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                view.cacheDisplay(in: view.bounds, to: picture)
                // In the banner, right of its words.
                let scale = CGFloat(picture.pixelsWide) / view.bounds.width
                let line = found.first { $0.label == T("%lld of %lld Mac apps connected", table: "Settings", 1, MacPermission.checkableMacApps.count) }?.frame ?? .zero
                seen = (found.map(\.label), picture.colorAt(x: Int((view.bounds.width - 40) * scale), y: Int((view.bounds.height - line.midY) * scale)))
            }
            return seen
        }
        let open = await look(.notDetermined), denied = await look(.denied)
        check(denied.labels.contains(T("%lld not allowed", table: "Settings", 1)) && !open.labels.contains(T("%lld not allowed", table: "Settings", 1)), "a no is counted")
        check(denied.banner != nil && denied.banner == open.banner, "and turns nothing orange")
    }

    private static func general(_ check: (Bool, String) -> Void) async {
        let today = TodayModel.shared, saved = today.settings.showsDay, name = T("Next event in Pippa Island", table: "Settings")
        func isOffered(_ showsDay: Bool) async -> Bool? {
            today.setShowsDay(showsDay)
            var enabled: Bool?
            await page(GeneralSettings(), until: name) { found, _ in
                // The row's words have the same name; only the switch can be pressed.
                enabled = found.filter { $0.label == name && $0.isSwitch }.map(\.isEnabled).first
            }
            return enabled
        }
        let without = await isOffered(false), with = await isOffered(true)
        check(without == false && with == true, "the next event can be switched on only while the day is shown: \(String(describing: without)) \(String(describing: with))")
        if let saved { today.setShowsDay(saved) } else { today.setShowsDay(false) }
    }

    /// Asks first: a saved password can't be brought back.
    private static func vault(_ check: (Bool, String) -> Void) async {
        let passwords = SavedPasswords.shared, entry = DocumentPasswords.Saved(id: UUID(), fileName: "Payslip.pdf")
        passwords.showForSnapshot([entry])
        let name = T("Remove the password for %@", table: "Settings", entry.fileName)
        await page(VaultSettings(page: VaultPage(vault: Vault(store: MemoryVaultStore(), unlock: NothingToUnlock()))), until: name) { found, _ in
            found.filter { $0.label == name }.forEach { $0.press() }
            check(passwords.removing == entry && passwords.entries == [entry], "removing a PDF password asks first")
            passwords.removing = nil
            try? await Task.sleep(for: .milliseconds(100))
        }
        passwords.showForSnapshot([])
    }
}
