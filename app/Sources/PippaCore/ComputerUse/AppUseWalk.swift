import CoreGraphics
import Foundation

/// What macOS reports about one element, unjudged.
public struct AppNode: Sendable, Equatable {
    public var role: String
    public var subrole: String?
    /// Title, else description, else the text of its label element, else placeholder, else help text.
    public var name: String
    /// Left out by the system layer for password fields.
    public var value: String?
    public var enabled: Bool
    public var focused: Bool
    public var selected: Bool
    /// A window that blocks the others.
    public var modal: Bool
    public var actions: Set<String>
    public var settable: Set<String>
    public var frame: CGRect?
    /// Where a link goes.
    public var url: URL?
    /// Position of a row in its whole table, from 0.
    public var index: Int?
    /// The headings of a table's columns, in order.
    public var columns: [String]
    /// Where a cell says it stands in its table. Counting would miss columns that are hidden or not on screen.
    public var cell: AppPlace?
    /// How many rows of a table are selected, also those that are not among its children here.
    public var selectedRows: Int?

    public init(role: String, subrole: String? = nil, name: String = "", value: String? = nil, enabled: Bool = true, focused: Bool = false,
                selected: Bool = false, modal: Bool = false, actions: Set<String> = [], settable: Set<String> = [], frame: CGRect? = nil,
                url: URL? = nil, index: Int? = nil, columns: [String] = [], cell: AppPlace? = nil, selectedRows: Int? = nil) {
        self.role = role; self.subrole = subrole; self.name = name; self.value = value; self.enabled = enabled; self.focused = focused
        self.selected = selected; self.modal = modal; self.actions = actions; self.settable = settable; self.frame = frame
        self.url = url; self.index = index; self.columns = columns; self.cell = cell; self.selectedRows = selectedRows
    }
}

/// From raw facts to the list Pippa sees: bounded, in reading order, without window chrome and without password values.
public enum AppUseWalk {
    public static let maxDepth = 40
    public static let maxNodes = 2500
    public static let maxItems = 400
    static let maxValue = 4000

    /// Never read, with everything below: window chrome, scroll bars, and open menus (a pop-up's options come with `pick`).
    static let skipped: Set<String> = ["AXScrollBar", "AXSplitter", "AXMenuBar", "AXMenu", "AXGrowArea", "AXBusyIndicator", "AXValueIndicator", "AXColumn",
                                       "AXRuler", "AXRulerMarker"]
    static let skippedSubroles: Set<String> = ["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton", "AXToolbarButton"]
    static let dialogRoles: Set<String> = ["AXSheet", "AXPopover"]
    static let dialogSubroles: Set<String> = ["AXDialog", "AXSystemDialog", "AXApplicationDialog", "AXApplicationAlertDialog", "AXApplicationAlert"]

    static func isDialog(_ node: AppNode) -> Bool {
        dialogRoles.contains(node.role) || node.subrole.map(dialogSubroles.contains) == true || node.modal
    }

    /// Too large to say anything about one element in them. Everything else that holds a few texts is a small group.
    static let wide: Set<String> = ["AXApplication", "AXWindow", "AXSheet", "AXPopover", "AXDrawer", "AXSplitGroup", "AXScrollArea", "AXTable", "AXOutline", "AXList",
                                    "AXGrid", "AXBrowser", "AXTabGroup", "AXToolbar", "AXWebArea"]

    /// What an element inherits from the ones around it.
    public struct Context: Sendable {
        var inDialog = false
        var row: Int?
        var column: Int?
        var columns: [String] = []
        public init(inDialog: Bool = false) { self.inDialog = inDialog }
    }

    public struct Result: Sendable, Equatable {
        public var items: [AppWindowView.Item]
        public var visited: Int
        public var clipped: Bool
        /// Selected rows of tables in a dialog that are not among the items.
        public var unlisted = 0
    }

    public static func collect<Node>(_ root: Node, in context: Context = Context(), facts: (Node) -> AppNode, children: (Node) -> [Node], handle: (Node) -> AppHandle,
                                     stop: () -> Bool = { false }) -> Result {
        var visited = 0, clipped = false, unlisted = 0, found = 0, popovers: [AppWindowView.Item] = []
        /// `wide`: holds something too large to be one thing.
        typealias Found = (items: [AppWindowView.Item], wide: Bool)

        func visit(_ node: Node, _ depth: Int, _ context: Context) -> Found {
            if clipped && (visited >= maxNodes || found >= maxItems) { return ([], false) }
            if visited >= maxNodes || found >= maxItems || stop() { clipped = true; return ([], false) }
            visited += 1
            let fact = facts(node)
            if skipped.contains(fact.role) || fact.subrole.map(skippedSubroles.contains) == true { return ([], false) }
            var context = context
            if isDialog(fact) { context.inDialog = true }
            if fact.role == "AXRow" { context.row = fact.index; context.column = nil }
            if let cell = fact.cell { context.row = cell.row - 1; context.column = cell.column }
            if !fact.columns.isEmpty { context.columns = fact.columns }

            if fact.role == "AXStaticText" || fact.role == "AXHeading", !fact.actions.contains("AXPress") {
                let text = AppUseText.line(fact.value.flatMap { $0.isEmpty ? nil : $0 } ?? fact.name, maxValue)
                if !text.isEmpty { found += 1; return ([.text(text)], false) }
            }
            var element = element(fact, handle: handle(node), context: context)
            var below: [AppWindowView.Item] = []
            var wide = wide.contains(fact.role)
            // Below a control are only parts of it: a button's caption, a field's own text. A popover that came from it hangs
            // there too, but stands in front of the window and belongs to no row or control.
            let isLeaf = element.map { leaves.contains($0.role) } ?? false
            var kids = children(node)
            if isLeaf {
                for popover in kids where facts(popover).role == "AXPopover" { popovers += visit(popover, depth + 1, Context(inDialog: true)).items }
                kids = element?.name.isEmpty == true ? kids.filter { facts($0).role != "AXPopover" } : []
            }
            if !kids.isEmpty {
                if depth >= maxDepth { clipped = true }
                else {
                    var column = 0
                    for kid in kids {
                        var inner = context
                        if fact.role == "AXRow" { column += 1; inner.column = column }
                        let part = visit(kid, depth + 1, inner)
                        below += part.items; wide = wide || part.wide
                    }
                }
            }
            if context.inDialog, let selected = fact.selectedRows {
                unlisted += max(0, selected - below.count { if case .element(let row) = $0 { row.role == .row && row.selected } else { false } })
            }
            // Which of two "Delete" buttons is this one: the texts of its row, or of the small group around it.
            let texts = below.compactMap(word)
            if !texts.isEmpty, fact.role == "AXRow" || (!wide && texts.count <= 3) {
                let near = AppUseText.line(texts.joined(separator: " · "), 160)
                below = below.map { item in
                    guard case .element(var element) = item, fact.role == "AXRow" || element.near.isEmpty else { return item }
                    // Not the element's own words once more.
                    element.near = near == element.name || near == element.value ? "" : near
                    if element.role == .disclosure, element.name.isEmpty { element.name = near }
                    return .element(element)
                }
            }
            // An empty cell, or the field in it, is called what its column is called. A table need not have rows of its own.
            if fact.role == "AXRow" || !fact.columns.isEmpty {
                below = below.map { item in
                    guard case .element(var element) = item, element.name.isEmpty, element.role == .cell || element.role.isText,
                          let column = element.place?.column, context.columns.indices.contains(column - 1) else { return item }
                    element.name = AppUseText.line(context.columns[column - 1], 120)
                    return .element(element)
                }
            }
            guard var made = element.take() else { return (below, wide) }
            let captions = below.compactMap { if case .text(let text) = $0 { text } else { nil } }
            if made.name.isEmpty {
                if leaves.contains(made.role) || made.role == .cell { made.name = AppUseText.line(captions.joined(separator: " · "), 200) }
                else if made.role == .row { made.name = AppUseText.line(texts.joined(separator: " · "), 200) }
            }
            if made.role == .table || made.role == .list {
                let selected = below.compactMap { if case .element(let row) = $0, row.role == .row, row.selected { row.name } else { nil } }
                if !selected.isEmpty { made.value = AppUseText.line(selected.joined(separator: " · "), 200) }
            }
            guard !made.can.isEmpty || made.role == .passwordField || made.role == .link else { return (below, wide) }
            // A row's texts are its name; a control's captions too. What can be used inside a row stays.
            if made.role == .row || made.role == .cell || leaves.contains(made.role) {
                below = leaves.contains(made.role) ? [] : below.filter { if case .text = $0 { false } else { true } }
            }
            found += 1
            return ([.element(made)] + below, wide)
        }

        let window = visit(root, 0, context).items, items = popovers + window
        // The same line twice in a row says nothing new.
        var kept: [AppWindowView.Item] = []
        for item in items { if case .text = item, kept.last == item { continue }; kept.append(item) }
        return Result(items: kept, visited: visited, clipped: clipped, unlisted: unlisted)
    }

    /// What an item says about its row: a text, a cell's text, or what stands in a field.
    private static func word(_ item: AppWindowView.Item) -> String? {
        switch item {
        case .text(let text): text
        case .element(let element) where element.role == .cell && !element.name.isEmpty: element.name
        case .element(let element) where element.role == .cell || element.role.isText: element.value.flatMap { $0.isEmpty ? nil : $0 }
        default: nil
        }
    }

    /// Roles whose children are only their own parts.
    static let leaves: Set<AppRole> = [.button, .checkBox, .radioButton, .tab, .popUp, .menuButton, .comboBox, .textField, .searchField, .textArea,
                                       .passwordField, .link, .slider, .disclosure]

    /// `nil`: nothing to use (a group, a picture). The same function judges an element when it is seen and before each step.
    static func element(_ fact: AppNode, handle: AppHandle, context: Context) -> AppElement? {
        guard var role = role(fact) else { return nil }
        var name = AppUseText.line(fact.name, 400)
        // The two halves of a stepper have no name of their own.
        if name.isEmpty { name = ["AXIncrementArrow": "+", "AXDecrementArrow": "−"][fact.subrole ?? ""] ?? "" }
        if role.isText || fact.role == "AXSecureTextField" || fact.subrole == "AXSecureTextField" {
            if AppUseRules.isSecret(role: fact.role, subrole: fact.subrole, name: name) { role = .passwordField }
        }
        var element = AppElement(handle: handle, role: role, name: name, enabled: fact.enabled, focused: fact.focused, selected: fact.selected,
                                 inDialog: context.inDialog, frame: fact.frame)
        if let row = context.row {
            element.place = AppPlace(row: row + 1, column: context.column)
        }
        guard role != .passwordField else { return element }
        let presses = fact.actions.contains("AXPress") || fact.actions.contains("AXPick")
        switch role {
        case .popUp, .menuButton: element.can = [.pick]
        case .textField, .searchField, .textArea, .comboBox:
            if fact.settable.contains("AXValue") || fact.settable.contains("AXSelectedText") { element.can.insert(.set) }
        case .slider: if fact.settable.contains("AXValue") { element.can.insert(.set) }
        case .scrollArea: if !fact.actions.isDisjoint(with: ["AXScrollDownByPage", "AXScrollUpByPage"]) { element.can.insert(.scroll) }
        case .table, .list: break
        // Only a web page is what the card says. Any other address starts a shortcut, a call, a mail or another app.
        case .link:
            guard presses else { return nil }
            if let url = fact.url, ["http", "https"].contains(url.scheme?.lowercased()), let host = url.host(percentEncoded: false), !host.isEmpty {
                element.can = [.press]
                element.opens = AppUseText.line(host.lowercased())
            }
        case .row, .cell:
            if presses { element.can.insert(.press) }
            else if fact.settable.contains("AXSelected") { element.can.insert(.press); element.selects = true }
            // A spreadsheet's cell takes its text itself.
            if role == .cell, fact.settable.contains("AXValue") { element.can.insert(.set) }
        default: if presses { element.can.insert(.press) }
        }
        // Keys go only where something takes them, never to a button: Return there would press it.
        if fact.settable.contains("AXFocused"), role.isText || [.table, .list, .slider].contains(role) { element.can.insert(.key) }
        if role.isText || [.popUp, .slider, .checkBox, .radioButton, .tab, .cell].contains(role), let value = fact.value {
            let whole = AppUseText.line(value)
            element.value = AppUseText.cut(whole, maxValue)
            if whole.count > maxValue { element.length = whole.count }
        }
        if element.can.contains(.set) { element.fingerprint = (fact.value ?? "").hashValue }
        return element
    }

    static func role(_ fact: AppNode) -> AppRole? {
        switch fact.role {
        case "AXButton": return fact.subrole == "AXTabButton" ? .tab : .button
        case "AXCheckBox": return .checkBox
        case "AXRadioButton": return fact.subrole == "AXTabButton" ? .tab : .radioButton
        case "AXPopUpButton": return .popUp
        case "AXMenuButton": return .menuButton
        case "AXComboBox": return .comboBox
        case "AXTextField", "AXSecureTextField": return fact.subrole == "AXSearchField" ? .searchField : .textField
        case "AXTextArea": return .textArea
        case "AXLink": return .link
        case "AXRow": return .row
        case "AXCell": return .cell
        case "AXSlider": return .slider
        case "AXTable", "AXOutline", "AXGrid": return .table
        case "AXList": return .list
        case "AXScrollArea": return .scrollArea
        case "AXDisclosureTriangle": return .disclosure
        default: return fact.actions.contains("AXPress") || fact.actions.contains("AXPick") ? .control : nil
        }
    }
}
