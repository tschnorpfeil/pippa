import Foundation

/// Text from another app, made harmless before anyone reads it.
public enum AppUseText {
    /// Longest name on a card, in a result and beside the frame.
    static let nameLimit = 80

    /// One line without control characters, invisible characters or marks that turn the reading direction, so a name
    /// cannot forge a second line on the card or show itself backwards.
    public static func line(_ text: String, _ limit: Int = .max) -> String {
        var out = ""
        var space = false
        for scalar in text.unicodeScalars {
            if scalar.properties.isWhitespace || CharacterSet.newlines.contains(scalar) || scalar == "\t" { space = !out.isEmpty; continue }
            switch scalar.properties.generalCategory {
            case .control, .format, .privateUse, .surrogate, .unassigned, .lineSeparator, .paragraphSeparator: continue
            default: break
            }
            if space { out.append(" "); space = false }
            out.unicodeScalars.append(scalar)
        }
        return cut(out, limit)
    }

    static func cut(_ text: String, _ limit: Int) -> String {
        text.count > limit ? String(text.prefix(max(1, limit - 1))) + "…" : text
    }

    /// Only what the card can show: no control characters besides line breaks and tabs, nothing that turns the reading direction.
    static func isTypable(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { scalar in
            switch scalar.properties.generalCategory {
            case .control: ["\n", "\t", "\r"].contains(scalar)
            // Joiners belong to emoji and several scripts.
            case .format: scalar.value == 0x200D || scalar.value == 0x200C || scalar.value == 0xAD
            case .privateUse, .surrogate, .unassigned: false
            default: true
            }
        }
    }

    /// The text of a step on the card: complete, with its line breaks as signs, so it cannot start a line of its own.
    static func shown(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map { line(String($0)) }.joined(separator: " ⏎ ")
    }

    /// Lower case without accents, for comparing names.
    static func folded(_ text: String) -> String {
        line(text).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    /// Letters and digits only: "DE89 3704-0044" and "de8937040044" are the same.
    static func essence(_ text: String) -> [Unicode.Scalar] {
        folded(text).unicodeScalars.filter { $0.properties.isAlphabetic || $0.properties.numericType != nil }
    }
}

// MARK: - The seam for the Vault

/// Where the text of a `set` step goes.
public struct AppUseDestination: Sendable, Equatable {
    public var app: AppUseApp
    public var window: String
    /// The field's name as the app gives it: data, not a fact.
    public var field: String

    public init(app: AppUseApp, window: String, field: String) { self.app = app; self.window = window; self.field = field }
}

/// **The one place where the text of a set-text step is resolved** (`PippaMCPHost.appUseText`).
///
/// The tool calls `inspect` before the person is asked and `resolve` after the yes, right before the text is set.
/// A resolver that returns a value from `resolve` for a text it called `.secret` needs nothing else to keep it from
/// coming back: the tool hands it to `AppUseSecrets` before it is set, and every later look at any app goes through that.
/// A `.secret` text asks every time, and the card, the journal, results and logs only ever hold the text as the AI wrote it.
public protocol AppUseTextResolving: Sendable {
    /// Decided from the text alone, without the value.
    func inspect(_ text: String) -> AppUseTextKind
    /// Only called after `.secret`. `nil`: not released (no fingerprint, wrong place): nothing is set.
    func resolve(_ text: String, for destination: AppUseDestination) async -> String?
}

public enum AppUseTextKind: Sendable, Equatable {
    case plain
    /// Stands for something the AI must never see.
    case secret
    /// `tell`: one sentence for the person.
    case refused(tell: String)
}

/// Until the Vault takes over the seam: ordinary text passes, a Vault placeholder is refused.
public struct PlainAppUseText: AppUseTextResolving {
    public init() {}
    /// `{{vault:IBAN}}` in any spelling, also half written: it must never be typed as it stands.
    public static func namesVault(_ text: String) -> Bool {
        AppUseText.folded(text).range(of: #"\{\s*\{\s*vault\b|vault\s*:[^{}]*\}\s*\}"#, options: .regularExpression) != nil
    }
    public func inspect(_ text: String) -> AppUseTextKind {
        Self.namesVault(text) ? .refused(tell: L("Pippa can’t fill in saved details in other apps yet. Please fill in this field yourself.", table: "Computer")) : .plain
    }
    public func resolve(_ text: String, for destination: AppUseDestination) async -> String? { nil }
}

/// Values Pippa filled in without the AI knowing them. While she runs, nothing she reads from an app carries them back:
/// not the field itself, and not the value elsewhere, however it is spaced, grouped or cased, also when several
/// elements hold it together.
public final class AppUseSecrets: @unchecked Sendable {
    /// Shorter values turn up by chance, so they cannot be taken out reliably.
    static let shortest = 4
    public static let mask = "[hidden]"

    private let lock = NSLock()
    private var values: Set<[UInt32]> = []
    private var fields: Set<AppHandle> = []

    public init() {}

    /// `false`: this value could not be kept from coming back, so it must not be set.
    func remember(_ value: String, in field: AppHandle) -> Bool {
        let essence = AppUseText.essence(value).map(\.value)
        guard essence.count >= Self.shortest else { return false }
        lock.withLock { values.insert(essence); fields.insert(field) }
        return true
    }

    /// `view` without any remembered value.
    func cleaned(_ view: AppWindowView) -> AppWindowView {
        let (values, fields) = lock.withLock { (self.values, self.fields) }
        guard !values.isEmpty else { return view }
        var view = view
        // Every text in reading order, so a value split over several elements is found too.
        var texts = [view.title] + view.menus
        for item in view.items {
            switch item {
            case .text(let text): texts.append(text)
            case .element(let element): texts += [element.name, element.value ?? ""]
            }
        }
        let clean = Self.masked(texts, values)
        view.title = clean[0]
        view.menus = Array(clean[1..<(1 + view.menus.count)])
        var next = 1 + view.menus.count
        view.items = view.items.map { item in
            switch item {
            case .text:
                next += 1
                return .text(clean[next - 1])
            case .element(var element):
                element.name = clean[next]
                if element.value != nil { element.value = fields.contains(element.handle) ? Self.mask : clean[next + 1] }
                next += 2
                return .element(element)
            }
        }
        return view
    }

    func cleaned(_ element: AppElement) -> AppElement {
        let (values, fields) = lock.withLock { (self.values, self.fields) }
        var element = element
        element.name = Self.masked([element.name], values)[0]
        if let value = element.value { element.value = fields.contains(element.handle) ? Self.mask : Self.masked([value], values)[0] }
        return element
    }

    func cleaned(_ texts: [String]) -> [String] { Self.masked(texts, lock.withLock { values }) }

    /// Any text that holds a part of a remembered value becomes `mask`. The whole text goes, not only the value: what
    /// stands around it could give it away.
    private static func masked(_ texts: [String], _ values: Set<[UInt32]>) -> [String] {
        guard !values.isEmpty else { return texts }
        var stream: [UInt32] = [], owners: [Int] = []
        for (index, text) in texts.enumerated() {
            for scalar in AppUseText.essence(text) { stream.append(scalar.value); owners.append(index) }
        }
        var hit: Set<Int> = []
        for value in values where value.count <= stream.count {
            for start in 0...(stream.count - value.count) where stream[start] == value[0] && stream[start..<(start + value.count)].elementsEqual(value) {
                hit.formUnion(owners[start..<(start + value.count)])
            }
        }
        return texts.enumerated().map { hit.contains($0.offset) ? mask : $0.element }
    }
}
