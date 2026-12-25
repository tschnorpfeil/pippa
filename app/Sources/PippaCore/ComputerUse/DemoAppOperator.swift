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
    private var apps: [AppUseApp]
    private var menus: [String: [String]]
    private var identities: [String: String] = [:]
    private var noMenu: Set<Int> = []
    private var options: [Int: [String]] = [:]
    private var beforeAction: (@Sendable (DemoAppOperator) -> Void)?
    private var menuDisabled: Set<String> = []
    private var beforeStep: (@Sendable (DemoAppOperator) -> Void)?
    private var afterStep: (@Sendable (DemoAppOperator, AppStep, Int) -> Void)?
    private var windowID = 1
    private var covered = false
    private var hangs = false

    public static let numbers = AppUseApp(name: "Numbers", bundleID: "com.apple.iWork.Numbers", pid: 4242)

    public init(root: Node = DemoAppOperator.budget, apps: [AppUseApp] = [DemoAppOperator.numbers],
                menus: [String: [String]] = DemoAppOperator.exampleMenus, access: IntegrationAccess = .granted) {
        self.root = root; self.apps = apps; self.menus = menus; granted = access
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
    public func replace(_ root: Node, window: Int? = nil) {
        lock.withLock { self.root = root; if let window { windowID = window } }
    }
    public func quit() { lock.withLock { dead = true } }
    /// The app opens another window in front of the one that was seen. As in macOS the keyboard stays with the old one.
    public func cover(_ on: Bool = true) { lock.withLock { covered = on } }
    /// The app no longer answers.
    public func hang(_ on: Bool = true) { lock.withLock { hangs = on } }
    public func setAccess(_ access: IntegrationAccess) { lock.withLock { granted = access } }
    /// Runs when a step has passed its last question and before it is checked again.
    public func onRecheck(_ body: (@Sendable (DemoAppOperator) -> Void)?) { lock.withLock { beforeStep = body } }
    public func onStep(_ body: (@Sendable (DemoAppOperator, AppStep, Int) -> Void)?) { lock.withLock { afterStep = body } }
    public func disableMenu(_ title: String) { lock.withLock { _ = menuDisabled.insert(title) } }
    /// The app changes its menus. As in macOS an item is known by its place.
    public func replaceMenus(_ menus: [String: [String]]) { lock.withLock { self.menus = menus } }
    /// The command behind a menu item, as macOS names it ("undo:").
    public func identify(_ title: String, _ identity: String) { lock.withLock { identities[title] = identity } }
    /// Another app in the place of the one that was seen.
    public func replaceApps(_ apps: [AppUseApp]) { lock.withLock { self.apps = apps } }
    /// Runs inside a step, right before the person's yes is asked for the last time.
    public func onAction(_ body: (@Sendable (DemoAppOperator) -> Void)?) { lock.withLock { beforeAction = body } }
    /// What a pop-up offers. One without a list takes whatever is chosen.
    public func offer(_ options: [String], in id: Int) { lock.withLock { self.options[id] = options } }
    /// Pressing this pop-up or menu button shows no menu.
    public func hideMenu(of id: Int) { lock.withLock { _ = noMenu.insert(id) } }

    // MARK: AppOperating

    public func access() -> IntegrationAccess { lock.withLock { granted } }
    public func requestAccess() -> IntegrationAccess { lock.withLock { prompts += 1; return granted } }
    public func runningApps() async -> [AppUseApp] { lock.withLock { dead ? [] : apps } }

    public func look(at app: AppUseApp) async throws -> AppWindowView {
        try lock.withLock {
            guard granted == .granted else { throw AppUseError.noAccess }
            guard !dead else { throw AppUseError.notOpen }
            guard !hangs else { throw AppUseError.notAnswering }
            return view(app)
        }
    }

    private var takesCommands: Bool { AppUseMenu.goes(to: windowID, focused: windowID, main: covered ? windowID + 1 : windowID) }

    private func view(_ app: AppUseApp) -> AppWindowView {
        let result = AppUseWalk.collect(root, facts: \.fact, children: \.children, handle: { AppHandle($0.id) })
        let sheet = root.children.first { $0.fact.role == "AXSheet" }.map { "sheet \($0.id)" } ?? "window \(windowID)"
        return AppWindowView(app: app, window: AppHandle("window \(windowID)"), front: AppHandle(sheet), title: AppUseText.line(root.fact.name), items: result.items,
                             menus: takesCommands ? menus.keys.filter { !$0.contains(">") }.sorted() : [], clipped: result.clipped, unlisted: result.unlisted)
    }

    public func recheck(_ element: AppElement, in view: AppWindowView) async throws -> AppElement {
        lock.withLock { beforeStep }?(self)
        return try lock.withLock {
            guard granted == .granted else { throw AppUseError.noAccess }
            guard !dead, apps.contains(view.app) else { throw AppUseError.notOpen }
            guard !hangs else { throw AppUseError.notAnswering }
            let now = self.view(view.app)
            guard now.window == view.window, now.title == view.title else { throw AppUseError.stale }
            if element.handle == AppUseSession.menuBar {
                guard takesCommands, now.front == view.front else { throw AppUseError.stale }
                return element
            }
            guard let found = now.elements.first(where: { $0.handle == element.handle }) else { throw AppUseError.stale }
            return found
        }
    }

    public func menuItem(_ path: [String], exact: Bool, in app: AppUseApp) async throws -> AppMenuItem {
        try lock.withLock { try item(path, exact: exact) }
    }

    private func item(_ path: [String], exact: Bool) throws -> AppMenuItem {
        do {
            var found: [String] = [], places: [Int] = []
            for (level, title) in path.enumerated() {
                let options = level == 0 ? menus.keys.filter { !$0.contains(">") }.sorted() : menus[found.joined(separator: ">")] ?? []
                guard let match = exact ? (options.filter { $0 == title }.count == 1 ? title : nil) : AppUseMenu.match(title, in: options) else { throw AppUseError.noSuchItem(options) }
                found.append(match); places.append(options.firstIndex(of: match) ?? 0)
            }
            if let below = menus[found.joined(separator: ">")] { throw AppUseError.noSuchItem(below) }
            return AppMenuItem(handle: AppHandle("menu \(places)"), path: found, identity: identities[found.last ?? ""] ?? "", enabled: !menuDisabled.contains(found.last ?? ""))
        }
    }

    public func perform(_ step: AppStep, on element: AppElement, menu: AppMenuItem?, in view: AppWindowView, go: @escaping @Sendable () -> Bool) async throws -> Bool? {
        let id = element.handle.base.base as? Int ?? 0
        if let menu, try await !menuItem(menu.path, exact: true, in: view.app).isSame(menu) { throw AppUseError.stale }
        lock.withLock { beforeAction }?(self)
        if menu != nil, lock.withLock({ !takesCommands || self.view(view.app).front != view.front }) { throw AppUseError.stale }
        guard go() else { throw AppUseError.interrupted }
        if case .pick(let path) = step, let options = lock.withLock({ options[id] }), AppUseMenu.exact(path.last ?? "", in: options) == nil { throw AppUseError.noSuchItem(options) }
        let verified: Bool? = lock.withLock {
            switch step {
            case .press: log.append("press \(id)")
            case .set(let text): log.append("set \(id)=\(text)")
            case .pick(let path):
                log.append("pick \(id)=\((menu?.path ?? path).joined(separator: ">"))")
            case .scroll(let down): log.append("scroll \(id) \(down ? "down" : "up")")
            case .key(let key): log.append("key \(id) \(key.rawValue)")
            }
            if case .set = step { return true }
            return nil
        }
        if lock.withLock({ noMenu.contains(id) }) {
            lock.withLock { afterStep }?(self, step, id)
            throw AppUseError.unclear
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
