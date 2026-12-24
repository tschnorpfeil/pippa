import AppKit
import ApplicationServices
import Foundation
import os

/// The real layer: one window of another app through Accessibility. It reads attributes, performs an element's own
/// action or sets its own attribute, and sends a named key to that app's process. No mouse event, no point on screen.
///
/// Every call to another app has its own short timeout and runs off the main thread, one after the other, so a hanging
/// app never holds up Pippa.
public final class SystemAppOperator: AppOperating, @unchecked Sendable {
    /// For a whole look.
    static let lookLimit: TimeInterval = 5
    /// For one attribute.
    static let readTimeout: Float = 0.7
    /// For one action. An app that opens a modal window answers late although it did it.
    static let actionTimeout: Float = 2
    /// Marks Pippa's own key events, so she never takes them for the person's (`AppUsePresenter`).
    public static let keyMark: Int64 = 0x5049_5050_41

    private let queue = DispatchQueue(label: "Pippa.app-use", qos: .userInitiated)
    public init() {}

    private func run<Value: Sendable>(_ body: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { done in queue.async { done.resume(with: Result(catching: body)) } }
    }

    // MARK: Access and apps

    public func access() -> IntegrationAccess { SystemAccessibilityFrontReader().accessibilityAccess(ask: false) }
    public func requestAccess() -> IntegrationAccess { SystemAccessibilityFrontReader().accessibilityAccess(ask: true) }

    public func runningApps() async -> [AppUseApp] {
        await MainActor.run {
            NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isTerminated }.map(Self.app)
        }
    }

    static func app(_ running: NSRunningApplication) -> AppUseApp {
        let bundleID = running.bundleIdentifier ?? ""
        return AppUseApp(name: AppUseText.line(running.localizedName ?? bundleID, 60), bundleID: bundleID, pid: running.processIdentifier,
                         declares: running.bundleURL.flatMap { declared($0, pid: running.processIdentifier) })
    }

    /// What the bundle of a running app says it is, read once per process.
    private static let known = OSAllocatedUnfairLock<[String: AppUseRules.Block?]>(initialState: [:])
    private static func declared(_ url: URL, pid: pid_t) -> AppUseRules.Block? {
        let key = "\(pid) \(url.path)"
        if let known = known.withLock({ $0[key] }) { return known }
        let block = AppUseRules.declared(SystemSelectionAccess.bundle(url), path: url.path)
        known.withLock { $0[key] = .some(block) }
        return block
    }

    /// Before every look and step: allowed by macOS, still that app in that process, and a screen the person can see.
    private static func ready(_ app: AppUseApp) throws {
        guard !isLocked else { throw AppUseError.locked }
        guard AXIsProcessTrusted() else { throw AppUseError.noAccess }
        guard isSame(app) else { throw AppUseError.notOpen }
        // Asked first: afterwards nothing tells an app that hangs from one without a window.
        guard AXUIElementCreateApplication(app.pid).answers else { throw AppUseError.notAnswering }
    }

    /// Menus answer even behind the lock screen, so this is asked, not noticed. An unreadable session counts as locked.
    public static var isLocked: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any], session[kCGSessionOnConsoleKey as String] as? Bool == true else { return true }
        return session["CGSSessionScreenIsLocked"] as? Bool == true
    }

    /// Still that app in that process.
    private static func isSame(_ app: AppUseApp) -> Bool {
        guard app.pid != getpid(), let running = NSRunningApplication(processIdentifier: app.pid), !running.isTerminated else { return false }
        return running.bundleIdentifier == app.bundleID
    }

    // MARK: Look

    public func look(at app: AppUseApp) async throws -> AppWindowView {
        try await run {
            try Self.ready(app)
            let element = AXUIElementCreateApplication(app.pid)
            guard let window = Self.frontWindow(element) else { throw AppUseError.noWindow }
            let deadline = Date().addingTimeInterval(Self.lookLimit)
            let result = Self.walk(window, stop: { Date() > deadline })
            return AppWindowView(app: app, window: Self.handle(window), front: Self.handle(Self.front(of: window)), title: Self.title(window), items: result.items,
                                 menus: Self.takesCommands(Self.handle(window), element) ? Self.menus(element).map(\.title) : [], clipped: result.clipped, unlisted: result.unlisted)
        }
    }

    /// `path`: only the way down to one element, with everything that says where it stands. In tables, lists and other wide
    /// containers the neighbours are left out; what they say belongs to other elements.
    private static func walk(_ window: AXUIElement, path: [AXUIElement] = [], stop: () -> Bool) -> AppUseWalk.Result {
        let front = front(of: window)
        return AppUseWalk.collect(front, in: .init(inDialog: isDialog(front) || isDialog(window)), facts: facts, children: { element in
            if let index = path.firstIndex(where: { CFEqual($0, element) }), index + 1 < path.count,
               AppUseWalk.wide.contains(element.value("AXRole") as? String ?? "") { return [path[index + 1]] }
            return children(element)
        }, handle: handle, stop: stop)
    }

    private static func isWindow(_ element: AXUIElement) -> Bool { element.value("AXRole") as? String == "AXWindow" }

    /// The windows an app names itself; one that never was active names none.
    private static func named(_ app: AXUIElement) -> (focused: AXUIElement?, main: AXUIElement?) {
        func window(_ name: String) -> AXUIElement? { app.element(name).flatMap { isWindow($0) ? $0 : nil } }
        return (window("AXFocusedWindow"), window("AXMainWindow"))
    }

    private static func takesCommands(_ window: AppHandle, _ app: AXUIElement) -> Bool {
        let named = named(app)
        return AppUseMenu.goes(to: window, focused: named.focused.map(handle), main: named.main.map(handle))
    }

    private static func frontWindow(_ app: AXUIElement) -> AXUIElement? {
        let named = named(app)
        if let window = named.focused ?? named.main { return window }
        let windows = app.elements("AXWindows").filter(isWindow)
        return windows.first { $0.value("AXMinimized") as? Bool != true } ?? windows.first
    }

    /// The sheet in front of a window, or the window.
    private static func front(of window: AXUIElement) -> AXUIElement {
        var front = window
        for _ in 0..<4 {
            guard let sheet = front.elements("AXChildren").first(where: { $0.value("AXRole") as? String == "AXSheet" }) else { break }
            front = sheet
        }
        return front
    }

    /// The window that was seen, with the sheet or without one as it was seen, is where a menu command would go now.
    private static func isInFront(_ view: AppWindowView, _ app: AXUIElement) -> Bool {
        guard let window = frontWindow(app), takesCommands(view.window, app) else { return false }
        return handle(window) == view.window && handle(front(of: window)) == view.front
    }

    private static func title(_ window: AXUIElement) -> String { AppUseText.line(window.value("AXTitle") as? String ?? "", 200) }

    private static func isDialog(_ element: AXUIElement) -> Bool {
        AppUseWalk.isDialog(AppNode(role: element.value("AXRole") as? String ?? "", subrole: element.value("AXSubrole") as? String,
                                    modal: element.value("AXModal") as? Bool ?? false))
    }

    static func handle(_ element: AXUIElement) -> AppHandle { AppHandle(AnyHashable(element)) }

    private static func element(_ handle: AppHandle) throws -> AXUIElement {
        let value = handle.base.base as CFTypeRef
        guard CFGetTypeID(value) == AXUIElementGetTypeID() else { throw AppUseError.stale }
        return value as! AXUIElement
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        // Only the rows on screen: a table may have a hundred thousand.
        if let role = element.value("AXRole") as? String, role == "AXTable" || role == "AXOutline" {
            let rows = element.elements("AXVisibleRows")
            // What is selected counts also out of sight: a dialog's button takes it along.
            if !rows.isEmpty { return rows + element.first(20, "AXSelectedRows").filter { row in !rows.contains { CFEqual($0, row) } } }
        }
        return element.elements("AXChildren")
    }

    private static let read = ["AXTitle", "AXDescription", "AXEnabled", "AXFocused", "AXSelected", "AXPosition", "AXSize", "AXHelp", "AXPlaceholderValue",
                               "AXIndex", "AXURL", "AXModal", "AXTitleUIElement"]

    private static func facts(_ element: AXUIElement) -> AppNode {
        let kind = element.values(["AXRole", "AXSubrole"])
        var node = AppNode(role: kind[0] as? String ?? "", subrole: kind[1] as? String)
        guard !AppUseWalk.skipped.contains(node.role) else { return node }
        let values = element.values(read)
        func text(_ index: Int) -> String? { (values[index] as? String).flatMap { AppUseText.line($0, 2).isEmpty ? nil : $0 } }
        node.name = text(0) ?? text(1) ?? label(values[12]) ?? text(8) ?? text(7) ?? ""
        node.enabled = values[2] as? Bool ?? true
        node.focused = values[3] as? Bool ?? false
        node.selected = values[4] as? Bool ?? false
        node.frame = frame(values[5], values[6])
        node.index = values[9] as? Int
        node.url = values[10] as? URL
        node.modal = values[11] as? Bool ?? false
        // A password field's value is not even asked for.
        if !AppUseRules.isSecret(role: node.role, subrole: node.subrole, name: node.role == "AXTextField" || node.role == "AXTextArea" ? node.name : "") {
            node.value = element.value("AXValue").flatMap(plain)
        }
        if node.role == "AXScrollArea" ? page(element, down: true) != nil : node.role != "AXStaticText" { node.actions = element.actions }
        if node.role == "AXCell" {
            let place = element.values(["AXRowIndexRange", "AXColumnIndexRange"]).map(Self.start)
            if let row = place[0], let column = place[1] { node.cell = AppPlace(row: row + 1, column: column + 1) }
        }
        if node.role == "AXTable" || node.role == "AXOutline" {
            node.selectedRows = element.count("AXSelectedRows")
            node.columns = element.elements("AXColumns").prefix(60).map { column in
                let header = column.element("AXHeader")
                return AppUseText.line(header?.value("AXTitle") as? String ?? header?.value("AXValue") as? String ?? column.value("AXTitle") as? String ?? "", 120)
            }
        }
        node.settable = Set(["AXValue", "AXFocused", "AXSelected", "AXSelectedText"].filter { element.isSettable($0) })
        return node
    }

    /// The part of the scroll bar that goes on by a page; there is none while everything is in sight. The area's own action
    /// goes the wrong way in macOS 27.2 and then says that it did nothing.
    private static func page(_ area: AXUIElement, down: Bool) -> AXUIElement? {
        area.element("AXVerticalScrollBar")?.elements("AXChildren").first { $0.value("AXSubrole") as? String == (down ? "AXIncrementPage" : "AXDecrementPage") }
    }

    private static func label(_ value: CFTypeRef?) -> String? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let label = value as! AXUIElement
        return label.value("AXValue") as? String ?? label.value("AXTitle") as? String
    }

    private static func plain(_ value: CFTypeRef) -> String? {
        if let text = value as? String { return text }
        if let text = value as? NSAttributedString { return text.string }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    private static func start(_ range: CFTypeRef?) -> Int? {
        var found = CFRange()
        guard let range, CFGetTypeID(range) == AXValueGetTypeID(), AXValueGetValue(range as! AXValue, .cfRange, &found), found.location >= 0, found.length > 0 else { return nil }
        return found.location
    }

    private static func frame(_ position: CFTypeRef?, _ size: CFTypeRef?) -> CGRect? {
        guard let position, let size, CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero, extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point), AXValueGetValue(size as! AXValue, .cgSize, &extent),
              extent.width > 0, extent.height > 0 else { return nil }
        return CGRect(origin: point, size: extent)
    }

    // MARK: Check again

    public func recheck(_ seen: AppElement, in view: AppWindowView) async throws -> AppElement {
        try await run {
            try Self.ready(view.app)
            let app = AXUIElementCreateApplication(view.app.pid), window = try Self.element(view.window)
            let windows = app.elements("AXWindows")
            guard windows.contains(where: { CFEqual($0, window) }) || app.element("AXFocusedWindow").map({ CFEqual(window, $0) }) == true,
                  Self.title(window) == view.title,
                  // A modal window of the app that opened since then is what the person would see now.
                  !windows.contains(where: { !CFEqual($0, window) && $0.value("AXModal") as? Bool == true }) else { throw AppUseError.stale }
            if seen.handle == AppUseSession.menuBar {
                guard Self.isInFront(view, app) else { throw AppUseError.stale }
                return seen
            }
            // From the element up to the window or sheet in front: still in it?
            let front = Self.front(of: window)
            var path = [try Self.element(seen.handle)]
            while let last = path.last, !CFEqual(last, front) {
                guard path.count <= AppUseWalk.maxDepth, let parent = last.element("AXParent") else { throw AppUseError.stale }
                path.append(parent)
            }
            // Read the way it was read for the look, so the same words come out where nothing changed.
            let deadline = Date().addingTimeInterval(Self.lookLimit)
            func find(_ path: [AXUIElement]) -> AppElement? {
                let view = Self.walk(window, path: path, stop: { Date() > deadline })
                return view.items.lazy.compactMap { if case .element(let element) = $0, element.handle == seen.handle { element } else { nil } }.first
            }
            guard let now = find(path.reversed()) ?? find([]) else { throw AppUseError.stale }
            return now
        }
    }

    // MARK: Menu bar

    /// The menus without the Apple menu: it lists the person's recent files and can put the Mac to sleep.
    private static func menus(_ app: AXUIElement) -> [(title: String, element: AXUIElement)] {
        guard let bar = app.element("AXMenuBar") else { return [] }
        return bar.elements("AXChildren").dropFirst().compactMap { item in
            let title = AppUseText.line(item.value("AXTitle") as? String ?? "", 60)
            return title.isEmpty ? nil : (title, item)
        }
    }

    private static func items(_ item: AXUIElement) -> [(title: String, element: AXUIElement)] {
        guard let menu = item.elements("AXChildren").first(where: { $0.value("AXRole") as? String == "AXMenu" }) else { return [] }
        return menu.elements("AXChildren").prefix(300).compactMap { item in
            let title = AppUseText.line(item.value("AXTitle") as? String ?? "", 120)
            return title.isEmpty ? nil : (title, item)
        }
    }

    /// `exact`: every title as it stands, and only once at its place.
    private static func find(_ path: [String], exact: Bool, in app: AXUIElement) throws -> (item: AppMenuItem, element: AXUIElement) {
        let bar = menus(app)
        var level = bar, titles: [String] = [], found: AXUIElement?
        for (depth, title) in path.enumerated() {
            let fits = exact ? level.filter { $0.title == title } : level.filter { $0.title == AppUseMenu.match(title, in: level.map(\.title)) }
            guard fits.count == 1, let next = fits.first else { throw AppUseError.noSuchItem(level.map(\.title)) }
            titles.append(next.title); found = next.element
            level = items(next.element)
            // The app's own menu holds the Services: they hand the selection to other programs. Whatever they are called,
            // they are the submenus there, so those are left out.
            if depth == 0, let first = bar.first, CFEqual(first.element, next.element) { level = level.filter { items($0.element).isEmpty } }
        }
        guard let found, level.isEmpty else { throw AppUseError.noSuchItem(level.map(\.title)) }
        return (AppMenuItem(handle: handle(found), path: titles, identity: found.value("AXIdentifier") as? String ?? "",
                            enabled: found.value("AXEnabled") as? Bool ?? true), found)
    }

    public func menuItem(_ path: [String], exact: Bool, in app: AppUseApp) async throws -> AppMenuItem {
        try await run {
            try Self.ready(app)
            return try Self.find(path, exact: exact, in: AXUIElementCreateApplication(app.pid)).item
        }
    }

    // MARK: Steps

    /// The only way anything in another app is changed. Every action, every attribute and every key asks first whether the
    /// person still lets her: a step can take seconds, and Stop counts in the middle of it.
    private struct Hand {
        let go: () -> Bool

        func press(_ element: AXUIElement, _ action: String) throws {
            guard go() else { throw AppUseError.interrupted }
            AXUIElementSetMessagingTimeout(element, actionTimeout)
            try check(AXUIElementPerformAction(element, action as CFString))
        }

        func set(_ element: AXUIElement, _ attribute: String, _ value: CFTypeRef) throws {
            guard go() else { throw AppUseError.interrupted }
            AXUIElementSetMessagingTimeout(element, actionTimeout)
            try check(AXUIElementSetAttributeValue(element, attribute as CFString, value))
        }

        func type(_ events: [CGEvent], to pid: pid_t) throws {
            guard go() else { throw AppUseError.interrupted }
            // To that process only, never into the stream of real key presses.
            for event in events { event.postToPid(pid) }
        }

        /// Closes a menu she opened herself. Not a step: it only takes back, so it also runs after Stop.
        func cancel(_ menu: AXUIElement) {
            AXUIElementSetMessagingTimeout(menu, actionTimeout)
            AXUIElementPerformAction(menu, "AXCancel" as CFString)
        }
    }

    public func perform(_ step: AppStep, on element: AppElement, menu: AppMenuItem?, in view: AppWindowView, go: @escaping @Sendable () -> Bool) async throws -> Bool? {
        try await run {
            try Self.ready(view.app)
            let app = AXUIElementCreateApplication(view.app.pid), hand = Hand(go: go)
            if element.handle == AppUseSession.menuBar {
                guard case .pick = step, let menu else { throw AppUseError.unsupported }
                // The very item from the card, still under the very same titles.
                let now = try Self.find(menu.path, exact: true, in: app)
                guard now.item.isSame(menu), Self.isInFront(view, app) else { throw AppUseError.stale }
                try hand.press(now.element, "AXPress")
                return nil
            }
            let target = try Self.element(element.handle)
            // The last look before the step: never a password field, whatever happened since.
            guard target.value("AXSubrole") as? String != "AXSecureTextField", target.value("AXRole") as? String != "AXSecureTextField" else {
                throw AppUseError.unsupported
            }
            switch step {
            case .press:
                if element.selects {
                    try hand.set(target, "AXSelected", kCFBooleanTrue)
                    return Self.settles { target.value("AXSelected") as? Bool == true }
                }
                try hand.press(target, target.actions.contains("AXPress") ? "AXPress" : "AXPick")
                return nil
            case .set(let text): return try Self.fill(target, text, hand)
            case .pick(let path):
                guard let option = path.last else { throw AppUseError.unsupported }
                return try Self.choose(target, option, hand)
            case .scroll(let down):
                guard let page = Self.page(target, down: down) else { throw AppUseError.unsupported }
                try hand.press(page, "AXPress")
                return nil
            case .key(let key):
                try Self.press(key, target, app, view.app.pid, hand)
                return nil
            }
        }
    }

    private static func check(_ error: AXError) throws {
        switch error {
        case .success: return
        // No answer in time: a modal window or a busy app. It may have done it.
        case .cannotComplete, .failure: throw AppUseError.failed(dispatched: true)
        case .invalidUIElement: throw AppUseError.stale
        case .actionUnsupported, .attributeUnsupported, .noValue: throw AppUseError.unsupported
        default: throw AppUseError.failed(dispatched: false)
        }
    }

    /// `true` as soon as `condition` holds, `false` after half a second.
    private static func settles(_ seconds: TimeInterval = 0.5, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > deadline { return false }
            usleep(25_000)
        }
        return true
    }

    private static func fill(_ target: AXUIElement, _ text: String, _ hand: Hand) throws -> Bool? {
        // Focused first: the app then takes it as typing and tells its own code. This never brings the app forward.
        if target.isSettable("AXFocused") {
            do { try hand.set(target, "AXFocused", kCFBooleanTrue) } catch AppUseError.interrupted { throw AppUseError.interrupted } catch {}
        }
        // A slider has a number; a cell or field shows one but takes what the person would type.
        if target.value("AXRole") as? String == "AXSlider" {
            guard let number = Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")) else { throw AppUseError.unsupported }
            try hand.set(target, "AXValue", number as CFNumber)
            return nil
        }
        if target.isSettable("AXValue") {
            try hand.set(target, "AXValue", text as CFString)
        } else {
            var all = CFRange(location: 0, length: target.value("AXNumberOfCharacters") as? Int ?? 0)
            guard let range = AXValueCreate(.cfRange, &all) else { throw AppUseError.unsupported }
            try hand.set(target, "AXSelectedTextRange", range)
            try hand.set(target, "AXSelectedText", text as CFString)
        }
        func plain(_ text: String) -> String { text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n") }
        return settles { target.value("AXValue").flatMap(Self.plain).map { plain($0) == plain(text) } ?? false }
    }

    private static func choose(_ target: AXUIElement, _ option: String, _ hand: Hand) throws -> Bool? {
        let match = try AppUseChoice<AXUIElement>(
            options: { items(target).map { ($0.title, $0.element.value("AXEnabled") as? Bool != false, $0.element) } },
            open: {
                do { try hand.press(target, target.actions.contains("AXPress") ? "AXPress" : "AXShowMenu") } catch AppUseError.failed(dispatched: true) {}
            },
            settle: { _ = settles(1.5) { !items(target).isEmpty } },
            press: { try hand.press($0, "AXPress") },
            close: {
                target.elements("AXChildren").filter { $0.value("AXRole") as? String == "AXMenu" }.forEach(hand.cancel)
                _ = settles { items(target).isEmpty }
            },
            go: hand.go).choose(option)
        guard target.value("AXRole") as? String == "AXPopUpButton" else { return nil }
        return settles(1) { (target.value("AXValue") as? String).map { AppUseMenu.key($0) == AppUseMenu.key(match) } ?? false }
    }

    private static func press(_ key: AppKey, _ target: AXUIElement, _ app: AXUIElement, _ pid: pid_t, _ hand: Hand) throws {
        func focused() -> Bool {
            var step = app.element("AXFocusedUIElement")
            guard step?.value("AXSubrole") as? String != "AXSecureTextField" else { return false }
            for _ in 0..<12 {
                guard let element = step else { return false }
                if CFEqual(element, target) { return true }
                step = element.element("AXParent")
            }
            return false
        }
        if !focused() { try hand.set(target, "AXFocused", kCFBooleanTrue) }
        // The key goes to whatever has the focus in that app, so it is sent only once this element has it.
        guard settles(0.7, focused) else { throw AppUseError.notFocused }
        let code: CGKeyCode = switch key {
        case .return: 36
        case .tab: 48
        case .escape: 53
        case .left: 123
        case .right: 124
        case .down: 125
        case .up: 126
        }
        let source = CGEventSource(stateID: .privateState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false) else { throw AppUseError.failed(dispatched: false) }
        for event in [down, up] {
            event.flags = []
            event.setIntegerValueField(.eventSourceUserData, value: keyMark)
        }
        try hand.type([down, up], to: pid)
    }
}

private extension AXUIElement {
    func value(_ attribute: String) -> CFTypeRef? {
        AXUIElementSetMessagingTimeout(self, SystemAppOperator.readTimeout)
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(self, attribute as CFString, &value) == .success ? value : nil
    }

    /// Several attributes in one question to the app; `nil` where it has none.
    func values(_ attributes: [String]) -> [CFTypeRef?] {
        AXUIElementSetMessagingTimeout(self, SystemAppOperator.readTimeout)
        var list: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(self, attributes as CFArray, [], &list) == .success, let values = list as? [AnyObject],
              values.count == attributes.count else { return attributes.map { _ in nil } }
        return values.map { value in
            if CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetType(value as! AXValue) == .axError { return nil }
            return value is NSNull ? nil : value
        }
    }

    func element(_ attribute: String) -> AXUIElement? {
        guard let value = value(attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    func elements(_ attribute: String) -> [AXUIElement] { value(attribute).flatMap(SystemAccessibilityFrontReader.axElements) ?? [] }

    func first(_ count: Int, _ attribute: String) -> [AXUIElement] {
        AXUIElementSetMessagingTimeout(self, SystemAppOperator.readTimeout)
        var values: CFArray?
        return AXUIElementCopyAttributeValues(self, attribute as CFString, 0, count, &values) == .success ? values as? [AXUIElement] ?? [] : []
    }

    func count(_ attribute: String) -> Int? {
        AXUIElementSetMessagingTimeout(self, SystemAppOperator.readTimeout)
        var count: CFIndex = 0
        return AXUIElementGetAttributeValueCount(self, attribute as CFString, &count) == .success ? count : nil
    }

    var actions: Set<String> {
        AXUIElementSetMessagingTimeout(self, SystemAppOperator.readTimeout)
        var names: CFArray?
        guard AXUIElementCopyActionNames(self, &names) == .success else { return [] }
        return Set(names as? [String] ?? [])
    }

    var answers: Bool {
        AXUIElementSetMessagingTimeout(self, SystemAppOperator.readTimeout)
        var role: CFTypeRef?
        return AXUIElementCopyAttributeValue(self, "AXRole" as CFString, &role) != .cannotComplete
    }

    func isSettable(_ attribute: String) -> Bool {
        AXUIElementSetMessagingTimeout(self, SystemAppOperator.readTimeout)
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(self, attribute as CFString, &settable) == .success && settable.boolValue
    }
}
