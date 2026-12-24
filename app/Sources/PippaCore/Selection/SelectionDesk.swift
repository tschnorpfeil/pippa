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
    /// The team whose signature the running app carries, as macOS vouches for it; `nil`: nobody's.
    func signer(_ app: FrontApp) -> String?
    func focused(in app: FrontApp) -> SelectionHandle?
    func field(_ element: SelectionHandle) -> SelectionField?
    /// How many characters its whole text has.
    func length(of element: SelectionHandle) -> Int?
    func selectedRange(in element: SelectionHandle) -> NSRange?
    func selectedText(in element: SelectionHandle) -> String?
    func text(in range: NSRange, of element: SelectionHandle) -> String?
    /// More than one font, a link or a picture stands in `range`.
    func isFormatted(_ range: NSRange, of element: SelectionHandle) -> Bool
    /// The app says that its selected text can be set.
    func takesText(_ element: SelectionHandle) -> Bool
    func select(_ range: NSRange, in element: SelectionHandle) -> Bool
    /// Puts `text` in place of the selection, as if it was typed. `false` only when the app surely did not and will not take
    /// it; one that gave no answer may still write.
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
    let around: Surroundings
    public let text: String
    /// What stood there.
    public let before: String

    /// Pictures and checks only: a real one comes from `SelectionDesk.replace`.
    public init(app: FrontApp, element: SelectionHandle, place: NSRange, text: String, before: String) {
        self.init(app: app, element: element, place: place, around: Surroundings(before: "", after: "", length: 0), text: text, before: before)
    }

    init(app: FrontApp, element: SelectionHandle, place: NSRange, around: Surroundings, text: String, before: String) {
        self.app = app; self.element = element; self.place = place; self.around = around; self.text = text; self.before = before
    }
}

/// The text next to a place and how long the whole text is: what a write there must leave alone.
struct Surroundings: Sendable, Equatable {
    var before: String
    var after: String
    var length: Int
}

/// Reads the selection once, puts a text back in its place and takes that back again. Everything here fails closed: when
/// something is not exactly as it was, nothing is changed.
public struct SelectionDesk: Sendable {
    /// Longer than this belongs in a file: a text cut short would lose its end on Replace.
    public static let limit = 8_000

    public let access: any SelectionAccess
    /// An app the person was asked about: a name alone could be anybody's.
    public struct SignedApp: Hashable, Sendable {
        public var bundleID: String, team: String
        public init(bundleID: String, team: String) { self.bundleID = bundleID; self.team = team }
    }
    /// What the person said about apps Pippa doesn't know.
    public var answers: [SignedApp: Bool]
    public init(_ access: any SelectionAccess, answers: [SignedApp: Bool] = [:]) { self.access = access; self.answers = answers }

    /// The rules first, then what the person said about this app of this team.
    private func standing(_ app: FrontApp) -> SelectionRules.Standing {
        let standing = SelectionRules.standing(bundleID: app.bundleID) { access.declares(app) }
        guard case .asks = standing, let team = access.signer(app) else { return standing }
        return answers[SignedApp(bundleID: app.bundleID, team: team)].map { $0 ? .reads : .declined } ?? .asks(team: team)
    }

    // MARK: Read

    public enum Reading: Sendable, Equatable {
        /// Nothing is selected, or the app does not say what.
        case nothing
        case needsAccess
        /// The person has not said yet whether Pippa may read selected text in this app (`SelectionRules.Standing.asks`).
        case asks(team: String?)
        case refused(SelectionRules.Block)
        /// A password field.
        case secret
        case tooLong(Int)
        case text(SelectedText)
    }

    /// The selection in `app`. `focused`: the element that had the keyboard when the shortcut was pressed. `allowed`: the
    /// person has just said yes to reading this one.
    public func read(_ app: FrontApp, focused: SelectionHandle? = nil, allowed: Bool = false) -> Reading {
        let standing = standing(app)
        switch standing {
        case .never(let block): return block == .pippa ? .nothing : .refused(block)
        case .declined: return .nothing
        case .reads, .asks: break
        }
        guard access.isAllowed else { return .needsAccess }
        guard !access.isSecureInput else { return .secret }
        guard access.isRunning(app), let element = focused ?? keyboard(in: app), let field = access.field(element) else { return .nothing }
        // What it is comes first: a password's text is not even asked for.
        guard !SelectionRules.isSecret(field) else { return .secret }
        guard SelectionRules.roles.contains(field.role) else { return .nothing }
        let range = access.selectedRange(in: element)
        // Whether anything is selected is no text: without a selection there is nothing to ask the person about.
        if case .asks(let team) = standing, !allowed { return range?.length == 0 ? .nothing : .asks(team: team) }
        if let range, range.length > Self.limit { return .tooLong(range.length) }
        guard let text = access.selectedText(in: element), text.contains(where: { !$0.isWhitespace && $0 != Self.picture }) else { return .nothing }
        guard text.utf16.count <= Self.limit else { return .tooLong(text.utf16.count) }
        let placing: SelectedText.Placing
        // A place it can't look at afterwards is none it writes to.
        if let range, range.length == text.utf16.count, access.takesText(element), access.text(in: range, of: element) == text,
           surroundings(of: range, in: element) != nil {
            placing = text.contains(Self.picture) ? .holdsPicture : .possible(formatted: access.isFormatted(range, of: element))
        } else {
            placing = .notAllowed
        }
        return .text(SelectedText(app: app, element: element, text: text, range: range, placing: placing,
                                  isSingleLine: SelectionRules.singleLine.contains(field.role)))
    }

    /// A web page nobody asked about before answers only after a moment.
    private func keyboard(in app: FrontApp) -> SelectionHandle? {
        for look in 0..<4 {
            if look > 0 { access.pause() }
            if let element = access.focused(in: app) { return element }
        }
        return nil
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
        /// Something else stands there now, or still the old text, which an app that is slow may yet change. Only the person
        /// can tell.
        case unclear
    }

    /// Only for a press on Replace.
    public func replace(_ selection: SelectedText, with text: String) -> Placing {
        guard case .possible = selection.placing, let range = selection.range else { return .notAllowed }
        guard hasKeyboard(selection.element, in: selection.app), isStill(selection, range),
              let around = surroundings(of: range, in: selection.element) else { return .changed }
        guard text != selection.text else { return .same }
        let place = NSRange(location: range.location, length: text.utf16.count)
        switch write(text, over: selection.text, at: range, around, of: selection.app, in: selection.element) {
        case .holds(let now): return .done(PlacedText(app: selection.app, element: selection.element, place: place, around: around, text: now, before: selection.text))
        case .left: return .changed
        case .refused: return .notAllowed
        case .other: return .unclear
        }
    }

    /// The same app, the same element, and exactly the same characters selected at the same place.
    private func isStill(_ selection: SelectedText, _ range: NSRange) -> Bool {
        reaches(selection.app, selection.element) && access.selectedRange(in: selection.element) == range
            && access.selectedText(in: selection.element) == selection.text
    }

    private func reaches(_ app: FrontApp, _ element: SelectionHandle) -> Bool {
        guard access.isAllowed, !access.isSecureInput, access.isRunning(app), let field = access.field(element) else { return false }
        // Not taken back since. An app that is asked about each time gave this selection only after a yes.
        switch standing(app) {
        case .reads, .asks: break
        case .declined, .never: return false
        }
        return !SelectionRules.isSecret(field) && SelectionRules.roles.contains(field.role)
    }

    /// The element has the keyboard in its app: the person has not gone on to another window or field. Right after the
    /// island gave the keyboard back, the app needs a moment to say so.
    private func hasKeyboard(_ element: SelectionHandle, in app: FrontApp) -> Bool {
        for look in 0..<8 {
            if look > 0 { access.pause() }
            if access.focused(in: app) == element { return true }
        }
        return false
    }

    // MARK: Writing

    private static let near = 200

    private func surroundings(of place: NSRange, in element: SelectionHandle) -> Surroundings? {
        guard let length = access.length(of: element), NSMaxRange(place) <= length else { return nil }
        func text(from start: Int, to end: Int) -> String? {
            start == end ? "" : access.text(in: NSRange(location: start, length: end - start), of: element)
        }
        guard let before = text(from: max(0, place.location - Self.near), to: place.location),
              let after = text(from: NSMaxRange(place), to: min(length, NSMaxRange(place) + Self.near)) else { return nil }
        return Surroundings(before: before, after: after, length: length)
    }

    private enum Written {
        case holds(String)
        /// The person went to another window or field at the last moment: nothing was written.
        case left
        /// The app said no, and every character is as it was.
        case refused
        case other
    }

    /// The only place that changes a text. `old` is selected at `place`. Looks until `new` stands there and nothing before,
    /// after or anywhere else came or went; some apps change it a moment later.
    private func write(_ new: String, over old: String, at place: NSRange, _ around: Surroundings, of app: FrontApp, in element: SelectionHandle) -> Written {
        guard access.focused(in: app) == element else { return .left }
        let taken = access.insert(new, into: element)
        let there = NSRange(location: place.location, length: new.utf16.count)
        var grown = around
        grown.length += there.length - place.length
        func isUntouched() -> Bool { access.text(in: place, of: element) == old && surroundings(of: place, in: element) == around }
        for look in 0..<8 {
            if look > 0 { access.pause() }
            if !isUntouched(), let now = access.text(in: there, of: element), Self.alike(now, new), surroundings(of: there, in: element) == grown { return .holds(now) }
        }
        return !taken && isUntouched() ? .refused : .other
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
        /// The text stands in a window or field that doesn't have the keyboard: nothing was done, and it can be tried again.
        case elsewhere
        /// The app was closed since, or the window: nothing can be put back there.
        case gone
        case unclear
    }

    /// Puts the old text back, only while exactly what Pippa wrote still stands there, between the same words, in the field
    /// the person is in.
    public func undo(_ placed: PlacedText) -> Undoing {
        let element = placed.element, old = NSRange(location: placed.place.location, length: placed.before.utf16.count)
        if access.isAllowed, !access.isRunning(placed.app) || access.field(element) == nil { return .gone }
        guard reaches(placed.app, element) else { return .changed }
        func stands(_ text: String, at place: NSRange) -> Surroundings? {
            guard access.text(in: place, of: element) == text, let around = surroundings(of: place, in: element),
                  around.before == placed.around.before, around.after == placed.around.after else { return nil }
            return around
        }
        guard let around = stands(placed.text, at: placed.place) else { return stands(placed.before, at: old) != nil ? .alreadyBack : .changed }
        guard hasKeyboard(element, in: placed.app) else { return .elsewhere }
        func isSelected() -> Bool { access.selectedRange(in: element) == placed.place && access.selectedText(in: element) == placed.text }
        guard access.select(placed.place, in: element) else { return .changed }
        for _ in 0..<4 where !isSelected() { access.pause() }
        guard isSelected() else { return .changed }
        switch write(placed.before, over: placed.text, at: placed.place, around, of: placed.app, in: element) {
        case .holds: return .done
        case .left: return .elsewhere
        case .refused, .other: return .unclear
        }
    }
}
