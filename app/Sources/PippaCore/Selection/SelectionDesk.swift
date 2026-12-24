import Foundation

/// One element of another app, kept only to ask the very same one again later.
public struct SelectionHandle: Hashable, @unchecked Sendable {
    let base: AnyHashable
    public init(_ base: AnyHashable) { self.base = base }
}

/// What kind of element it is. Holds nothing the person wrote.
public struct SelectionField: Sendable, Equatable {
    public var role: String
    public var subrole: String?
    /// Title, description, placeholder and help: only for telling a password field.
    public var names: [String]
    /// The app says that its content is protected.
    public var isProtected: Bool
    public init(role: String, subrole: String? = nil, names: [String] = [], isProtected: Bool = false) {
        self.role = role; self.subrole = subrole; self.names = names; self.isProtected = isProtected
    }
}

/// The few questions Pippa asks another app about its selected text, and the only two things she may do there. The real
/// one is Accessibility (`SystemSelectionAccess`); checks use an invented app.
public protocol SelectionAccess: Sendable {
    /// macOS lets Pippa use Accessibility. Never asks for it.
    var isAllowed: Bool { get }
    /// Somewhere on this Mac a password field or secure keyboard entry is active.
    var isSecureInput: Bool { get }
    /// Still that app in that process.
    func isRunning(_ app: FrontApp) -> Bool
    func declares(_ app: FrontApp) -> SelectionRules.Block?
    func focused(in app: FrontApp) -> SelectionHandle?
    func field(_ element: SelectionHandle) -> SelectionField?
    func selectedRange(in element: SelectionHandle) -> NSRange?
    func selectedText(in element: SelectionHandle) -> String?
    func text(in range: NSRange, of element: SelectionHandle) -> String?
    /// More than one font, a link or a picture stands in `range`.
    func isFormatted(_ range: NSRange, of element: SelectionHandle) -> Bool
    /// The app says that its selected text can be set.
    func takesText(_ element: SelectionHandle) -> Bool
    func select(_ range: NSRange, in element: SelectionHandle) -> Bool
    /// Puts `text` in place of the selection, as if it was typed. `true`: the app did not refuse.
    func insert(_ text: String, into element: SelectionHandle) -> Bool
    /// A moment for the app to catch up, between two looks.
    func pause()
}

/// The text the person had selected when they pressed the shortcut, and where it stands.
public struct SelectedText: Sendable, Equatable {
    public enum Placing: Sendable, Equatable {
        /// `formatted`: links, bold words or the like go; the new text is plain.
        case possible(formatted: Bool)
        /// The app does not let others change this text, or does not say where it stands.
        case notAllowed
        /// A picture or an attachment stands in it, and would be lost.
        case holdsPicture
    }

    public let app: FrontApp
    let element: SelectionHandle
    /// Exactly as the app gave it.
    public let text: String
    let range: NSRange?
    public let placing: Placing
    /// It stands in a field with one line.
    public let isSingleLine: Bool

    public init(app: FrontApp, element: SelectionHandle, text: String, range: NSRange?, placing: Placing, isSingleLine: Bool = false) {
        self.app = app; self.element = element; self.text = text; self.range = range; self.placing = placing; self.isSingleLine = isSingleLine
    }

    /// Its first words on one line, for the chip.
    public func firstWords(_ limit: Int = 60) -> String {
        let line = RoutineText.cleanLine(text, fallback: "", limit: limit + 1)
        return line.count > limit ? String(line.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…" : line
    }

    public var words: Int {
        var count = 0
        text.enumerateSubstrings(in: text.startIndex..., options: [.byWords, .substringNotRequired]) { _, _, _, _ in count += 1 }
        return count
    }
}

/// What a press on Replace changed, for Pippa's own Undo. In memory only.
public struct PlacedText: Sendable, Equatable {
    public let app: FrontApp
    let element: SelectionHandle
    let place: NSRange
    public let text: String
    /// What stood there.
    public let before: String

    /// Pictures and checks only: a real one comes from `SelectionDesk.replace`.
    public init(app: FrontApp, element: SelectionHandle, place: NSRange, text: String, before: String) {
        self.app = app; self.element = element; self.place = place; self.text = text; self.before = before
    }
}

/// Reads the selection once, puts a text back in its place and takes that back again. Everything here fails closed: when
/// something is not exactly as it was, nothing is changed.
public struct SelectionDesk: Sendable {
    /// Longer than this belongs in a file: a text cut short would lose its end on Replace.
    public static let limit = 8_000

    public let access: any SelectionAccess
    public init(_ access: any SelectionAccess) { self.access = access }

    // MARK: Read

    public enum Reading: Sendable, Equatable {
        /// Nothing is selected, or the app does not say what.
        case nothing
        case needsAccess
        case refused(SelectionRules.Block)
        /// A password field.
        case secret
        case tooLong(Int)
        case text(SelectedText)
    }

    /// The selection in `app`. `focused`: the element that had the keyboard when the shortcut was pressed.
    public func read(_ app: FrontApp, focused: SelectionHandle? = nil) -> Reading {
        if let block = SelectionRules.block(bundleID: app.bundleID, declares: access.declares(app)) { return block == .pippa ? .nothing : .refused(block) }
        guard access.isAllowed else { return .needsAccess }
        guard !access.isSecureInput else { return .secret }
        guard access.isRunning(app), let element = focused ?? access.focused(in: app), let field = access.field(element) else { return .nothing }
        // What it is comes first: a password's text is not even asked for.
        guard !SelectionRules.isSecret(field) else { return .secret }
        guard SelectionRules.roles.contains(field.role) else { return .nothing }
        let range = access.selectedRange(in: element)
        if let range, range.length > Self.limit { return .tooLong(range.length) }
        guard let text = access.selectedText(in: element), text.contains(where: { !$0.isWhitespace && $0 != Self.picture }) else { return .nothing }
        guard text.utf16.count <= Self.limit else { return .tooLong(text.utf16.count) }
        let placing: SelectedText.Placing
        if let range, range.length == text.utf16.count, access.takesText(element), access.text(in: range, of: element) == text {
            placing = text.contains(Self.picture) ? .holdsPicture : .possible(formatted: access.isFormatted(range, of: element))
        } else {
            placing = .notAllowed
        }
        return .text(SelectedText(app: app, element: element, text: text, range: range, placing: placing,
                                  isSingleLine: SelectionRules.singleLine.contains(field.role)))
    }

    /// Stands for a picture or a file inside text.
    private static let picture: Character = "\u{FFFC}"

    // MARK: Replace

    public enum Placing: Sendable, Equatable {
        case done(PlacedText)
        /// The text is already exactly this.
        case same
        /// Another app, another field, another selection, or the text was changed: nothing was done.
        case changed
        case notAllowed
        /// The app took it without a word and left the text as it was.
        case ignored
        /// Something else stands there now. Whether it is right, only the person can tell.
        case unclear
    }

    /// Only for a press on Replace.
    public func replace(_ selection: SelectedText, with text: String) -> Placing {
        guard case .possible = selection.placing, let range = selection.range else { return .notAllowed }
        guard isStill(selection, range) else { return .changed }
        guard text != selection.text else { return .same }
        guard access.takesText(selection.element) else { return .notAllowed }
        let place = NSRange(location: range.location, length: text.utf16.count)
        let taken = access.insert(text, into: selection.element)
        switch settle(place, holds: text, in: selection.element, before: { isStill(selection, range) }) {
        case .holds(let now): return .done(PlacedText(app: selection.app, element: selection.element, place: place, text: now, before: selection.text))
        case .before: return taken ? .ignored : .notAllowed
        case .other: return .unclear
        }
    }

    /// The same app, the same element, and exactly the same characters selected at the same place.
    private func isStill(_ selection: SelectedText, _ range: NSRange) -> Bool {
        reaches(selection.app, selection.element) && access.selectedRange(in: selection.element) == range
            && access.selectedText(in: selection.element) == selection.text
    }

    private func reaches(_ app: FrontApp, _ element: SelectionHandle) -> Bool {
        guard access.isAllowed, !access.isSecureInput, access.isRunning(app),
              SelectionRules.block(bundleID: app.bundleID, declares: access.declares(app)) == nil,
              let field = access.field(element) else { return false }
        return !SelectionRules.isSecret(field) && SelectionRules.roles.contains(field.role)
    }

    private enum Settled { case holds(String), before, other }

    /// Looks until the new text stands there. Some apps change it a moment later.
    private func settle(_ place: NSRange, holds text: String, in element: SelectionHandle, before: () -> Bool) -> Settled {
        for look in 0..<8 {
            if look > 0 { access.pause() }
            if let now = access.text(in: place, of: element), Self.alike(now, text), !before() { return .holds(now) }
        }
        return before() ? .before : .other
    }

    /// The same text, whatever the app made of its quotation marks, dashes and line breaks.
    static func alike(_ one: String, _ other: String) -> Bool {
        func plain(_ text: String) -> String {
            String(text.replacingOccurrences(of: "\r\n", with: "\n").map { sign -> Character in
                switch sign {
                case "“", "”", "„", "«", "»": "\""
                case "‘", "’", "‚": "'"
                case "–", "—": "-"
                case "\u{A0}", "\u{202F}": " "
                case "\r", "\u{2028}", "\u{2029}": "\n"
                default: sign
                }
            })
        }
        return one == other || plain(one) == plain(other)
    }

    // MARK: Undo

    public enum Undoing: Sendable, Equatable {
        case done
        /// The person took it back in the app already.
        case alreadyBack
        /// The text was changed since: it stays.
        case changed
        case unclear
    }

    /// Puts the old text back, only while exactly what Pippa wrote still stands there.
    public func undo(_ placed: PlacedText) -> Undoing {
        let old = NSRange(location: placed.place.location, length: placed.before.utf16.count)
        guard reaches(placed.app, placed.element) else { return .changed }
        guard access.text(in: placed.place, of: placed.element) == placed.text else {
            return access.text(in: old, of: placed.element) == placed.before ? .alreadyBack : .changed
        }
        func isStill() -> Bool {
            access.selectedRange(in: placed.element) == placed.place && access.selectedText(in: placed.element) == placed.text
        }
        guard access.select(placed.place, in: placed.element) else { return .changed }
        for _ in 0..<4 where !isStill() { access.pause() }
        guard isStill() else { return .changed }
        _ = access.insert(placed.before, into: placed.element)
        if case .holds = settle(old, holds: placed.before, in: placed.element, before: isStill) { return .done }
        return .unclear
    }
}
