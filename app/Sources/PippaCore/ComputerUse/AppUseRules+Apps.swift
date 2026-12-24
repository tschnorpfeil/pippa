import Foundation

// Apps Pippa never uses: by identifier, and for apps no list knows, by what their own bundle says they are.

extension AppUseRules {
    public enum Block: Sendable, Equatable, CaseIterable {
        case pippa, commands, settings, passwords, automation, remote, store, finder, browser, unknown

        /// One sentence for the person.
        public func tell(_ app: String) -> String {
            switch self {
            case .pippa: L("Pippa never uses her own windows.", table: "Computer")
            case .commands: L("Pippa never uses %@, because commands run there.", table: "Computer", app)
            case .settings: L("Pippa never changes system settings or installs anything. Please do that yourself.", table: "Computer")
            case .passwords: L("Pippa never uses %@, because it keeps passwords.", table: "Computer", app)
            case .automation: L("Pippa never uses %@, because it can control the whole Mac.", table: "Computer", app)
            case .remote: L("Pippa never uses %@, because it shows another computer or phone, and she can’t tell what she would press there.", table: "Computer", app)
            case .store: L("Pippa never uses %@, because things are bought and installed there.", table: "Computer", app)
            case .finder: L("Pippa doesn’t use the Finder. She works with files directly, so she can undo it.", table: "Computer")
            case .browser: L("Pippa doesn’t use %@. She opens web pages in her own browser.", table: "Computer", app)
            case .unknown: L("Pippa can’t tell which app %@ is, so she doesn’t use it.", table: "Computer", app)
            }
        }

        /// What the AI does instead.
        var next: String {
            switch self {
            case .finder: "Nothing was read or done. Use search_files, list_folder or move_files for files."
            case .browser: "Nothing was read or done. Use browse for web pages."
            default: "Nothing was read or done. Repeat the sentence in tell. Do not try another app or tool for it."
            }
        }
    }

    /// Lower case. An entry that ends in a dot stands for everything below it.
    static let blocked: [(Block, [String])] = [
        (.pippa, [Pippa.bundleID.lowercased(), Pippa.bundleID.lowercased() + "."]),
        // Terminals, and code editors, which have one built in.
        (.commands, ["com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.", "net.kovidgoyal.kitty", "org.alacritty",
                     "io.alacritty", "com.github.wez.wezterm", "co.zeit.hyper", "org.tabby", "com.raphaelamorim.rio", "com.termius.", "com.termius-dmg.",
                     "com.vandyke.", "com.panic.prompt.", "com.panic.nova", "com.microsoft.vscode", "com.microsoft.vscodeinsiders", "com.vscodium",
                     "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf", "dev.zed.", "com.jetbrains.", "com.google.android.studio",
                     "com.apple.dt.", "org.gnu.emacs", "org.vim.macvim", "com.qvacua.vimr"]),
        // The Mac itself: settings, disks, processes, installing, moving in, cleaning up.
        (.settings, ["com.apple.systempreferences", "com.apple.systemsettings", "com.apple.installer", "com.apple.diskutility", "com.apple.migrateassistant",
                     "com.apple.bootcampassistant", "com.apple.directoryutility", "com.apple.activitymonitor", "com.apple.airport.", "com.apple.audio.",
                     "com.apple.wifi.", "com.apple.backup.", "com.apple.systemprofiler", "com.apple.console", "com.macpaw.", "net.freemacsoft.appcleaner",
                     "com.titanium.", "at.obdev.", "com.objective-see.", "com.bombich.", "com.blacey.superduper", "com.daisydiskapp.", "com.nektony.",
                     "com.alienator88.", "com.corecode.", "com.davidbures.cork"]),
        (.passwords, ["com.apple.keychainaccess", "com.apple.passwords", "com.1password.", "com.agilebits.", "com.bitwarden.", "org.keepassxc.",
                      "org.keepassx.", "com.hicknhacksoftware.", "com.keepassium.", "com.lastpass.", "com.dashlane.", "in.sinew.", "com.nordpass.",
                      "com.nordsec.nordpass", "me.proton.pass.", "com.markmcguill.strongbox", "com.markmcguill.strongbox.", "com.callpod.", "com.siber.",
                      "com.keepersecurity.", "com.authy.", "com.2fas.", "com.yubico.", "com.outercorner.secrets", "com.outercorner.secrets.", "com.selznick.",
                      "com.mseven.", "com.splashdata.", "org.padloc.", "app.elpass.", "io.enteauth.", "io.ente.auth", "com.zoho.vault"]),
        (.automation, ["com.apple.scripteditor2", "com.apple.scripteditor", "com.apple.automator", "com.apple.shortcuts", "com.apple.siri.", "com.apple.campo", "com.apple.apps.launcher", "com.stairways.keyboardmaestro.",
                       "org.hammerspoon.hammerspoon", "com.hegenberg.bettertouchtool", "com.runningwithcrayons.", "com.raycast.", "com.latenightsw."]),
        // Another computer or phone in a window: screen sharing, remote desktops, virtual machines, emulators.
        (.remote, ["com.apple.screensharing", "com.apple.screencontinuity", "com.apple.remotedesktop", "com.teamviewer.", "com.philandro.", "com.microsoft.rdc",
                   "com.microsoft.rdc.", "com.realvnc.", "com.tigervnc.", "com.nomachine.", "com.edovia.", "com.p5sys.", "com.carriez.", "com.rustdesk.",
                   "com.splashtop.", "com.citrix.", "com.logmein.", "tv.parsec.", "com.moonlight-stream.", "com.nulana.", "com.devolutions.", "com.lemonmojo.",
                   "com.parallels.", "com.vmware.", "com.utmapp.", "org.virtualbox.", "com.codeweavers.", "codes.rambo.virtualbuddy", "com.isaacmarovitz.",
                   "com.bluestacks.", "com.docker.", "dev.kdrag0n.", "com.genymotion.", "com.genymobile."]),
        (.store, ["com.apple.appstore", "com.apple.games", "com.setapp.", "com.valvesoftware.", "com.epicgames.", "com.gog.", "net.battle.", "com.ubisoft.", "com.ea.", "io.itch.",
                  "dev.aerolite.applite"]),
        (.finder, ["com.apple.finder"]),
        (.browser, ["com.apple.safari", "com.apple.safaritechnologypreview", "com.apple.safari.", "com.google.chrome", "com.google.chrome.", "org.mozilla.",
                    "com.microsoft.edgemac", "com.microsoft.edgemac.", "com.brave.browser", "com.brave.browser.", "company.thebrowser.", "com.operasoftware.",
                    "com.vivaldi.", "org.chromium.", "com.duckduckgo.", "app.zen-browser.", "com.kagi.", "org.torproject.", "ai.perplexity.", "com.openai.atlas"]),
    ]

    /// Why Pippa never uses this app; `nil`: she may ask for it. The list first, then what the bundle says it is.
    public static func block(_ app: AppUseApp) -> Block? {
        if app.pid == getpid() { return .pippa }
        let id = app.bundleID.lowercased()
        guard !id.isEmpty else { return .unknown }
        for (block, entries) in blocked where entries.contains(where: { $0.hasSuffix(".") ? id.hasPrefix($0) : id == $0 }) { return block }
        return app.declares
    }

    /// Signs in a bundle. A maker writes them for macOS, not for Pippa: an app that opens web addresses, remote desktops or
    /// password files has to say so there to work at all.
    public struct Bundle: @unchecked Sendable {
        /// Where the app lies.
        public var path: String
        public var info: [String: Any]
        /// `NSExtensionPointIdentifier` of the extensions inside it.
        public var extensions: Set<String>
        /// Names of the entitlements it is signed with.
        public var entitlements: Set<String>
        public init(path: String = "", info: [String: Any] = [:], extensions: Set<String> = [], entitlements: Set<String> = []) {
            self.path = path; self.info = info; self.extensions = extensions; self.entitlements = entitlements
        }
    }

    public static func declared(_ bundle: Bundle) -> Block? {
        let schemes = Set((bundle.info["CFBundleURLTypes"] as? [[String: Any]] ?? []).flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }.map { $0.lowercased() })
        let documents = bundle.info["CFBundleDocumentTypes"] as? [[String: Any]] ?? []
        let files = Set(documents.flatMap { $0["CFBundleTypeExtensions"] as? [String] ?? [] }.map { $0.lowercased() })
        let shell = documents.contains { ($0["CFBundleTypeRole"] as? String)?.lowercased() == "shell" }
        // It fills in passwords in other apps, takes login codes, or opens password files.
        if bundle.extensions.contains(where: { $0.hasPrefix("com.apple.authentication-services-credential-provider") })
            || !schemes.isDisjoint(with: ["otpauth", "otpauth-migration"]) || !files.isDisjoint(with: ["kdbx", "kdb", "1pux", "opvault", "agilekeychain"]) { return .passwords }
        if !schemes.isDisjoint(with: ["vnc", "rdp", "ms-rd", "anydesk", "teamviewer10", "nx"]) || !files.isDisjoint(with: ["vncloc", "rdp", "rdpw", "pvm", "vmwarevm", "vmx", "utm", "vbox", "ova"])
            || !bundle.entitlements.isDisjoint(with: ["com.apple.security.virtualization", "com.apple.security.hypervisor", "com.apple.vm.hypervisor", "com.apple.vm.networking"]) { return .remote }
        if shell || !schemes.isDisjoint(with: ["ssh", "telnet"]) || bundle.info["LSApplicationCategoryType"] as? String == "public.app-category.developer-tools" { return .commands }
        // Apple's own tools for the Mac itself.
        if ["/System/Applications/Utilities/", "/System/Library/CoreServices/"].contains(where: bundle.path.hasPrefix) { return .settings }
        return schemes.isDisjoint(with: ["http", "https"]) ? nil : .browser
    }
}
