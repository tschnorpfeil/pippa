import Foundation

/// Where Pippa reads selected text when the person calls her: at once in the apps people read and write in, never where
/// passwords, commands or other computers are, and anywhere else only after the person said so for that app. Single fields
/// are told by what they are. All of it is decided before any text is asked for.
public enum SelectionRules {
    public enum Standing: Sendable, Equatable {
        case reads
        /// Pippa doesn't know the app: the person decides, once.
        case asks
        /// The person said no.
        case declined
        case never(Block)
    }

    /// Never comes first: neither a list nor a yes opens a password manager. `answer`: what the person said about this app.
    public static func standing(bundleID: String, declares: () -> Block? = { nil }, answer: Bool? = nil) -> Standing {
        let id = bundleID.lowercased()
        if let block = block(bundleID: id) { return .never(block) }
        if known.contains(where: { $0.apps.contains(id) }) { return .reads }
        if let block = declares() { return .never(block) }
        return answer.map { $0 ? .reads : .declined } ?? .asks
    }

    /// Apps for reading and writing text, and which of the person's sources their text is. `nil`: it could be from anywhere.
    /// Lower case. An app missing here asks once.
    static let known: [(source: SharingSource?, apps: Set<String>)] = [
        (.mail, ["com.apple.mail", "com.microsoft.outlook", "org.mozilla.thunderbird", "com.readdle.smartemail-mac", "com.readdle.sparkdesktop",
                 "it.bloop.airmail2", "com.mimestream.mimestream", "com.freron.mailmate"]),
        (.documents, ["com.apple.textedit", "com.apple.notes", "com.apple.stickies", "com.apple.preview", "com.apple.journal", "com.apple.freeform", "com.apple.ibooksx",
                      "com.apple.iwork.pages", "com.apple.iwork.numbers", "com.apple.iwork.keynote", "com.microsoft.word", "com.microsoft.excel",
                      "com.microsoft.powerpoint", "com.microsoft.onenote.mac", "org.libreoffice.script", "org.openoffice.script"]),
        (.calendar, ["com.apple.ical"]), (.reminders, ["com.apple.reminders"]), (.contacts, ["com.apple.addressbook"]),
        (nil, ["com.apple.mobilesms", "com.apple.dictionary", "com.apple.news", "com.apple.helpviewer", "net.whatsapp.whatsapp", "org.whispersystems.signal-desktop",
               "ru.keepcoder.telegram", "com.tinyspeck.slackmacgap", "com.microsoft.teams2", "com.microsoft.teams", "com.hnc.discord",
               "com.apple.safari", "com.apple.safaritechnologypreview", "com.google.chrome", "org.mozilla.firefox", "com.microsoft.edgemac", "com.brave.browser",
               "company.thebrowser.browser", "com.operasoftware.opera", "com.vivaldi.vivaldi", "com.duckduckgo.macos.browser", "org.chromium.chromium"]),
    ]

    /// Which of the person's sources text from this app counts as when an online AI may get it. `nil`: Pippa can't tell, so
    /// every source has to allow it.
    public static func source(bundleID: String) -> SharingSource? {
        known.first { $0.apps.contains(bundleID.lowercased()) }?.source
    }

    public enum Block: String, Sendable, Equatable, CaseIterable {
        /// Her own windows.
        case pippa
        /// Keeps passwords or sign-in codes.
        case passwords
        /// Commands or scripts are written or run there: a terminal, a script editor, a tool for developers.
        case commands
        /// Another computer, phone or virtual machine in a window.
        case remote
        /// An app without an identity.
        case unknown
    }

    /// Lower case. An entry that ends in a dot stands for everything below it. No list of apps is ever complete, so
    /// `declared` also asks an unknown app what it says it is, before the person is asked.
    static let blocked: [(Block, [String])] = [
        (.pippa, [Pippa.bundleID.lowercased(), Pippa.bundleID.lowercased() + "."]),
        (.passwords, ["com.apple.keychainaccess", "com.apple.passwords", "com.1password.", "com.agilebits.", "com.bitwarden.", "org.keepassxc.",
                      "org.keepassx.", "com.hicknhacksoftware.", "com.keepassium.", "com.lastpass.", "com.dashlane.", "in.sinew.", "com.nordpass.",
                      "com.nordsec.nordpass", "me.proton.pass.", "com.markmcguill.strongbox", "com.markmcguill.strongbox.", "com.callpod.",
                      "com.siber.", "com.keepersecurity.", "com.authy.", "com.2fas.", "com.yubico.", "com.outercorner.secrets",
                      "com.outercorner.secrets.", "com.selznick.", "com.mseven.", "com.splashdata.", "org.padloc.", "app.elpass.",
                      "io.enteauth.", "io.ente.auth", "com.zoho.vault"]),
        (.commands, ["com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.", "net.kovidgoyal.kitty", "org.alacritty",
                     "io.alacritty", "com.github.wez.wezterm", "co.zeit.hyper", "org.tabby", "com.raphaelamorim.rio", "com.termius.",
                     "com.termius-dmg.", "com.vandyke.", "com.panic.prompt.", "com.panic.nova", "com.microsoft.vscode",
                     "com.microsoft.vscodeinsiders", "com.vscodium", "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf", "dev.zed.",
                     "com.jetbrains.", "com.google.android.studio", "com.apple.dt.", "org.gnu.emacs", "org.vim.macvim", "com.qvacua.vimr",
                     "com.apple.scripteditor2", "com.apple.automator", "com.apple.shortcuts", "com.apple.console", "com.barebones.bbedit",
                     "com.sublimetext.", "com.sublimemerge", "com.macromates.textmate", "com.coteditor.coteditor", "com.panic.", "com.github.",
                     "com.latenightsw.", "com.stairways.keyboardmaestro.", "com.postmanlabs.mac", "com.docker.docker", "com.tinyapp.tableplus",
                     "com.fournova.tower3", "com.torusknot.sourcetreenotmas"]),
        (.remote, ["com.apple.screensharing", "com.apple.screencontinuity", "com.apple.remotedesktop", "com.teamviewer.", "com.philandro.",
                   "com.microsoft.rdc", "com.microsoft.rdc.", "com.realvnc.", "com.tigervnc.", "com.nomachine.", "com.edovia.", "com.p5sys.",
                   "com.carriez.", "com.rustdesk.", "com.splashtop.", "com.citrix.", "com.logmein.", "tv.parsec.", "com.moonlight-stream.",
                   "com.nulana.", "com.devolutions.", "com.lemonmojo.", "com.parallels.", "com.vmware.", "com.utmapp.", "org.virtualbox.",
                   "com.codeweavers.", "codes.rambo.virtualbuddy", "com.isaacmarovitz.", "com.bluestacks.", "com.genymotion.", "com.genymobile."]),
    ]

    private static func block(bundleID id: String) -> Block? {
        guard !id.isEmpty else { return .unknown }
        return blocked.first { $0.1.contains { $0.hasSuffix(".") ? id.hasPrefix($0) : id == $0 } }?.0
    }

    /// What an app says about itself in its own bundle. It has to, or macOS would not let it do its work.
    public struct Bundle: @unchecked Sendable {
        public var info: [String: Any]
        /// `NSExtensionPointIdentifier` of the extensions inside it.
        public var extensions: Set<String>
        /// Names of the entitlements it is signed with.
        public var entitlements: Set<String>
        public init(info: [String: Any] = [:], extensions: Set<String> = [], entitlements: Set<String> = []) {
            self.info = info; self.extensions = extensions; self.entitlements = entitlements
        }
    }

    public static func declared(_ bundle: Bundle) -> Block? {
        let schemes = Set((bundle.info["CFBundleURLTypes"] as? [[String: Any]] ?? [])
            .flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }.map { $0.lowercased() })
        let documents = bundle.info["CFBundleDocumentTypes"] as? [[String: Any]] ?? []
        let files = Set(documents.flatMap { $0["CFBundleTypeExtensions"] as? [String] ?? [] }.map { $0.lowercased() })
        let runsScripts = documents.contains { ($0["CFBundleTypeRole"] as? String)?.lowercased() == "shell" }
        if bundle.extensions.contains(where: { $0.hasPrefix("com.apple.authentication-services-credential-provider") })
            || !schemes.isDisjoint(with: ["otpauth", "otpauth-migration"])
            || !files.isDisjoint(with: ["kdbx", "kdb", "1pux", "opvault", "agilekeychain"]) { return .passwords }
        if !schemes.isDisjoint(with: ["vnc", "rdp", "ms-rd", "anydesk", "teamviewer10", "nx"])
            || !files.isDisjoint(with: ["vncloc", "rdp", "rdpw", "pvm", "vmwarevm", "vmx", "utm", "vbox", "ova"])
            || !bundle.entitlements.isDisjoint(with: ["com.apple.security.virtualization", "com.apple.security.hypervisor",
                                                      "com.apple.vm.hypervisor", "com.apple.vm.networking"]) { return .remote }
        if runsScripts || !schemes.isDisjoint(with: ["ssh", "telnet"])
            || bundle.info["LSApplicationCategoryType"] as? String == "public.app-category.developer-tools" { return .commands }
        return nil
    }

    // MARK: Fields

    /// The only kinds of element whose selection is read: text, a page, a group of text.
    static let roles: Set<String> = ["AXTextArea", "AXTextField", "AXComboBox", "AXSearchField", "AXWebArea", "AXStaticText", "AXHeading", "AXGroup"]

    /// They hold one line, so a line break would send, submit or vanish there.
    static let singleLine: Set<String> = ["AXTextField", "AXComboBox", "AXSearchField"]

    /// A password or code field: by its kind, by what the app protects, or by its name when a page shows it as plain text.
    static func isSecret(_ field: SelectionField) -> Bool {
        if field.role == "AXSecureTextField" || field.subrole == "AXSecureTextField" || field.isProtected { return true }
        // A name says something about a field, not about a whole page or a paragraph.
        guard singleLine.contains(field.role) || field.role == "AXTextArea" else { return false }
        return field.names.contains { name in
            let words = name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .split { !$0.isLetter && !$0.isNumber }.map(String.init)
            if words.contains(where: { ["pin", "puk", "tan", "otp", "cvv", "cvc", "cvv2", "cvc2", "2fa", "totp"].contains($0) }) { return true }
            let text = words.joined(separator: " ")
            return ["passwor", "passcode", "passphrase", "kennwort", "security code", "sicherheitscode", "verification code", "bestatigungscode",
                    "one time code", "einmalcode", "recovery key", "recovery phrase", "wiederherstellungsschlussel", "secret key", "private key",
                    "mot de passe", "contrasena", "wachtwoord"].contains { text.contains($0) }
        }
    }
}
