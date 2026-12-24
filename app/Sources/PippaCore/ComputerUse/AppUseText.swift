import Foundation

/// Text from another app, made harmless before anyone reads it.
public enum AppUseText {
    /// Longest name on a card, in a result and beside the frame.
    static let nameLimit = 80

    /// Takes up no space on the card, so nobody sees it: joiners, fillers, variation selectors, tags, an empty braille cell.
    static func isInvisible(_ scalar: Unicode.Scalar) -> Bool { scalar.properties.isDefaultIgnorableCodePoint || scalar.value == 0x2800 }

    /// One line without control characters, invisible characters or marks that turn the reading direction, so a name
    /// cannot forge a second line on the card, show itself backwards or look empty without being it.
    public static func line(_ text: String, _ limit: Int = .max) -> String {
        var out = ""
        var space = false
        for scalar in text.unicodeScalars {
            if scalar.properties.isWhitespace || CharacterSet.newlines.contains(scalar) || scalar == "\t" { space = !out.isEmpty; continue }
            switch scalar.properties.generalCategory {
            case .control, .format, .privateUse, .surrogate, .unassigned, .lineSeparator, .paragraphSeparator: continue
            default: if isInvisible(scalar) { continue }
            }
            if space { out.append(" "); space = false }
            out.unicodeScalars.append(scalar)
        }
        return cut(out, limit)
    }

    static func cut(_ text: String, _ limit: Int) -> String {
        text.count > limit ? String(text.prefix(max(1, limit - 1))) + "…" : text
    }

    /// Only what the card can show, all of it: no control characters besides line breaks and tabs, nothing invisible and
    /// nothing that turns the reading direction. A joiner or variation selector counts only where it belongs: one inside an
    /// emoji, or one between two letters of a script that needs it. Accents pile up at most as high as real writing does.
    static func isTypable(_ text: String) -> Bool {
        /// Digits count as emoji in Unicode, but nothing is joined to them.
        func isPicture(_ scalar: Unicode.Scalar) -> Bool { scalar.properties.isEmoji && scalar.value > 0xFF }
        let scalars = Array(text.unicodeScalars)
        var marks = 0
        for (index, scalar) in scalars.enumerated() {
            let before = index > 0 ? scalars[index - 1] : nil, after = index + 1 < scalars.count ? scalars[index + 1] : nil
            switch scalar.value {
            case 0xFE0E, 0xFE0F: guard let before, isPicture(before) else { return false }; continue
            case 0x200D, 0x200C:
                guard let before, let after else { return false }
                let emoji = scalar.value == 0x200D && (isPicture(before) || before.value == 0xFE0F) && isPicture(after)
                // Arabic, Persian, Urdu and the scripts of India and Sri Lanka.
                guard emoji || [before, after].allSatisfy({ (0x0600...0x0DFF).contains($0.value) }) else { return false }
                continue
            default: break
            }
            switch scalar.properties.generalCategory {
            case .control: guard ["\n", "\t", "\r"].contains(scalar) else { return false }
            case .format, .privateUse, .surrogate, .unassigned, .lineSeparator, .paragraphSeparator: return false
            case .nonspacingMark, .enclosingMark: marks += 1; guard marks <= 4 else { return false }; if isInvisible(scalar) { return false }; continue
            default: if isInvisible(scalar) { return false }
            }
            marks = 0
        }
        return true
    }

    /// The text of a step on the card: exactly what is typed. Line breaks, tabs and spaces nobody would notice stand there
    /// as signs, so a text cannot start a line of its own or hide something behind a gap.
    static func shown(_ text: String) -> String {
        var out = ""
        let signs = Array(text.replacingOccurrences(of: "\r\n", with: "\n"))
        for (index, sign) in signs.enumerated() {
            let edge = index == 0 || index == signs.count - 1 || signs[index - 1].isWhitespace || signs[index + 1].isWhitespace
            out += sign.isNewline ? " ⏎ " : sign == "\t" ? "⇥" : sign.isWhitespace && (edge || sign != " ") ? "␣" : String(sign)
        }
        return out
    }

    /// Lower case without accents, for comparing names.
    static func folded(_ text: String) -> String {
        line(text).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

}

// MARK: - The seam for the Vault

/// Where the text of a `set` step goes.
public struct AppUseDestination: Sendable, Equatable {
    public var app: AppUseApp
    public var window: String
    /// The field as the card names it, with the row beside it. The app's own words: data, not a fact.
    public var field: String
    /// What stands in a search field ends up in histories.
    public var isSearch: Bool
    public var isSingleLine: Bool

    public init(app: AppUseApp, window: String, field: String, isSearch: Bool = false, isSingleLine: Bool = true) {
        self.app = app; self.window = window; self.field = field; self.isSearch = isSearch; self.isSingleLine = isSingleLine
    }
}

/// **The one place where the text of a set-text step is resolved, and the one redaction of what comes back**
/// (`PippaMCPHost.appUseText`). The Vault takes both over; its own cards, its unlock and its `clean(_:from:surface:)`
/// stay what they are:
///
///     struct VaultAppUseText: AppUseTextResolving {
///         let vault: VaultResolver, confirm: VaultResolver.Confirm?
///         func inspect(_ text: String) -> AppUseTextKind { VaultResolver.mentions(text) ? .secret : .plain }
///         func resolve(_ text: String, for place: AppUseDestination, turn: UUID?, isLive: @escaping @Sendable () -> Bool) async -> Result<String, AppUseRefusal> {
///             let field = VaultField(name: place.field, text: text, role: place.isSearch ? .search : .text, singleLine: place.isSingleLine)
///             return await vault.resolve([field], to: .init(.app(bundleID: place.app.bundleID, name: place.app.name)), turn: turn, isLive: isLive, confirm: confirm)
///                 .map { $0.texts[0] }.mapError { AppUseRefusal(status: $0.status, tell: $0.tell, error: $0.error) }
///         }
///         func clean(_ texts: [String], from app: AppUseApp) async -> [String]? {
///             await vault.clean(texts, from: .app(bundleID: app.bundleID, name: app.name))
///         }
///     }
///
/// `front_read` then needs nothing here: the Vault cleans its result for the same app.
public protocol AppUseTextResolving: Sendable {
    /// Decided from the text alone, without the value.
    func inspect(_ text: String) -> AppUseTextKind
    /// Only for `.secret`, instead of the step's own card: asks the person itself, every time, and returns what is typed.
    /// The value is known to `clean` before this returns, so no look can bring it back.
    func resolve(_ text: String, for destination: AppUseDestination, turn: UUID?, isLive: @escaping @Sendable () -> Bool) async -> Result<String, AppUseRefusal>
    /// Every text read from an app, in reading order, before the AI, a card, the conversation, the journal or a log gets
    /// any of it: as many texts, in the same order. `nil`: they can't be cleaned, so nothing of them is passed on.
    func clean(_ texts: [String], from app: AppUseApp) async -> [String]?
}

public enum AppUseTextKind: Sendable, Equatable {
    case plain
    /// Stands for something the AI must never see.
    case secret
    /// `tell`: one sentence for the person.
    case refused(tell: String)
}

/// Why nothing was filled in. `status` is one of the statuses every tool reports.
public struct AppUseRefusal: Error, Sendable, Equatable {
    public var status: String
    public var tell: String?
    public var error: String?
    public init(status: String, tell: String? = nil, error: String? = nil) { self.status = status; self.tell = tell; self.error = error }
}

/// Until the Vault takes over the seam: ordinary text passes and a placeholder is refused, so there is nothing to clean.
public struct PlainAppUseText: AppUseTextResolving {
    public init() {}
    /// `{{vault:IBAN}}` in any spelling, also half written: it must never be typed as it stands.
    public static func namesVault(_ text: String) -> Bool {
        AppUseText.folded(text).range(of: #"\{\s*\{\s*vault\b|vault\s*:[^{}]*\}\s*\}"#, options: .regularExpression) != nil
    }
    public func inspect(_ text: String) -> AppUseTextKind {
        Self.namesVault(text) ? .refused(tell: L("Pippa can’t fill in saved details in other apps yet. Please fill in this field yourself.", table: "Computer")) : .plain
    }
    public func resolve(_ text: String, for destination: AppUseDestination, turn: UUID?, isLive: @escaping @Sendable () -> Bool) async -> Result<String, AppUseRefusal> {
        .failure(AppUseRefusal(status: "blocked"))
    }
    public func clean(_ texts: [String], from app: AppUseApp) async -> [String]? { texts }
}
