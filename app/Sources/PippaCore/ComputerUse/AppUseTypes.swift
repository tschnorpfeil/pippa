import CoreGraphics
import Foundation

// Pippa works in ordinary Mac apps (`app_use`, MCP/PippaMCPAppUse.swift), one visible step at a time.
//
// The parts:
// - AppUseWalk: the bounded list of a window's elements, from raw accessibility facts. Pure.
// - AppUseRules: which apps she never touches, which steps ask every time. Pure.
// - AppUseText: names from other apps made harmless, and the place where the text of a step is resolved (Vault).
// - AppUseSession: what was seen and allowed in one answer.
// - AppOperating: the thin layer to macOS (SystemAppOperator). Checks use an invented app (DemoAppOperator).
//
// Everything an app hands over (names, values, titles, even roles) is data from a stranger.

/// A running app. Name and identifier come from macOS, never from the app's window.
public struct AppUseApp: Sendable, Hashable {
    public var name: String
    /// Empty when the app has none: such an app cannot be checked against the list, so it is never used.
    public var bundleID: String
    public var pid: pid_t
    /// What its bundle says it is, for an app no list knows (`AppUseRules.declared`): a browser, a terminal …
    public var declares: AppUseRules.Block?

    public init(name: String, bundleID: String, pid: pid_t, declares: AppUseRules.Block? = nil) {
        self.name = name; self.bundleID = bundleID; self.pid = pid; self.declares = declares
    }

    /// What a permission belongs to: this app in this run of it. A restarted or replaced app asks again.
    var identity: String { "\(bundleID.lowercased())#\(pid)" }
}

/// One element of another app, comparable but opaque: an `AXUIElement` in the real layer, a number in checks.
public struct AppHandle: Hashable, @unchecked Sendable {
    let base: AnyHashable
    public init(_ base: AnyHashable) { self.base = base }
}

/// What a step does. Each one is an action or attribute of the element itself, never a click at a point.
public enum AppStepKind: String, Sendable, CaseIterable {
    case press, set, pick, scroll, key
}

/// The closed list of keys. None of them types a character, and none deletes.
public enum AppKey: String, Sendable, CaseIterable {
    case `return`, tab, escape, up, down, left, right
}

public enum AppStep: Sendable, Equatable {
    /// The element's own press action, or selecting a row or cell that has none.
    case press
    /// Replaces the text of a field.
    case set(String)
    /// An option of a pop-up, or a path in the menu bar (`["File", "Export To", "PDF…"]`).
    case pick([String])
    case scroll(down: Bool)
    case key(AppKey)

    public var kind: AppStepKind {
        switch self {
        case .press: .press
        case .set: .set
        case .pick: .pick
        case .scroll: .scroll
        case .key: .key
        }
    }
}

/// What the person and the AI call an element. Pippa's own words, from the role macOS reports.
public enum AppRole: String, Sendable {
    case button, checkBox = "check box", radioButton = "radio button", tab, popUp = "pop-up", menuButton = "menu button"
    case comboBox = "combo box", textField = "text field", searchField = "search field", textArea = "text area"
    case passwordField = "password field", link, row, cell, slider, table, list, scrollArea = "scroll area"
    case disclosure = "disclosure triangle", menuBar = "menu bar", control

    var isText: Bool { [.comboBox, .textField, .searchField, .textArea].contains(self) }

    /// For the card and the frame: "Button", "Text field".
    public var title: String {
        switch self {
        case .button: L("Button", table: "Computer")
        case .checkBox: L("Checkbox", table: "Computer")
        case .radioButton: L("Option", table: "Computer")
        case .tab: L("Tab", table: "Computer")
        case .popUp: L("Pop-up menu", table: "Computer")
        case .menuButton: L("Menu button", table: "Computer")
        case .comboBox, .textField: L("Text field", table: "Computer")
        case .searchField: L("Search field", table: "Computer")
        case .textArea: L("Text area", table: "Computer")
        case .passwordField: L("Password field", table: "Computer")
        case .link: L("Link", table: "Computer")
        case .row: L("Row", table: "Computer")
        case .cell: L("Cell", table: "Computer")
        case .slider: L("Slider", table: "Computer")
        case .table: L("Table", table: "Computer")
        case .list: L("List", table: "Computer")
        case .scrollArea: L("Scroll area", table: "Computer")
        case .disclosure: L("Disclosure triangle", table: "Computer")
        case .menuBar: L("Menu bar", table: "Computer")
        case .control: L("Control", table: "Computer")
        }
    }
}

/// Row and column in a table, from 1.
public struct AppPlace: Sendable, Equatable {
    public var row: Int
    public var column: Int?
    public init(row: Int, column: Int? = nil) { self.row = row; self.column = column }
    /// For the AI.
    var text: String { column.map { "row \(row), column \($0)" } ?? "row \(row)" }
    /// For the card.
    public var title: String { column.map { L("row %lld, column %lld", table: "Computer", row, $0) } ?? L("row %lld", table: "Computer", row) }
}

/// One element Pippa can name or use, as it was when she looked.
public struct AppElement: Sendable, Equatable {
    public var handle: AppHandle
    public var role: AppRole
    /// One harmless line (`AppUseText.line`), empty when the app gives none. Never trusted: a button may say anything.
    public var name: String
    /// What stands beside it: its row in a table, or the texts of the small group around it. Empty when it stands alone.
    public var near: String
    /// Never read for password fields. For a table or list: the rows that are selected.
    public var value: String?
    /// The whole value as it was, compared before a step; never shown.
    public var fingerprint: Int?
    /// Where it sits in a table.
    public var place: AppPlace?
    /// Host of a link that leaves the app.
    public var opens: String?
    public var can: Set<AppStepKind>
    public var enabled: Bool
    public var focused: Bool
    public var selected: Bool
    /// In a dialog, a sheet or an alert.
    public var inDialog: Bool
    /// The window's or sheet's default button: Return presses it.
    public var isDefault: Bool
    /// `press` only selects it (a row or cell without an action of its own).
    public var selects: Bool
    /// On screen, from the top left of the main display, as Accessibility counts.
    public var frame: CGRect?

    public init(handle: AppHandle, role: AppRole, name: String, near: String = "", value: String? = nil, fingerprint: Int? = nil, place: AppPlace? = nil,
                opens: String? = nil, can: Set<AppStepKind> = [], enabled: Bool = true, focused: Bool = false, selected: Bool = false,
                inDialog: Bool = false, isDefault: Bool = false, selects: Bool = false, frame: CGRect? = nil) {
        self.handle = handle; self.role = role; self.name = name; self.near = near; self.value = value; self.fingerprint = fingerprint
        self.place = place; self.opens = opens; self.can = can; self.enabled = enabled; self.focused = focused
        self.selected = selected; self.inDialog = inDialog; self.isDefault = isDefault; self.selects = selects; self.frame = frame
    }

    /// Its name, or for a cell and the field in it the place in the table: that tells the person as much. Empty: neither.
    var called: String {
        name.isEmpty && place?.column != nil && (role == .cell || role.isText) ? place?.title ?? "" : name
    }
}

/// One window (or the sheet in front of it) in reading order: elements, and the plain texts between them.
public struct AppWindowView: Sendable, Equatable {
    public enum Item: Sendable, Equatable {
        case element(AppElement)
        case text(String)
    }
    public var app: AppUseApp
    public var window: AppHandle
    public var title: String
    public var items: [Item]
    /// The app's menus by name, without the Apple menu.
    public var menus: [String]
    /// Not everything was read: a limit or the time was used up.
    public var clipped: Bool

    public init(app: AppUseApp, window: AppHandle, title: String, items: [Item], menus: [String] = [], clipped: Bool = false) {
        self.app = app; self.window = window; self.title = title; self.items = items; self.menus = menus; self.clipped = clipped
    }

    public var elements: [AppElement] {
        items.compactMap { if case .element(let element) = $0 { element } else { nil } }
    }
    public var texts: [String] {
        items.compactMap { if case .text(let text) = $0 { text } else { nil } }
    }
    public var isDialog: Bool { elements.contains(where: \.inDialog) }

    /// Every text the app gave, in reading order: what `AppUseTextResolving.clean` looks through.
    var strings: [String] {
        [title] + menus + items.flatMap { item in
            switch item {
            case .text(let text): [text]
            case .element(let element): [element.near, element.name, element.value ?? "", element.opens ?? ""]
            }
        }
    }

    /// The same window with `strings` in the places of its own. `nil`: they do not fit.
    func replacing(_ strings: [String]) -> AppWindowView? {
        guard strings.count == self.strings.count else { return nil }
        var view = self, rest = strings[...]
        view.title = rest.removeFirst()
        view.menus = menus.map { _ in rest.removeFirst() }
        view.items = items.map { item in
            guard case .element(var element) = item else { return .text(rest.removeFirst()) }
            element.near = rest.removeFirst(); element.name = rest.removeFirst()
            let value = rest.removeFirst(), opens = rest.removeFirst()
            if element.value != nil { element.value = value }
            if element.opens != nil { element.opens = opens }
            return .element(element)
        }
        return view
    }
}

/// One item of the menu bar, found without opening the menu.
public struct AppMenuItem: Sendable, Equatable {
    public var handle: AppHandle
    /// The titles as the app has them now.
    public var path: [String]
    /// The command behind it as the app names it to macOS ("undo:"); empty when it doesn't.
    public var identity: String
    public var enabled: Bool
    public init(handle: AppHandle, path: [String], identity: String = "", enabled: Bool) {
        self.handle = handle; self.path = path; self.identity = identity; self.enabled = enabled
    }

    /// The same place in the menu with the same command behind it. macOS tells menu items apart by their place alone, so
    /// an app that builds its menu anew can have another command there under the same title.
    func isSame(_ other: AppMenuItem?) -> Bool { handle == other?.handle && identity == other?.identity }
}

public enum AppUseError: Error, Sendable, Equatable {
    /// The app is no longer running, or another one took its place.
    case notOpen
    case noWindow
    /// The Mac is locked or shows another person's session: nobody could see or stop a step.
    case locked
    /// The window or element is not the one that was seen.
    case stale
    /// Nothing by that name; the names that are there.
    case noSuchItem([String])
    /// The element does not offer this step.
    case unsupported
    /// The keyboard focus did not reach the element, so no key was sent.
    case notFocused
    /// `dispatched`: the app may have acted before it stopped answering.
    case failed(dispatched: Bool)
    /// Something was pressed, and what should have followed did not: nobody can say what it did.
    case unclear
    /// The person stopped her or took over right before the action, so there was none.
    case interrupted
}

/// The layer to macOS. Everything it returns is untrusted; every rule lives above it.
public protocol AppOperating: Sendable {
    /// Whether macOS lets Pippa use other apps (Accessibility). Never shows a prompt.
    func access() -> IntegrationAccess
    /// Shows the system prompt. Only after the person asked for something that needs it.
    func requestAccess() -> IntegrationAccess
    /// Apps with a Dock icon, the ones Pippa never uses included, so she can say why.
    func runningApps() async -> [AppUseApp]
    /// The window in front in `app`, or its sheet.
    func look(at app: AppUseApp) async throws -> AppWindowView
    /// The same element as it is now. Throws `notOpen` or `stale` unless app, window and element are the ones in `view`.
    func recheck(_ element: AppElement, in view: AppWindowView) async throws -> AppElement
    /// Looks up a path in the menu bar without opening it. `exact`: only these very titles, no beginnings of one.
    func menuItem(_ path: [String], exact: Bool, in app: AppUseApp) async throws -> AppMenuItem
    /// `menu`: the item a `pick` in the menu bar runs; it runs only while it is still there under that path. `go` is asked
    /// right before every action and every change of an attribute; `false` throws `interrupted`.
    /// `true` or `false`: read back afterwards; `nil`: nothing to read back.
    func perform(_ step: AppStep, on element: AppElement, menu: AppMenuItem?, in view: AppWindowView, go: @escaping @Sendable () -> Bool) async throws -> Bool?
}
