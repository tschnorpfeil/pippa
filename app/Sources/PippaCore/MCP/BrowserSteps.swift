import Foundation

/// What an element is by its structure in the page (`WKBrowserSession.sharedPageHelpers`), never by its words. It stays
/// in Pippa: the AI gets none of it.
public struct BrowserElementFacts: Sendable, Equatable {
    /// Controls whose structure says what a click does: they show another part of the same page.
    public enum Control: String, Sendable, CaseIterable {
        /// One of several tabs of a tab list, not a link to another page.
        case tab
        /// Opens or closes a menu (`aria-haspopup` with `aria-expanded`).
        case menu
        /// Opens or closes a part of the page: `<summary>`, or `aria-expanded` with the part it names.
        case disclosure
        /// A button beside the button of the current page (`aria-current="page"`).
        case paging
        /// The refusal of a known consent tool, inside that tool's own notice.
        case refusal
    }

    public var control: Control?
    /// A button or field inside a form, or tied to one.
    public var inForm: Bool
    /// A link that asks for a window of its own.
    public var opensWindow: Bool
    /// A link that asks to be saved instead of shown.
    public var downloads: Bool
    /// Where the form around a field sends it; Return in that field sends the form.
    public var sendsTo: String?
    /// The search field of a page, or the button of a search: its form asks for a page with these words (GET) and does no more.
    public var searches: Bool
    /// On screen when the page was captured.
    public var inView: Bool

    public init(control: Control? = nil, inForm: Bool = false, opensWindow: Bool = false, downloads: Bool = false,
                sendsTo: String? = nil, searches: Bool = false, inView: Bool = false) {
        self.control = control; self.inForm = inForm; self.opensWindow = opensWindow; self.downloads = downloads
        self.sendsTo = sendsTo; self.searches = searches; self.inView = inView
    }
}

/// The keys `press` knows. Nothing else is ever sent to a page as a key.
public enum BrowserKey: String, Sendable, CaseIterable {
    case enter = "Enter", escape = "Escape", up = "ArrowUp", down = "ArrowDown", left = "ArrowLeft", right = "ArrowRight"

    /// As the card and the line name it.
    public var name: String {
        switch self {
        case .enter: L("Return", table: "Tools")
        case .escape: L("Esc", table: "Tools")
        case .up: L("Up Arrow", table: "Tools")
        case .down: L("Down Arrow", table: "Tools")
        case .left: L("Left Arrow", table: "Tools")
        case .right: L("Right Arrow", table: "Tools")
        }
    }
}

public enum BrowserScroll: String, Sendable, CaseIterable { case down, up, top, end }

/// What is on screen after a `scroll`.
public struct BrowserView: Sendable, Equatable {
    public var text: String
    public var atEnd: Bool
    public init(text: String, atEnd: Bool) { self.text = text; self.atEnd = atEnd }
}

/// A file a step brought in, after the person's yes to its name. `path` is `nil` while it is still loading.
public struct BrowserFile: Sendable, Equatable {
    public var name: String
    public var path: String?
    public var bytes: Int64
    public init(name: String, path: String?, bytes: Int64) { self.name = name; self.path = path; self.bytes = bytes }
}

/// What a page wanted while a step under the yes for its site ran. It was stopped.
public enum BrowserUnsent: Sendable, Equatable {
    /// To send a form.
    case form
    /// To load or send something by script. WebKit does not say which of the two.
    case script
}

/// Who has the page.
public enum BrowserHand: Sendable, Equatable {
    case pippas
    /// The person used it and gave it back: every ref is old.
    case returned
    /// The person has it: Pippa waits.
    case persons
}

/// The person's answer on a card that offers a longer yes.
public enum BrowserClickAnswer: Sendable, Equatable { case no, once, forThisAnswer }

/// Whether the answer a step belongs to was stopped. The tool says so to everything the step calls; it never turns back.
public enum BrowserStop {
    @TaskLocal public static var isStopped: @Sendable () -> Bool = { false }
}

extension PippaMCPBrowserTool {
    /// Whether a page may load `url` by itself after a covered click on `page`: the same site and an address that only shows
    /// something, as for a link.
    public static func staysCovered(_ url: URL, from page: URL) -> Bool {
        guard let origin = BrowserClickRules.origin(page), isAllowedURL(url), BrowserClickRules.origin(url) == origin else { return false }
        return BrowserClickRules.sameDocument(url, page) || BrowserClickRules.reads(url)
    }
}

/// Which clicks "Allow clicks on this site for this answer" covers. The reasoning is in PippaMCPBrowser.swift.
enum BrowserClickRules {
    enum Way: Equatable {
        /// Load the link's own address; the page gets no click.
        case load(URL)
        /// Click it, held to this page's site (`BrowserAction.held`).
        case click
    }

    /// `nil`: this click always asks.
    static func covered(_ element: BrowserElementRef, on page: URL) -> Way? {
        guard staysHere(element, on: page), !raises(element) else { return nil }
        if let raw = element.href, let url = web(raw, on: page), !sameDocument(url, page) {
            // A button inside a link may do anything of its own; a link says where it leads.
            guard element.role == "link", origin(url) == origin(page), PippaMCPBrowserTool.isAllowedURL(url), shows(element, at: url) else { return nil }
            return .load(url)
        }
        guard element.facts.control != nil else { return nil }
        return .click
    }

    /// Whether "Allow on … for This Answer" reaches this element: typing, choosing and clicking on this page's site, but nothing
    /// that sends a form other than a search, opens a window, saves a file or says in its words or its address that it acts.
    static func frees(_ element: BrowserElementRef, on page: URL) -> Bool {
        guard origin(page) != nil, !PippaMCPBrowserTool.isSensitive(element), !raises(element), !matches(element.name, [verbs]),
              !element.facts.opensWindow, !element.facts.downloads else { return false }
        if element.submitsForm, !searches(element, sendsTo: element.formAction, on: page) { return false }
        // A box to tick may be an agreement in a word that is none on a link.
        if ["checkbox", "radio", "switch"].contains(element.role.lowercased()), matches(element.name, ["agb|terms|conditions|bedingungen|privacy|datenschutz|newsletter"]) { return false }
        guard let raw = element.href, let url = web(raw, on: page) else { return true }
        return origin(url) == origin(page) && !acts(url)
    }

    static func searches(_ element: BrowserElementRef, sendsTo raw: String?, on page: URL) -> Bool {
        guard element.facts.searches else { return false }
        guard let raw, let url = web(raw, on: page) else { return true }
        return origin(url) == origin(page) && !acts(url)
    }

    /// No form, no field, no window, no file, no code or password.
    private static func staysHere(_ element: BrowserElementRef, on page: URL) -> Bool {
        let fields = ["textbox", "searchbox", "combobox", "checkbox", "radio", "switch", "spinbutton", "slider", "listbox", "option"]
        // A link in a form leads where it says; everything else in one belongs to the form.
        let isLink = element.role == "link" && element.href != nil
        // Whatever role a page gives an `<input>`, only a plain button is none.
        let isField = element.type.map { $0.lowercased() != "button" } ?? fields.contains(element.role.lowercased())
        return !element.submitsForm && !PippaMCPBrowserTool.isSensitive(element) && !isField
            && !(element.facts.inForm && !isLink) && !element.facts.opensWindow && !element.facts.downloads && origin(page) != nil
    }

    /// Scheme, host and port: another port or an unencrypted copy of the site is another place.
    static func origin(_ url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), let host = PippaMCPBrowserTool.normalizedHost(url) else { return nil }
        return "\(scheme)://\(host):\(url.port ?? (scheme == "https" ? 443 : 80))"
    }

    private static func web(_ raw: String, on page: URL) -> URL? {
        URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines), relativeTo: page)?.absoluteURL
    }

    static func sameDocument(_ a: URL, _ b: URL) -> Bool {
        func plain(_ url: URL) -> String? {
            var parts = URLComponents(url: url, resolvingAgainstBaseURL: true)
            parts?.fragment = nil
            return parts?.string
        }
        return plain(a) != nil && plain(a) == plain(b)
    }

    // MARK: Words that add a question

    /// Words of buying, sending, deleting, agreeing, signing in and saving. They only ever add a question: a page that
    /// leaves them out gains nothing, because without them the structure still has to allow the click.
    static func raises(_ words: String) -> Bool {
        matches(words, [stems, wholeWords])
    }

    /// Lower case without umlauts, as "kündigen" and as "kuendigen" would both come out: "kundigen".
    private static func spellings(_ words: String) -> [String] {
        let folded = words.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "de")).replacingOccurrences(of: "ß", with: "ss")
        return [folded, folded.replacingOccurrences(of: "([aou])e", with: "$1", options: .regularExpression)]
    }

    /// The refusal of a consent tool says "Do not consent" or "Ohne Zustimmung fortfahren": the refused word raises nothing
    /// there. Only on the handle such a tool uses for refusing; anywhere else the word counts.
    static func raises(_ element: BrowserElementRef) -> Bool {
        guard element.facts.control == .refusal else { return raises(element.name) }
        return raises(element.name.replacingOccurrences(of: refusals, with: " ", options: .regularExpression))
    }
    private static let refusals = "(?i)((do not|don['’]t|without|not|nicht|ohne|keine?r?) (consent(ing)?|agree(ing)?|accept(ing)?|allow(ing)?|einwilligen|einwilligung|zustimmen|zustimmung|akzeptieren|annehmen|erlauben|zulassen)"
        + "|disagree|(nur|only|just) (das |die |the )?(technisch )?(notwendige|erforderliche|essenzielle|essentielle|necessary|essential|required)( cookies)? (akzeptieren|erlauben|zulassen|annehmen|speichern)"
        + "|(accept|allow) (only )?(strictly )?(necessary|essential|required)( cookies)?( only)?)"

    // MARK: What a link and its address say

    /// A link Pippa may follow by herself: neither its words nor its address say that it does something. They are all there is
    /// to go by, and the lists below are never complete.
    static func shows(_ element: BrowserElementRef, at url: URL) -> Bool { reads(url) && !raises(element.name) && !matches(element.name, [verbs]) }

    private static func matches(_ words: String, _ patterns: [String]) -> Bool {
        spellings(words).contains { spelling in patterns.contains { spelling.range(of: $0, options: .regularExpression) != nil } }
    }

    /// An address that only shows something: no verb of acting in it, and no query beyond paging and sorting. A request to
    /// read can still change something on the site, and nobody can tell from outside; the address is all there is to go by.
    static func reads(_ url: URL) -> Bool {
        guard !acts(url) else { return false }
        return (url.query(percentEncoded: false) ?? "").split(separator: "&").allSatisfy { part in
            let pair = part.split(separator: "=", maxSplits: 1).map(String.init), name = (pair.first ?? "").lowercased(), value = pair.count > 1 ? pair[1] : ""
            if ["page", "p", "seite", "offset", "start", "limit", "per_page", "pagesize"].contains(name) { return value.range(of: "^[0-9]{0,9}$", options: .regularExpression) != nil }
            return ["sort", "sortby", "sort_by", "sortierung", "dir", "direction", "richtung"].contains(name) && value.range(of: "^[A-Za-z0-9_.-]{0,40}$", options: .regularExpression) != nil
        }
    }

    static func acts(_ url: URL) -> Bool { actingWord(in: url) != nil }

    /// The word in the path or the query that says the address does something, as it stands there: "sign_out", "kuendigen".
    /// Whole words only, and verbs only: `/warenkorb`, `/bestellungen` and `/deleted-scenes` show something. In a longer name the
    /// first or the last word is the verb; the others are a title, like `/how-to-delete-a-branch`. What somebody searches for does
    /// nothing.
    static func actingWord(in url: URL) -> String? {
        let steps = url.path(percentEncoded: false).split(separator: "/").map(String.init)
        for step in steps { if let word = verb(in: step) { return word } }
        // "end", "start" and "close" name a page as often as they do something: they act where a longer address ends in them,
        // `/server/start` and not `/start`, `/de/start` or `/portal/start.do`.
        let ends = steps.reversed().drop { $0.allSatisfy(\.isNumber) }
        if ends.count > 1, ends.dropFirst().contains(where: { $0.count > 2 }), let last = ends.first, isWord(last, of: endings) { return last }
        let searches: Set = ["q", "query", "search", "suche", "suchbegriff", "s", "term", "keyword", "keywords", "text"]
        for part in (url.query(percentEncoded: false) ?? "").split(separator: "&") {
            let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
            if let word = verb(in: pair[0]) { return word }
            guard pair.count > 1, !searches.contains(pair[0].lowercased()) else { continue }
            if let word = verb(in: pair[1]) { return word }
            if ["action", "aktion", "act", "cmd", "command", "op", "task", "mode"].contains(pair[0].lowercased()), isWord(pair[1], of: endings) { return pair[1] }
        }
        return nil
    }

    /// Words stand between signs, and where a small letter meets a capital one: `addItem`.
    private static func verb(in name: String) -> String? {
        let name = name.precomposedStringWithCanonicalMapping, words = name.matches(of: /\p{Lu}*\p{Ll}+|\p{Lu}+|\p{N}+/).map { $0.range }
        guard let first = words.first, let last = words.last, !isWord(String(name[first]), of: "how|what|why|when|where|wie|was|warum|wann|wo") else { return nil }
        for word in Set([first, last]) where isWord(String(name[word]), of: commands) { return String(name[word]) }
        // Two words that are one: "log-out", "sign_off".
        for pair in [words.prefix(2), words.suffix(2)] where pair.count == 2 {
            if isWord(pair.map { String(name[$0]) }.joined(), of: "(log|sign)(out|off)|opt(in|out)|checkout") { return String(name[pair.first!.lowerBound..<pair.last!.upperBound]) }
        }
        return nil
    }

    private static func isWord(_ word: String, of list: String) -> Bool { matches(word, ["^(" + list + ")$"]) }

    /// The same page of a site, in whatever spelling and with whatever query.
    static func samePath(_ a: URL, _ b: URL) -> Bool {
        func path(_ url: URL) -> String { url.path(percentEncoded: false).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
        return origin(a) != nil && origin(a) == origin(b) && path(a) == path(b)
    }

    /// Verbs in links beyond those of the buttons below, in the form that tells somebody to do it: "beenden", not "beendet",
    /// "Beendigung" or "Sperrmüll".
    private static let verbs = german + "|(?<![a-z0-9])(" + english + ")(?![a-z0-9])"
    private static let german = "(beenden|absagen|zusagen|verschieben|umbuchen|austragen|eintragen|austreten|beitreten|einreichen|einsenden|versenden|verschicken|"
        + "zuruck(ziehen|nehmen|geben|senden|schicken|setzen|treten)|koppeln|verknupfen|verbinden|trennen|sperren|blockieren|begleichen|widersprechen|"
        + "auszahlen|einzahlen|abbuchen|abheben|aufladen|hochladen|leeren|ablehnen|abweisen|freigeben|unterschreiben|unterzeichnen|signieren|starten|"
        + "stoppen|pausieren|fortsetzen|melden|verlassen|archivieren|merken|verkaufen|bieten|ersteigern|einschalten|ausschalten|abschalten|aktualisieren|erneuern|"
        + "umbenennen|ubertragen|ubernehmen|uberschreiben|zuweisen|weiterleiten|beantworten|kommentieren|bewerten|empfehlen|entfolgen|einladen|teilnehmen|"
        + "beantragen|bewerben|anfordern|vereinbaren|genehmigen|quittieren|erledigen|umtauschen|reklamieren)"
    private static let english = "terminate|withdraw|refund|redeem|renew|upgrade|downgrade|reschedule|postpone|decline|reject|deny|unblock|ban|mute|unmute|unfollow|upvote|downvote|dislike|"
        + "enroll|unenroll|invite|rename|empty|wipe|purge|restore|revert|rollback|restart|reboot|shutdown|enable|disable|unlock|unpair|disconnect|verify|dismiss|resolve|reopen|"
        + "rebook|reserve|deposit|grant|upload|trigger|deploy|notify|snooze|assign|unassign|cancel|opt-?(in|out)"
    /// The verbs of an address, each a whole word.
    private static let commands = "(ab|ver|ent|neu|an|um|aus|ein)?" + german + "|" + english
        + "|(kauf|bestell|abbestell|bezahl|zahl|abonnier|kundig|losch|entfern|verwerf|absend|abschick|abgeb|abschliess|ausfuhr|durchfuhr|veroffentlich|akzeptier|zustimm|einwillig|"
        + "erlaub|zulass|annehm|bestatig|anmeld|abmeld|einlogg|auslogg|registrier|herunterlad|installier|uberweis|spend|widerruf|stornier|reservier|hinzufug|aktivier|freischalt|"
        + "abstimm|einlos|send|buch|teil)en|speichern|andern|verlangern|hinzu|jetzt|abmeldung|(kauf|bestell|bezahl|kundig|losch|beend|bestatig|stornier)e|"
        + "buy|pay|order|add|send|share|vote|like|follow|set|save|update|erase|destroy|allow|reset|clear|apply|transfer|execute|exec|register|install|hide|"
        + "purchase|checkout|(un)?subscribe|donate|delete|remove|submit|publish|unpublish|accept|agree|consent|confirm|(de)?activate|approve|revoke|log(out|off)|sign(out|off)|unlink"
    private static let endings = "schliessen|wechseln|einstellen|umstellen|end|close|start|stop|run|report|return|archive|sign|move|change|book|rate|link|trade|sync|import|"
        + "join|leave|quit|lock|block|forward|claim|charge|merge|connect|pair|kill|launch|reply|sell|bid|pause|resume"

    private static let stems = "(?i)(kauf|bestell|bezahl|warenkorb|einkaufswagen|abonn|kundig|losch|entfern|verwerf|absend|abschick|abgeb|"
        + "veroffentlich|akzept|zustimm|einwillig|einverstand|erlaub|zulass|gestatt|annehm|verstanden|bestatig|anmeld|abmeld|einlogg|auslogg|registrier|herunterlad|download|"
        + "installier|uberweis|spend|widerruf|storn|reservier|purchas|checkout|subscri|unsubscri|donat|delet|remov|submit|publish|"
        + "accept|agree|consent|confirm|logout|logoff|signin|signup|signout|passwor|kennwort)"
    private static let wholeWords = "(?i)(?<![\\p{L}\\p{N}])(buy|order|pay|cart|basket|bid|book|zahlen|zahlung|kasse|abo|buchen|buchung|senden|teilen|send|share|post|"
        + "erase|destroy|cancel|allow|ok|okay|ja|yes|login|log in|log out|sign in|sign up|sign out|register|save|speichern|install|transfer|"
        + "code|tan|pin|otp|2fa|jetzt)(?![\\p{L}\\p{N}])"
}
