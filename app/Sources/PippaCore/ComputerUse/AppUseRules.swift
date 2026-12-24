import Foundation

/// What Pippa never touches and what a yes covers. In code, before any step, whatever the AI or the app says.
public enum AppUseRules {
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

    // MARK: What a yes for the answer covers

    /// Why a step asks although the person allowed the app for this answer. In the order the card picks its one sentence.
    public enum Reason: String, Sendable, CaseIterable {
        /// The text stands for something the AI must not see.
        case secret
        /// The control has no name, so the card cannot say what it does.
        case unnamed
        /// The label says it sends, deletes, pays, buys, publishes … Only a stronger warning: a label can say anything.
        case commits
        /// A link that opens a web address.
        case link
        /// In a dialog, a sheet, an alert or a popover.
        case dialog
        /// The button Return presses.
        case defaultButton
        /// Any key.
        case key
        /// Longer text that is there already would be replaced.
        case replaces
        /// Everything the longer yes does not name (`covers`): buttons, menu commands, checkboxes, options …
        case command

        /// The sentence on the card.
        public var sentence: String {
            switch self {
            case .secret: L("This fills in something you saved, so Pippa asks each time.", table: "Computer")
            case .unnamed: L("This has no name in the app, so Pippa can’t say what it does and asks each time.", table: "Computer")
            case .commits: L("This may send, delete, buy or publish something, so Pippa asks each time.", table: "Computer")
            case .link: L("This opens a web page, so Pippa asks each time.", table: "Computer")
            case .dialog: L("This is in a dialog, so Pippa asks each time.", table: "Computer")
            case .defaultButton: L("This is the window’s main button, so Pippa asks each time.", table: "Computer")
            case .key: L("A key can set something off in the app, so Pippa asks each time.", table: "Computer")
            case .replaces: L("This replaces text that is already there, so Pippa asks each time.", table: "Computer")
            case .command: L("This may do more than its name says, so Pippa asks each time.", table: "Computer")
            }
        }
    }

    /// The whole list of what a yes for the answer covers: filling in a plain field, choosing in a list, table, tab or
    /// pop-up, scrolling, unfolding, and a few commands that change nothing outside the window. Everything else asks,
    /// whatever it is called.
    static func covers(_ step: AppStep, on element: AppElement, menu: AppMenuItem?) -> Bool {
        switch step {
        case .set: element.role.isText || element.role == .cell
        case .pick: menu.map { isHarmless($0.path.last ?? "", identity: $0.identity) } ?? (element.role == .popUp)
        case .press: element.selects || element.role == .tab || element.role == .disclosure || (element.role == .button && isHarmless(element.name))
        case .scroll: true
        case .key: false
        }
    }

    /// The label as a whole, never a part of it: "Copy" is on the list, "Copy to Server" is not.
    private static let harmless: Set<String> = [
        "undo", "copy", "select all", "find", "find next", "find previous", "zoom", "zoom in", "zoom out", "actual size", "next", "previous", "next page", "previous page",
        "widerrufen", "ruckgangig", "ruckgangig machen", "kopieren", "alles auswahlen", "suchen", "weitersuchen", "nachstes suchen", "vorheriges suchen", "vergrossern",
        "verkleinern", "einzoomen", "auszoomen", "originalgrosse", "nachste", "nachster", "nachstes", "vorherige", "vorheriger", "vorheriges", "nachste seite", "vorherige seite",
    ]

    static func isHarmless(_ label: String, identity: String = "") -> Bool {
        let name = AppUseMenu.key(label).replacingOccurrences(of: "ß", with: "ss")
        if harmless.contains(name) { return true }
        // macOS writes what would be undone behind it: "Undo Typing". Both have to say so, the command and its name.
        return identity == "undo:" && !words(label).filter(["undo", "widerrufen", "ruckgangig"].contains).isEmpty
    }

    /// `menu`: the item a `pick` in the menu bar runs. `asked`: its path or option as the AI wrote it.
    public static func reasons(_ step: AppStep, on element: AppElement, menu: AppMenuItem? = nil, asked: [String] = [], secret: Bool = false) -> Set<Reason> {
        var reasons: Set<Reason> = secret ? [.secret] : []
        if case .key = step { reasons.insert(.key) } else if !covers(step, on: element, menu: menu) { reasons.insert(.command) }
        // Scroll areas have no name in any app, and scrolling does nothing a name could tell.
        if menu == nil, element.name.isEmpty, step.kind != .scroll { reasons.insert(.unnamed) }
        // Choosing in a dialog takes effect only with the dialog's button; whatever else can be pressed there may be it.
        if element.inDialog, reasons.contains(.command) || reasons.contains(.key) || element.role == .button { reasons.insert(.dialog) }
        switch step {
        case .press where !element.selects:
            if element.isDefault { reasons.insert(.defaultButton) }
            if commits(element.name) { reasons.insert(.commits) }
            if element.opens != nil { reasons.insert(.link) }
        case .pick:
            if ((menu?.path ?? []) + asked + [element.name]).contains(where: commits) { reasons.insert(.commits) }
        case .set where element.role == .textArea:
            if element.value.map({ !$0.isEmpty }) ?? true { reasons.insert(.replaces) }
        default: break
        }
        return reasons
    }

    /// For the stronger warning. Whole words or their beginnings, English and German first, then the commands of a few
    /// neighbours. Never a reason to allow anything.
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

    /// What was seen, and what stands on the card, is what is there now: what the element is, where it stands and its state.
    /// `now` is the same element of macOS; `AppOperating.recheck` sees to that.
    static func same(_ seen: AppElement, _ now: AppElement, for step: AppStep) -> Bool {
        guard seen.role == now.role, seen.name == now.name, seen.opens == now.opens,
              seen.inDialog == now.inDialog, seen.isDefault == now.isDefault, seen.selects == now.selects else { return false }
        // Scrolling does the same whatever the list shows by now.
        if case .scroll = step { return true }
        // The same button beside another row, a switch that was turned meanwhile, a text someone typed since.
        return seen.near == now.near && seen.place == now.place && seen.value == now.value && seen.fingerprint == now.fingerprint
            && seen.selected == now.selected
    }
}
