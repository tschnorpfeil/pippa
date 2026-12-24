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
    /// On screen when the page was captured.
    public var inView: Bool

    public init(control: Control? = nil, inForm: Bool = false, opensWindow: Bool = false, downloads: Bool = false,
                sendsTo: String? = nil, inView: Bool = false) {
        self.control = control; self.inForm = inForm; self.opensWindow = opensWindow; self.downloads = downloads
        self.sendsTo = sendsTo; self.inView = inView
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

/// The person's answer on a card that offers the yes for the whole site.
public enum BrowserClickAnswer: Sendable, Equatable { case no, once, forThisAnswer }

extension BrowserElementRef {
    private func looksLike(_ other: BrowserElementRef) -> Bool {
        func plain(_ element: BrowserElementRef) -> BrowserElementRef {
            var element = element
            element.ref = ""; element.value = nil; element.facts.inView = false
            return element
        }
        return plain(self) == plain(other)
    }

    /// The element of `page` that `ref` names in `old`, when both have it: the same words and structure, and of several
    /// that look alike the one in the same place.
    public static func same(as ref: String, of old: [BrowserElementRef], in page: [BrowserElementRef]) -> BrowserElementRef? {
        guard let element = old.first(where: { $0.ref == ref }) else { return nil }
        let before = old.filter(element.looksLike), now = page.filter(element.looksLike)
        return now.count == before.count ? now[before.firstIndex { $0.ref == ref }!] : now.count == 1 ? now[0] : nil
    }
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

    /// Whether the card for this click may offer the longer yes: a click that stays on this page's site and is not one of
    /// the things that always ask. Its own effect may still be unknown; then the yes covers it this once.
    static func offers(_ element: BrowserElementRef, on page: URL) -> Bool {
        guard staysHere(element, on: page), !raises(element) else { return false }
        guard let raw = element.href, let url = web(raw, on: page) else { return true }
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

    /// A verb of acting in the path or the query: `/logout`, `/warenkorb/add/5`, `/vertrag/kuendigen`, `?vote=up`. Verbs only:
    /// `/warenkorb` and `/bestellungen` show something. What somebody searches for does nothing.
    static func acts(_ url: URL) -> Bool {
        let path = url.path(percentEncoded: false)
        let query = (url.query(percentEncoded: false) ?? "").split(separator: "&").map { $0.split(separator: "=", maxSplits: 1).map(String.init) }
        let searches: Set = ["q", "query", "search", "suche", "suchbegriff", "s", "term", "keyword", "keywords", "text"]
        let words = ([path] + query.map { pair in searches.contains(pair[0].lowercased()) ? pair[0] : pair.joined(separator: " ") }).joined(separator: " ")
        let asked = query.filter { $0.count == 2 && ["action", "aktion", "act", "cmd", "command", "op", "task", "mode"].contains($0[0].lowercased()) }.map { "/action/" + $0[1] }
        return matches(words.replacingOccurrences(of: "(\\p{Ll})(\\p{Lu})", with: "$1 $2", options: .regularExpression), [actingStems, actingWords, verbs])
            || ([path] + asked).contains { matches($0, [lastPart]) }
    }

    /// The same page of a site, in whatever spelling and with whatever query.
    static func samePath(_ a: URL, _ b: URL) -> Bool {
        func path(_ url: URL) -> String { url.path(percentEncoded: false).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
        return origin(a) != nil && origin(a) == origin(b) && path(a) == path(b)
    }

    private static let actingStems = "(kaufen|bestellen|bezahlen|abonnier|kundig|losch|entfern|verwerf|absend|abschick|abgeben|abschliess|ausfuhr|durchfuhr|"
        + "veroffentlich|akzeptier|zustimm|einwillig|erlauben|zulassen|annehm|bestatig|anmelden|abmeld|einlogg|auslogg|registrier|herunterlad|installier|"
        + "uberweisen|spenden|widerruf|storn|reservier|hinzufug|aktivier|freischalt|verlanger|abstimm|einlosen|"
        + "purchas|checkout|subscri|donat|delet|remov|submit|publish|accept|agree|consent|confirm|activat|approv|revok|logout|logoff|signout|unlink)"
    private static let actingWords = "(?<![\\p{L}\\p{N}])(buy|pay|order|add|send|share|vote|like|follow|set|save|update|erase|destroy|cancel|allow|reset|clear|apply|redeem|transfer|execute|exec|do|"
        + "register|install|senden|buchen|teilen|speichern|andern|melden|hinzu|zahlen|kaufe|jetzt)(?![\\p{L}\\p{N}])"

    /// Verbs in links and addresses beyond those above, in the form that tells somebody to do it: "beenden", not "beendet",
    /// "Beendigung" or "Sperrmüll".
    private static let verbs = "(beenden|absagen|zusagen|verschieben|umbuchen|austragen|eintragen|austreten|beitreten|einreichen|einsenden|versenden|verschicken|"
        + "zuruck(ziehen|nehmen|geben|senden|schicken|setzen|treten)|koppeln|verknupfen|verbinden|trennen|sperren|blockieren|begleichen|widersprechen|"
        + "auszahlen|einzahlen|abbuchen|abheben|aufladen|hochladen|leeren|ablehnen|abweisen|freigeben|unterschreiben|unterzeichnen|signieren|starten|"
        + "stoppen|pausieren|fortsetzen|melden|verlassen|archivieren|merken|verkaufen|bieten|ersteigern|einschalten|ausschalten|abschalten|aktualisieren|erneuern|"
        + "umbenennen|ubertragen|ubernehmen|uberschreiben|zuweisen|weiterleiten|beantworten|kommentieren|bewerten|empfehlen|entfolgen|einladen|teilnehmen|"
        + "beantragen|bewerben|anfordern|vereinbaren|genehmigen|quittieren|erledigen|umtauschen|reklamieren|"
        + "(?<![a-z0-9])(terminate|withdraw|refund|redeem|renew|upgrade|downgrade|reschedule|postpone|decline|reject|deny|unblock|ban|mute|unmute|unfollow|upvote|downvote|dislike|"
        + "enroll|unenroll|invite|rename|empty|wipe|purge|restore|revert|rollback|restart|reboot|shutdown|enable|disable|unlock|unpair|disconnect|verify|dismiss|resolve|reopen|"
        + "rebook|reserve|deposit|grant|upload|trigger|deploy|notify|snooze|assign|unassign|cancel|opt-?(in|out)))(?![a-z0-9])"
    /// Words that name a page as often as they do something: they act where a longer address ends in them, `/server/start`
    /// and not `/start` or `/de/start`.
    private static let lastPart = "/[^/]{3,}/([^/]+/)*([^/]*[-_])?(schliessen|wechseln|einstellen|umstellen|end|close|start|stop|run|report|return|archive|sign|move|change|book|rate|link|trade|sync|import|"
        + "join|leave|quit|lock|block|forward|claim|charge|merge|connect|pair|kill|launch|reply|sell|bid|pause|resume)(\\.[a-z]+)?(/[0-9]+)?/?$"

    private static let stems = "(?i)(kauf|bestell|bezahl|warenkorb|einkaufswagen|abonn|kundig|losch|entfern|verwerf|absend|abschick|abgeb|"
        + "veroffentlich|akzept|zustimm|einwillig|einverstand|erlaub|zulass|gestatt|annehm|verstanden|bestatig|anmeld|abmeld|einlogg|auslogg|registrier|herunterlad|download|"
        + "installier|uberweis|spend|widerruf|storn|reservier|purchas|checkout|subscri|unsubscri|donat|delet|remov|submit|publish|"
        + "accept|agree|consent|confirm|logout|logoff|signin|signup|signout|passwor|kennwort)"
    private static let wholeWords = "(?i)(?<![\\p{L}\\p{N}])(buy|order|pay|cart|basket|bid|book|zahlen|zahlung|kasse|abo|buchen|buchung|senden|teilen|send|share|post|"
        + "erase|destroy|cancel|allow|ok|okay|ja|yes|login|log in|log out|sign in|sign up|sign out|register|save|speichern|install|transfer|"
        + "code|tan|pin|otp|2fa|jetzt)(?![\\p{L}\\p{N}])"
}
