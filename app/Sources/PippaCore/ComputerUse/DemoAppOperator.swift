import CoreGraphics
import Foundation

/// An invented app, for checks, pictures and PIPPA_DEMO=1: a budget window with a table, fields, a pop-up, a menu bar and
/// a sheet. It never touches a real one. The window goes through the same `AppUseWalk` as a real app's.
public final class DemoAppOperator: AppOperating, @unchecked Sendable {
    /// One invented element. `id` is its identity.
    public struct Node: Sendable, Equatable {
        public var id: Int
        public var fact: AppNode
        public var children: [Node]
        public init(_ id: Int, _ fact: AppNode, _ children: [Node] = []) { self.id = id; self.fact = fact; self.children = children }
    }

    private let lock = NSLock()
    private var root: Node
    private var dead = false
    private var log: [String] = []
    private var granted: IntegrationAccess
    private var prompts = 0
    private let apps: [AppUseApp]
    private let menus: [String: [String]]
    private let defaultID: Int?
    private var menuDisabled: Set<String> = []
    private var beforeStep: (@Sendable (DemoAppOperator) -> Void)?
    private var afterStep: (@Sendable (DemoAppOperator, AppStep, Int) -> Void)?
    private var windowID = 1

    public static let numbers = AppUseApp(name: "Numbers", bundleID: "com.apple.iWork.Numbers", pid: 4242)

    public init(root: Node = DemoAppOperator.budget, apps: [AppUseApp] = [DemoAppOperator.numbers],
                menus: [String: [String]] = DemoAppOperator.exampleMenus, defaultID: Int? = nil, access: IntegrationAccess = .granted) {
        self.root = root; self.apps = apps; self.menus = menus; self.defaultID = defaultID; granted = access
    }

    // MARK: What checks look at and change

    /// Every step that reached the app, in order ("press 5", "set 3=12"). Empty: nothing was touched.
    public var steps: [String] { lock.withLock { log } }
    public var prompted: Int { lock.withLock { prompts } }
    /// Changes the app behind Pippa's back.
    public func change(_ id: Int, _ body: (inout Node) -> Void) {
        func visit(_ node: inout Node) { if node.id == id { body(&node) }; for index in node.children.indices { visit(&node.children[index]) } }
        lock.withLock { visit(&root) }
    }
    public func replace(_ root: Node, window: Int? = nil) { lock.withLock { self.root = root; if let window { windowID = window } } }
    public func quit() { lock.withLock { dead = true } }
    /// Runs when a step has passed its last question and before it is checked again.
    public func onRecheck(_ body: (@Sendable (DemoAppOperator) -> Void)?) { lock.withLock { beforeStep = body } }
    public func onStep(_ body: (@Sendable (DemoAppOperator, AppStep, Int) -> Void)?) { lock.withLock { afterStep = body } }
    public func disableMenu(_ title: String) { lock.withLock { _ = menuDisabled.insert(title) } }

    // MARK: AppOperating

    public func access() -> IntegrationAccess { lock.withLock { granted } }
    public func requestAccess() -> IntegrationAccess { lock.withLock { prompts += 1; return granted } }
    public func runningApps() async -> [AppUseApp] { lock.withLock { dead ? [] : apps } }

    public func look(at app: AppUseApp) async throws -> AppWindowView {
        try lock.withLock {
            guard !dead else { throw AppUseError.notOpen }
            return view(app)
        }
    }

    private func view(_ app: AppUseApp) -> AppWindowView {
        let result = AppUseWalk.collect(root, facts: \.fact, children: \.children, handle: { AppHandle($0.id) }, isDefault: { $0.id == self.defaultID })
        return AppWindowView(app: app, window: AppHandle("window \(windowID)"), title: AppUseText.line(root.fact.name), items: result.items,
                             menus: menus.keys.filter { !$0.contains(">") }.sorted(), clipped: result.clipped)
    }

    public func recheck(_ element: AppElement, in view: AppWindowView) async throws -> AppElement {
        lock.withLock { beforeStep }?(self)
        return try lock.withLock {
            guard !dead else { throw AppUseError.notOpen }
            let now = self.view(view.app)
            guard now.window == view.window, now.title == view.title else { throw AppUseError.stale }
            if element.handle == AppUseSession.menuBar { return element }
            guard let found = now.elements.first(where: { $0.handle == element.handle }) else { throw AppUseError.stale }
            return found
        }
    }

    public func menuItem(_ path: [String], in app: AppUseApp) async throws -> AppMenuItem {
        try lock.withLock {
            var found: [String] = []
            for (level, title) in path.enumerated() {
                let options = level == 0 ? menus.keys.filter { !$0.contains(">") }.sorted() : menus[found.joined(separator: ">")] ?? []
                guard let match = AppUseMenu.match(title, in: options) else { throw AppUseError.noSuchItem(options) }
                found.append(match)
            }
            if let below = menus[found.joined(separator: ">")] { throw AppUseError.noSuchItem(below) }
            return AppMenuItem(path: found, enabled: !menuDisabled.contains(found.last ?? ""))
        }
    }

    public func perform(_ step: AppStep, on element: AppElement, in view: AppWindowView) async throws -> Bool? {
        let id = element.handle.base.base as? Int ?? 0
        let verified: Bool? = lock.withLock {
            switch step {
            case .press: log.append("press \(id)")
            case .set(let text): log.append("set \(id)=\(text)")
            case .pick(let path): log.append("pick \(id)=\(path.joined(separator: ">"))")
            case .scroll(let down): log.append("scroll \(id) \(down ? "down" : "up")")
            case .key(let key): log.append("key \(id) \(key.rawValue)")
            }
            if case .set = step { return true }
            return nil
        }
        switch step {
        case .set(let text): change(id) { $0.fact.value = text }
        case .pick(let path) where element.role == .popUp: change(id) { $0.fact.value = path.last }
        case .press where element.role == .checkBox: change(id) { $0.fact.value = $0.fact.value == "1" ? "0" : "1" }
        default: break
        }
        lock.withLock { afterStep }?(self, step, id)
        return verified
    }

    // MARK: The invented window

    static func field(_ id: Int, _ name: String, _ value: String, y: CGFloat) -> Node {
        Node(id, AppNode(role: "AXTextField", name: name, value: value, settable: ["AXValue", "AXFocused"], frame: CGRect(x: 420, y: y, width: 180, height: 22)))
    }
    static func button(_ id: Int, _ name: String, x: CGFloat, y: CGFloat = 520) -> Node {
        Node(id, AppNode(role: "AXButton", name: name, actions: ["AXPress"], frame: CGRect(x: x, y: y, width: 90, height: 24)))
    }
    static func text(_ id: Int, _ value: String) -> Node { Node(id, AppNode(role: "AXStaticText", value: value)) }

    public static let budget = Node(1, AppNode(role: "AXWindow", subrole: "AXStandardWindow", name: "Haushalt 2026"), [
        text(2, "Ausgaben im Dezember"),
        field(3, "Miete", "980,00", y: 210), field(4, "Strom", "", y: 240), field(5, "Versicherung", "", y: 270),
        Node(6, AppNode(role: "AXCheckBox", name: "Summe anzeigen", value: "0", actions: ["AXPress"], frame: CGRect(x: 420, y: 300, width: 160, height: 18))),
        Node(7, AppNode(role: "AXPopUpButton", name: "Währung", value: "Euro", actions: ["AXPress"], frame: CGRect(x: 420, y: 330, width: 140, height: 24))),
        Node(8, AppNode(role: "AXTextField", subrole: "AXSecureTextField", name: "Kennwort", value: "geheim", settable: ["AXValue", "AXFocused"])),
        button(9, "Aktualisieren", x: 420), button(10, "Senden", x: 520),
    ])

    public static let exampleMenus: [String: [String]] = [
        "Numbers": ["Über Numbers", "Numbers beenden"], "Ablage": ["Exportieren", "Sichern", "Löschen"],
        "Ablage>Exportieren": ["PDF …", "Excel …", "CSV …"], "Bearbeiten": ["Kopieren", "Einsetzen"],
    ]
}
