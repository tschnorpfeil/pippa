import Foundation

/// What Pippa never touches and what always asks. In code, before any step, whatever the AI or the app says.
public enum AppUseRules {
    // MARK: Apps she never uses

    public enum Block: Sendable, Equatable, CaseIterable {
        case pippa, commands, settings, passwords, automation, finder, browser, unknown

        /// One sentence for the person.
        public func tell(_ app: String) -> String {
            switch self {
            case .pippa: L("Pippa never uses her own windows.", table: "Computer")
            case .commands: L("Pippa never uses %@, because commands run there.", table: "Computer", app)
            case .settings: L("Pippa never changes system settings or installs anything. Please do that yourself.", table: "Computer")
            case .passwords: L("Pippa never uses %@, because it keeps passwords.", table: "Computer", app)
            case .automation: L("Pippa never uses %@, because it can control the whole Mac.", table: "Computer", app)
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
        (.settings, ["com.apple.systempreferences", "com.apple.systemsettings", "com.apple.installer", "com.apple.diskutility", "com.apple.migrateassistant",
                     "com.apple.bootcampassistant", "com.apple.directoryutility"]),
        (.passwords, ["com.apple.keychainaccess", "com.apple.passwords", "com.1password.", "com.agilebits.", "com.bitwarden.", "org.keepassxc.",
                      "org.keepassx.", "com.lastpass.", "com.dashlane.", "in.sinew.", "com.nordpass.", "com.nordsec.nordpass", "me.proton.pass.",
                      "com.markmcguill.strongbox", "com.markmcguill.strongbox.", "com.callpod.", "com.siber.", "com.keepersecurity.", "com.authy.",
                      "com.2fas.", "com.outercorner.secrets", "com.outercorner.secrets."]),
        (.automation, ["com.apple.scripteditor2", "com.apple.scripteditor", "com.apple.automator", "com.apple.shortcuts", "com.stairways.keyboardmaestro.",
                       "org.hammerspoon.hammerspoon", "com.hegenberg.bettertouchtool", "com.runningwithcrayons.", "com.raycast.", "com.latenightsw."]),
        (.finder, ["com.apple.finder"]),
        (.browser, ["com.apple.safari", "com.apple.safaritechnologypreview", "com.apple.safari.", "com.google.chrome", "com.google.chrome.", "org.mozilla.",
                    "com.microsoft.edgemac", "com.microsoft.edgemac.", "com.brave.browser", "com.brave.browser.", "company.thebrowser.", "com.operasoftware.",
                    "com.vivaldi.", "org.chromium.", "com.duckduckgo.", "app.zen-browser.", "com.kagi.", "org.torproject.", "ai.perplexity.", "com.openai.atlas"]),
    ]

    /// Why Pippa never uses this app; `nil`: she may ask for it. The list first, then what the app says it can do.
    public static func block(_ app: AppUseApp) -> Block? {
        if app.pid == getpid() { return .pippa }
        let id = app.bundleID.lowercased()
        guard !id.isEmpty else { return .unknown }
        for (block, entries) in blocked where entries.contains(where: { $0.hasSuffix(".") ? id.hasPrefix($0) : id == $0 }) { return block }
        if app.runsCommands { return .commands }
        if app.opensWebPages { return .browser }
        return nil
    }

    // MARK: Fields she never fills in

    /// A password field, by its role or, where an app shows it as an ordinary field, by its name.
    static func isSecret(role: String, subrole: String?, name: String) -> Bool {
        if role == "AXSecureTextField" || subrole == "AXSecureTextField" { return true }
        let words = words(name)
        if words.contains(where: { ["pin", "puk", "tan", "otp", "cvv", "cvc", "cvv2", "cvc2", "2fa", "totp"].contains($0) }) { return true }
        let text = words.joined(separator: " ")
        return ["passwor", "passcode", "passphrase", "kennwort", "security code", "sicherheitscode", "verification code", "bestatigungscode",
                "one time code", "einmalcode", "recovery key", "recovery phrase", "wiederherstellungsschlussel", "secret key", "private key",
                "mot de passe", "contrasena", "wachtwoord"].contains { text.contains($0) }
    }

    // MARK: Steps that ask every time

    /// Why a step asks although the person allowed the app for this answer. The more of them, the safer: a reason only
    /// ever adds a question. `commits` is the only one that reads the label, which an app may write as it likes; the
    /// others hold for an honest and a dishonest label alike.
    public enum Reason: String, Sendable, CaseIterable {
        /// A button of a dialog, sheet or alert.
        case dialog
        /// The button Return presses.
        case defaultButton
        /// The label says it sends, deletes, pays, buys, publishes …
        case commits
        /// The control has no name, so the card cannot say what it does.
        case unnamed
        /// A link that opens a web address.
        case link
        /// Return or Escape: they press the default or the cancel button, or send a message.
        case answerKey
        /// Longer text that is there already would be replaced.
        case replaces
        /// The text stands for something the AI must not see.
        case secret

        /// The sentence on the card.
        public var sentence: String {
            switch self {
            case .dialog: L("This is in a dialog, so Pippa asks each time.", table: "Computer")
            case .defaultButton: L("This is the window’s main button, so Pippa asks each time.", table: "Computer")
            case .commits: L("This may send, delete, buy or publish something, so Pippa asks each time.", table: "Computer")
            case .unnamed: L("The app doesn’t say what this does, so Pippa asks each time.", table: "Computer")
            case .link: L("This opens a web page, so Pippa asks each time.", table: "Computer")
            case .answerKey: L("This key can confirm or cancel something, so Pippa asks each time.", table: "Computer")
            case .replaces: L("This replaces text that is already there, so Pippa asks each time.", table: "Computer")
            case .secret: L("This fills in something you saved, so Pippa asks each time.", table: "Computer")
            }
        }
    }

    /// `menu`: the menu path or option of a `pick`, both as asked for and as the app has it.
    public static func reasons(_ step: AppStep, on element: AppElement, menu: [String] = [], secret: Bool = false) -> Set<Reason> {
        var reasons: Set<Reason> = []
        if secret { reasons.insert(.secret) }
        switch step {
        case .press:
            // Selecting a row reaches nothing: a mail called "Send the invoice" is not a Send button.
            guard !element.selects else { break }
            // Harmless in a dialog: switches and choices take effect only with the dialog's button. Anything else counts
            // as a button, so a control with an unusual role is not a way around the question.
            if element.inDialog, ![.checkBox, .radioButton, .tab, .disclosure].contains(element.role) { reasons.insert(.dialog) }
            if element.isDefault { reasons.insert(.defaultButton) }
            if commits(element.name) { reasons.insert(.commits) }
            if element.name.isEmpty, element.role != .disclosure { reasons.insert(.unnamed) }
            if element.opens != nil { reasons.insert(.link) }
        case .pick:
            if menu.contains(where: commits) || commits(element.name) { reasons.insert(.commits) }
            // A menu button in a dialog runs its item at once; a pop-up there only chooses.
            if element.inDialog, element.role == .menuButton { reasons.insert(.dialog) }
        case .key(let key):
            if key == .return || key == .escape { reasons.insert(.answerKey) }
            if element.inDialog { reasons.insert(.dialog) }
        case .set:
            if element.role == .textArea, element.value.map({ !$0.isEmpty }) ?? true { reasons.insert(.replaces) }
        case .scroll: break
        }
        return reasons
    }

    /// Whole words or their beginnings, English and German first, then the commands of a few neighbours. Never a reason
    /// to allow anything.
    private static let starts = ["send", "sent", "submit", "delet", "remov", "eras", "trash", "discard", "purchas", "checkout", "order", "subscrib",
                                 "unsubscrib", "donat", "transfer", "publish", "share", "tweet", "upload", "repl", "forward", "invit", "install",
                                 "uninstall", "reset", "overwrit", "execut", "authoriz", "confirm", "approv", "accept", "agree",
                                 "envoy", "supprim", "achet", "publi", "partag", "envia", "elimin", "borrar", "compra", "comparti", "invia", "acquist",
                                 "pubblic", "condivid", "verzend", "verwijder", "betal", "delen"]
    private static let wholes: Set<String> = ["pay", "pays", "buy", "book", "post", "sign", "call", "run", "empty", "quit", "clear", "pagar", "payer", "paga",
                                              "kopen", "buche", "poste", "teile", "zahle", "zahlen", "kaufe"]
    /// Anywhere in a word, because German builds one word: "Nachricht senden", "Sofortüberweisung", "Zahlungspflichtig".
    private static let parts = ["senden", "schicken", "losch", "entfern", "papierkorb", "verwerfen", "leeren", "bezahl", "zahlung", "kaufen", "bestell",
                                "abonnier", "spenden", "uberweis", "veroffentlich", "posten", "teilen", "freigeb", "freigabe", "hochladen", "antwort",
                                "weiterleit", "unterschr", "signier", "bestatig", "buchen", "reservier", "kundig", "einladen", "anrufen", "installier",
                                "zurucksetz", "ersetz", "ausfuhr", "beenden", "nicht sichern", "nicht speichern", "not save", "dont save"]

    static func commits(_ name: String) -> Bool {
        let words = words(name)
        guard !words.isEmpty else { return false }
        if words.contains(where: { word in wholes.contains(word) || starts.contains { word.hasPrefix($0) } }) { return true }
        let text = words.joined(separator: " ")
        // "Löschen" may arrive as "losch" (folded) or "loesch" (typed without umlauts).
        return parts.contains { text.contains($0) } || ["loesch", "ueberweis", "veroeffentlich", "bestaetig", "kuendig", "zurueck", "ausfuehr"].contains { text.contains($0) }
    }

    /// Lower-case words without accents. Letters of other scripts that look Latin stay what they are.
    static func words(_ text: String) -> [String] {
        AppUseText.folded(text).replacingOccurrences(of: "’", with: "").replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "ß", with: "ss")
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    // MARK: Still the same element

    /// What was seen is what is there now, as far as the step depends on it.
    static func same(_ seen: AppElement, _ now: AppElement, for step: AppStep) -> Bool {
        guard seen.handle == now.handle, seen.role == now.role, seen.name == now.name, seen.opens == now.opens,
              seen.inDialog == now.inDialog, seen.isDefault == now.isDefault, seen.selects == now.selects else { return false }
        // A text the person or the app changed since is not overwritten unseen.
        if case .set = step { return seen.fingerprint == now.fingerprint }
        return true
    }
}
