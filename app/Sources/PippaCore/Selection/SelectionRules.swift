import Foundation

/// What Pippa never reads when the person calls her with text selected: whole apps by who they are, and single fields by
/// what they are. Decided before any text is asked for.
public enum SelectionRules {
    public enum Block: String, Sendable, Equatable, CaseIterable {
        /// Her own windows.
        case pippa
        /// Keeps passwords or sign-in codes.
        case passwords
        /// Commands run there: a terminal, or a code editor with one built in.
        case commands
        /// Another computer, phone or virtual machine in a window.
        case remote
        /// An app without an identity.
        case unknown
    }

    /// Lower case. An entry that ends in a dot stands for everything below it. No list of apps is ever complete, so
    /// `declared` also asks what the app says it is.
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
                     "com.jetbrains.", "com.google.android.studio", "com.apple.dt.", "org.gnu.emacs", "org.vim.macvim", "com.qvacua.vimr"]),
        (.remote, ["com.apple.screensharing", "com.apple.screencontinuity", "com.apple.remotedesktop", "com.teamviewer.", "com.philandro.",
                   "com.microsoft.rdc", "com.microsoft.rdc.", "com.realvnc.", "com.tigervnc.", "com.nomachine.", "com.edovia.", "com.p5sys.",
                   "com.carriez.", "com.rustdesk.", "com.splashtop.", "com.citrix.", "com.logmein.", "tv.parsec.", "com.moonlight-stream.",
                   "com.nulana.", "com.devolutions.", "com.lemonmojo.", "com.parallels.", "com.vmware.", "com.utmapp.", "org.virtualbox.",
                   "com.codeweavers.", "codes.rambo.virtualbuddy", "com.isaacmarovitz.", "com.bluestacks.", "com.genymotion.", "com.genymobile."]),
    ]

    /// Why nothing is read in this app; `nil`: the selection may be read. The list first, then what the bundle says.
    public static func block(bundleID: String, declares: Block? = nil) -> Block? {
        let id = bundleID.lowercased()
        guard !id.isEmpty else { return .unknown }
        for (block, entries) in blocked where entries.contains(where: { $0.hasSuffix(".") ? id.hasPrefix($0) : id == $0 }) { return block }
        return declares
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
