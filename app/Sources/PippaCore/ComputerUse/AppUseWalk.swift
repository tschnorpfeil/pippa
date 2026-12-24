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

    public init(role: String, subrole: String? = nil, name: String = "", value: String? = nil, enabled: Bool = true, focused: Bool = false,
                selected: Bool = false, modal: Bool = false, actions: Set<String> = [], settable: Set<String> = [], frame: CGRect? = nil,
                url: URL? = nil, index: Int? = nil) {
        self.role = role; self.subrole = subrole; self.name = name; self.value = value; self.enabled = enabled; self.focused = focused
        self.selected = selected; self.modal = modal; self.actions = actions; self.settable = settable; self.frame = frame
        self.url = url; self.index = index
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
    static let dialogRoles: Set<String> = ["AXSheet"]
    static let dialogSubroles: Set<String> = ["AXDialog", "AXSystemDialog", "AXApplicationDialog", "AXApplicationAlertDialog", "AXApplicationAlert"]

    static func isDialog(_ node: AppNode) -> Bool {
        dialogRoles.contains(node.role) || node.subrole.map(dialogSubroles.contains) == true || node.modal
    }

    /// What an element inherits from the ones around it.
    public struct Context: Sendable {
        var inDialog = false
        var row: Int?
        var column: Int?
        public init(inDialog: Bool = false) { self.inDialog = inDialog }
    }

    public struct Result: Sendable, Equatable {
        public var items: [AppWindowView.Item]
        public var visited: Int
        public var clipped: Bool
    }

    public static func collect<Node>(_ root: Node, in context: Context = Context(), facts: (Node) -> AppNode, children: (Node) -> [Node], handle: (Node) -> AppHandle,
                                     isDefault: (Node) -> Bool = { _ in false }, stop: () -> Bool = { false }) -> Result {
        var visited = 0, clipped = false, found = 0

        func visit(_ node: Node, _ depth: Int, _ context: Context) -> [AppWindowView.Item] {
            if clipped && (visited >= maxNodes || found >= maxItems) { return [] }
            if visited >= maxNodes || found >= maxItems || stop() { clipped = true; return [] }
            visited += 1
            let fact = facts(node)
            if skipped.contains(fact.role) || fact.subrole.map(skippedSubroles.contains) == true { return [] }
            var context = context
            if isDialog(fact) { context.inDialog = true }
            if fact.role == "AXRow" { context.row = fact.index; context.column = nil }

            if fact.role == "AXStaticText" || fact.role == "AXHeading", !fact.actions.contains("AXPress") {
                let text = AppUseText.line(fact.value.flatMap { $0.isEmpty ? nil : $0 } ?? fact.name, maxValue)
                if !text.isEmpty { found += 1; return [.text(text)] }
            }
            var element = element(fact, handle: handle(node), context: context, isDefault: isDefault(node))
            var below: [AppWindowView.Item] = []
            // Below a control are only parts of it: a button's caption, a field's own text.
            if element.map({ !leaves.contains($0.role) || $0.name.isEmpty }) ?? true {
                let kids = children(node)
                if depth >= maxDepth { if !kids.isEmpty { clipped = true } }
                else {
                    var column = 0
                    for kid in kids {
                        var inner = context
                        if fact.role == "AXRow" { column += 1; inner.column = column }
                        below += visit(kid, depth + 1, inner)
                    }
                }
            }
            guard var made = element.take() else { return below }
            let captions = below.compactMap { if case .text(let text) = $0 { text } else { nil } }
            if made.name.isEmpty, leaves.contains(made.role) || made.role == .row || made.role == .cell {
                made.name = AppUseText.line(captions.joined(separator: " · "), 200)
            }
            // A row's texts are its name; a control's captions too. What can be used inside a row stays.
            if made.role == .row || made.role == .cell || leaves.contains(made.role) {
                below = leaves.contains(made.role) ? [] : below.filter { if case .text = $0 { false } else { true } }
            }
            guard !made.can.isEmpty || made.role == .passwordField else { return below }
            found += 1
            return [.element(made)] + below
        }

        let items = visit(root, 0, context)
        // The same line twice in a row says nothing new.
        var kept: [AppWindowView.Item] = []
        for item in items { if case .text = item, kept.last == item { continue }; kept.append(item) }
        return Result(items: kept, visited: visited, clipped: clipped)
    }

    /// Roles whose children are only their own parts.
    static let leaves: Set<AppRole> = [.button, .checkBox, .radioButton, .tab, .popUp, .menuButton, .comboBox, .textField, .searchField, .textArea,
                                       .passwordField, .link, .slider, .disclosure]

    /// `nil`: nothing to use (a group, a picture). The same function judges an element when it is seen and before each step.
    static func element(_ fact: AppNode, handle: AppHandle, context: Context, isDefault: Bool) -> AppElement? {
        guard var role = role(fact) else { return nil }
        var name = AppUseText.line(fact.name, 400)
        // The two halves of a stepper have no name of their own.
        if name.isEmpty { name = ["AXIncrementArrow": "+", "AXDecrementArrow": "−"][fact.subrole ?? ""] ?? "" }
        if role.isText || fact.role == "AXSecureTextField" || fact.subrole == "AXSecureTextField" {
            if AppUseRules.isSecret(role: fact.role, subrole: fact.subrole, name: name) { role = .passwordField }
        }
        var element = AppElement(handle: handle, role: role, name: name, enabled: fact.enabled, focused: fact.focused, selected: fact.selected,
                                 inDialog: context.inDialog, isDefault: isDefault, frame: fact.frame)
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
            element.value = AppUseText.line(value, maxValue)
        }
        if element.can.contains(.set) { element.fingerprint = (fact.value ?? "").hashValue }
        if role == .link, let url = fact.url, let scheme = url.scheme?.lowercased(), scheme != "about", scheme != "javascript" {
            element.opens = AppUseText.line(url.host(percentEncoded: false) ?? scheme, AppUseText.nameLimit)
        }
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
