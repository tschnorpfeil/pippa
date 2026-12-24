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
        /// A cell would calculate the text instead of keeping it.
        case formula
        /// The label says it sends, deletes, pays, shares, signs out … Only a stronger warning: a label can say anything.
        case commits
        /// A link that opens a web address.
        case link
        /// In a dialog, a sheet, an alert or a popover.
        case dialog
        /// The button Return presses.
        case defaultButton
        /// Return sends or confirms in many fields.
        case submits
        /// Longer text that is there already would be replaced.
        case replaces
        /// Everything the longer yes does not name (`covers`): buttons, menu commands, checkboxes, pop-ups, keys …
        case command

        /// The sentence on the card. None for an ordinary step: the title already says what happens.
        public var sentence: String? {
            switch self {
            case .secret: L("This fills in something you saved.", table: "Computer")
            case .unnamed: L("It has no name in the app, so Pippa can’t say what it does.", table: "Computer")
            case .formula: L("This is a formula. It can fetch or send data.", table: "Computer")
            case .commits: L("The name sounds like sending, deleting, paying, sharing or signing out.", table: "Computer")
            case .link: L("This opens a web page.", table: "Computer")
            case .dialog: L("This is in a dialog and may complete it.", table: "Computer")
            case .defaultButton: L("This is the window’s main button.", table: "Computer")
            case .submits: L("Return can send or confirm something here.", table: "Computer")
            case .replaces: L("This replaces text that is already there.", table: "Computer")
            case .command: nil
            }
        }
    }

    /// The whole list of what a yes for the answer covers: text in a plain field, selecting a row or cell in a list or
    /// table, a tab, a disclosure triangle, scrolling, and a few menu commands macOS knows. Everything else asks, whatever
    /// it is called. A pop-up often acts at once, so its choices ask too; so does a field that is half a pop-up.
    /// `undos`: how often she may still take back a step of her own (`AppUseSession.undos`).
    static func covers(_ step: AppStep, on element: AppElement, menu: AppMenuItem?, undos: Int) -> Bool {
        switch step {
        case .set: [.textField, .searchField, .textArea, .cell].contains(element.role)
        case .pick: menu.map { isHarmless($0, undos: undos) } ?? false
        case .press: element.selects || element.role == .tab || element.role == .disclosure
        case .scroll: true
        case .key: false
        }
    }

    /// Commands of macOS itself, by the name of the action behind the menu item. The title is the app's own words: in a menu
    /// of mailboxes "Next" is a mailbox.
    private static let harmless: Set<String> = ["copy:", "selectAll:", "zoomIn:", "zoomOut:", "zoomImageToActualSize:", "zoomImageToFit:", "makeTextLarger:", "makeTextSmaller:",
                                                "makeTextStandardSize:", "performZoom:"]
    /// One action of macOS finds and replaces, so here the title has to say which.
    private static let finders: Set<String> = ["performFindPanelAction:", "performTextFinderAction:"]
    private static let finds: Set<String> = ["find", "find next", "find previous", "suchen", "weitersuchen", "nachstes suchen", "vorheriges suchen"]
    static let undo = "undo:"

    static func isHarmless(_ item: AppMenuItem, undos: Int) -> Bool {
        if item.identity == undo { return undos > 0 }
        return harmless.contains(item.identity) || finders.contains(item.identity) && finds.contains(AppUseMenu.key(item.path.last ?? ""))
    }

    /// A step the app may have put on its own Undo list. Looking around and moving on with a key are none, and
    /// taking back is not a new one.
    static func canBeUndone(_ step: AppStep, on element: AppElement, menu: AppMenuItem?) -> Bool {
        menu?.identity != undo && step.kind != .key && (step.kind == .set || !covers(step, on: element, menu: menu, undos: 0))
    }

    /// Whether a spreadsheet would calculate this text. A formula can fetch an address with the content of other cells in it.
    /// `inTable`: a cell, or a field in one. Elsewhere, as in a formula bar, a dash also starts a list and an @ a name, so
    /// there only what calls something counts.
    static func isFormula(_ text: String, inTable: Bool) -> Bool {
        // Text with tabs or lines in it fills several cells.
        text.split { $0.isNewline || $0 == "\t" }.contains { part in
            let text = AppUseText.folded(String(part))
            guard let sign = text.first, "=+-@".contains(sign) else { return false }
            let rest = text.dropFirst()
            func fits(_ pattern: String) -> Bool { rest.range(of: pattern, options: .regularExpression) != nil }
            if sign == "=" { return true }
            guard inTable else { return fits(#"[\p{L}\p{N}_.]\("#) }
            // A dash alone, "-12,50 €", "- 5 %", "+49 170 1234567" are none.
            return fits(#"[\p{L}\p{N}]"#) && !fits(#"^\s*\p{Sc}?[\d\s.,'/()-]*\d[\s)]*(\p{Sc}|%|\p{L}{1,3}\.?)?$"#)
        }
    }

    /// `menu`: the item a `pick` in the menu bar runs. `asked`: its path or option as the AI wrote it.
    public static func reasons(_ step: AppStep, on element: AppElement, menu: AppMenuItem? = nil, asked: [String] = [], secret: Bool = false, undos: Int = 0) -> Set<Reason> {
        var reasons: Set<Reason> = secret ? [.secret] : []
        if !covers(step, on: element, menu: menu, undos: undos) { reasons.insert(.command) }
        // Scroll areas have no name in any app, and scrolling does nothing a name could tell.
        if menu == nil, element.called.isEmpty, step.kind != .scroll { reasons.insert(.unnamed) }
        // Choosing and filling in take effect only with the dialog's button; whatever else can be pressed there may be it.
        if element.inDialog, reasons.contains(.command) { reasons.insert(.dialog) }
        switch step {
        case .press where !element.selects:
            if element.isDefault { reasons.insert(.defaultButton) }
            if commits(element.name) { reasons.insert(.commits) }
            if element.opens != nil { reasons.insert(.link) }
        case .pick:
            if ((menu?.path ?? []) + asked + [element.name]).contains(where: commits) { reasons.insert(.commits) }
        case .set(let text):
            if isFormula(text, inTable: element.role == .cell || element.place != nil) { reasons.insert(.formula) }
            if element.role == .textArea, element.value.map({ !$0.isEmpty }) ?? true { reasons.insert(.replaces) }
        case .key(.return): reasons.insert(.submits)
        default: break
        }
        return reasons
    }

    /// For the stronger warning. Whole words or their beginnings, English and German first, then the commands of a few
    /// neighbours. Never a reason to allow anything.
    private static let starts = ["send", "sent", "submit", "delet", "remov", "eras", "trash", "discard", "purchas", "checkout", "order", "subscrib", "subscription",
                                 "unsubscrib", "donat", "transfer", "publish", "share", "tweet", "upload", "repl", "forward", "invit", "install",
                                 "uninstall", "reset", "overwrit", "logout", "logoff", "signout", "disconnect", "archiv", "allow", "permiss", "grant", "revok", "deactivat", "execut", "authoriz", "confirm", "approv", "accept", "agree",
                                 "envoy", "supprim", "achet", "publi", "partag", "envia", "elimin", "borrar", "compra", "comparti", "invia", "acquist",
                                 "pubblic", "condivid", "verzend", "verwijder", "betal", "delen"]
    private static let wholes: Set<String> = ["pay", "pays", "buy", "book", "post", "sign", "call", "run", "empty", "quit", "clear", "access", "anyone", "everyone", "pagar", "payer", "paga",
                                              "kopen", "buche", "poste", "teile", "zahle", "zahlen", "kaufe"]
    /// Anywhere in a word, because German builds one word: "Nachricht senden", "Sofortüberweisung", "Zahlungspflichtig".
    private static let parts = ["senden", "schicken", "losch", "entfern", "papierkorb", "verwerfen", "leeren", "bezahl", "zahlung", "kaufen", "bestell",
                                "abonnier", "spenden", "uberweis", "veroffentlich", "posten", "teilen", "freigeb", "freigabe", "hochladen", "antwort",
                                "weiterleit", "unterschr", "signier", "bestatig", "buchen", "reservier", "kundig", "einladen", "anrufen", "installier",
                                "zurucksetz", "ersetz", "ausfuhr", "beenden", "nicht sichern", "nicht speichern", "not save", "dont save",
                                "log out", "log off", "abmeld", "auslogg", "archivier", "zugriff", "zugreif", "berechtig", "erlaub", "zulassen", "gewahren", "freischalt", "entzieh",
                                "offentlich", "jeder mit", "deaktiv", "storn", "close account", "konto schliess", "konto auflos"]

    static func commits(_ name: String) -> Bool {
        let words = words(name)
        guard !words.isEmpty else { return false }
        if words.contains(where: { word in wholes.contains(word) || starts.contains { word.hasPrefix($0) } }) { return true }
        let text = words.joined(separator: " ")
        // "Löschen" may arrive as "losch" (folded) or "loesch" (typed without umlauts).
        return parts.contains { text.contains($0) } || ["loesch", "ueberweis", "veroeffentlich", "bestaetig", "kuendig", "zuruecksetz", "ausfuehr", "oeffentlich", "gewaehren"].contains { text.contains($0) }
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
