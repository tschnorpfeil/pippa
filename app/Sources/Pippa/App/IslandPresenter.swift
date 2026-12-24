import AppKit
import PippaCore
import QuartzCore
import SwiftUI

/// Clear, borderless, non-activating window at menu bar level on every Space. It becomes key only while the island is
/// open (`allowsKey`), so the wing, the resting notch and a hover or drop never take focus from another app.
final class IslandPanel: NSPanel {
    var allowsKey = false

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        // Like the menu bar symbol, the island stays when the chat window is hidden with ⌘H.
        canHide = false
        isReleasedWhenClosed = false
        isMovable = false
        animationBehavior = .none
        appearance = NSAppearance(named: .darkAqua)
        title = "Pippa Island"
        setAccessibilityLabel("Pippa")
    }

    /// Checks only: stands in for the window server, which gives no window the keyboard while the screen is locked.
    var isKeyForCheck: Bool?
    override var isKeyWindow: Bool { isKeyForCheck ?? super.isKeyWindow }
    override func makeKeyAndOrderFront(_ sender: Any?) {
        if isKeyForCheck != nil { isKeyForCheck = allowsKey }
        super.makeKeyAndOrderFront(sender)
    }
    override func orderOut(_ sender: Any?) {
        if isKeyForCheck != nil { isKeyForCheck = false }
        super.orderOut(sender)
    }

    var onResignKey: (() -> Void)?
    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }

    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// The wing or capsule: a click opens or closes the island, files dropped on it go to the next question.
/// Hover tracking is strictly passive and non-activating (never sets `allowsKey` or calls `makeKey`).
final class IslandHostingView<Content: View>: DropHostingView<Content> {
    var onClick: (() -> Void)?
    var onHover: ((Bool) -> Void)?
    private var hoverTrackingArea: NSTrackingArea?
    private var hovered = false

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea { removeTrackingArea(existing) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverTrackingArea = area
        if hovered {
            let inside: Bool
            if !isHiddenOrHasHiddenAncestor, let window, window.isVisible {
                let mouse = convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
                inside = bounds.contains(mouse)
            } else {
                inside = false
            }
            if !inside {
                hovered = false
                onHover?(false)
            }
        }
    }

    override func viewDidHide() {
        super.viewDidHide()
        if hovered {
            hovered = false
            onHover?(false)
        }
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        hovered = true
        onHover?(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        hovered = false
        onHover?(false)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) { onClick?() }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }
}

/// Draws the black silhouette and reveals the two contents inside it: the compact line, and the open panel.
final class IslandView: NSView {
    let compact: IslandHostingView<IslandCompactView>
    let panel: DropHostingView<IslandPanelView>
    /// Where the panel's lower edge is while its height springs: its last rows ride on it.
    let edge = IslandEdge()
    private weak var island: Island?
    private let clip = NSView()
    private var silhouette: IslandSilhouette?
    private var fillAlpha: CGFloat = 1
    private var openProgress: CGFloat = 0
    /// Tints the subtle OLED specular rim briefly emerald on `.done`.
    var statusTone: IslandStatus.Tone = .rest {
        didSet { if statusTone != oldValue { needsDisplay = true } }
    }
    /// Window origin in global coordinates; the geometry is global.
    private var origin = CGPoint.zero
    /// The open panel just became visible: only now can its question field take the keyboard.
    var onPanelShown: (() -> Void)?

    init(island: Island, onHeight: @escaping (CGFloat) -> Void) {
        self.island = island
        self.statusTone = island.status.tone
        compact = IslandHostingView(rootView: IslandCompactView(island: island))
        panel = DropHostingView(rootView: IslandPanelView(island: island, chat: .shared, setup: .shared, approvals: .shared,
                                                          edge: edge, onHeight: onHeight))
        super.init(frame: .zero)
        wantsLayer = true
        clip.wantsLayer = true
        clip.layer?.masksToBounds = true
        clip.layer?.cornerCurve = .continuous
        clip.autoresizesSubviews = false
        // Only `show` sizes the contents; their own sizing would fight the animation.
        compact.sizingOptions = []
        panel.sizingOptions = []
        clip.addSubview(compact)
        clip.addSubview(panel)
        compact.feedback = .island
        panel.feedback = .island
        compact.setAccessibilityLabel("Pippa")
        addSubview(clip)
    }

    required init?(coder: NSCoder) { nil }

    override var isOpaque: Bool { false }

    /// Lays out one moment: the compact shape `compactShape` (rest or wing, maybe mid-change) grown toward the open
    /// panel `openRect` by `open`. `compactTarget` is where the compact content sits; `compactAlpha` how much of it
    /// shows. `contentRect` holds the panel's content laid out at its own height (by default the open panel); its last
    /// rows follow the lower edge of `openRect` while the height springs (`IslandEdge`).
    func show(_ placement: IslandPlacement, compactShape: CGRect, compactTarget: CGRect, compactAlpha: CGFloat,
              open: CGFloat, openRect: CGRect, contentRect: CGRect? = nil, lag: CGFloat = 0, origin: CGPoint) {
        self.origin = origin
        openProgress = open
        if let tone = island?.status.tone { statusTone = tone }
        let shape = IslandGeometry.silhouette(placement, from: compactShape, to: openRect, progress: open)
        silhouette = shape
        var housingWidth: CGFloat?
        var row: IslandPanelView.MenuBarRow?
        switch placement {
        case .notch(let housing, _):
            // The row left of the housing, from the panel's left edge: everything right of it is the camera or beyond.
            row = IslandPanelView.MenuBarRow(height: housing.height, besideHousing: max(0, openRect.maxX - housing.minX))
            // Grows out of the black housing: it is black from the start.
            fillAlpha = 1
            housingWidth = housing.width
            clip.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        case .menuBar:
            fillAlpha = max(min(1, compactShape.height / IslandGeometry.capsuleHeight), IslandChoreography.backgroundAlpha(open))
            clip.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        }
        if compact.rootView.housingWidth != housingWidth {
            compact.rootView = IslandCompactView(island: compact.rootView.island, housingWidth: housingWidth)
        }
        if panel.rootView.menuBarRow != row {
            var view = panel.rootView
            view.menuBarRow = row
            panel.rootView = view
        }
        needsDisplay = true
        let body = shape.rect.offsetBy(dx: -origin.x, dy: -origin.y)
        clip.frame = body
        clip.layer?.cornerRadius = min(shape.radius, body.width / 2, body.height / 2)
        clip.isHidden = body.width < 1 || body.height < 1
        // At the notch her mark travels with the left edge, in the closed island's line and in the panel's row alike.
        let inset = IslandStyle.wingInset + (IslandStyle.padding - IslandStyle.wingInset) * min(max(open, 0), 1)
        let travel = placement.isNotch ? shape.rect.minX - compactShape.minX + inset - IslandStyle.wingInset : 0
        let headerShift = placement.isNotch ? shape.rect.minX + inset - (openRect.minX + IslandStyle.padding) : 0
        compact.frame = compactTarget.offsetBy(dx: travel - shape.rect.minX, dy: -shape.rect.minY)
        // Zero-blink morph on `.notch`: keep Pippa's mark visible smoothly across 0.20 → 0.55 while the drawer below
        // waits for `contentAlpha(open)` and settles via `edge.drawerOffset` (leaving `menuBarRow` pinned in place).
        let content = contentRect ?? openRect
        panel.frame = NSRect(x: content.minX - shape.rect.minX, y: content.minY - shape.rect.minY,
                             width: content.width, height: content.height)
        let drawerOffset = IslandChoreography.contentDrop(open)
        let drawerAlpha: CGFloat
        if placement.isNotch {
            compact.alphaValue = compactAlpha * (1 - IslandChoreography.smoothstep(0.25, 0.58, open))
            panel.alphaValue = IslandChoreography.smoothstep(0.20, 0.55, open)
            drawerAlpha = IslandChoreography.contentAlpha(open)
        } else {
            compact.alphaValue = compactAlpha * IslandChoreography.compactAlpha(open)
            panel.alphaValue = IslandChoreography.contentAlpha(open)
            drawerAlpha = 1
        }
        compact.isHidden = compact.alphaValue < 0.01
        if edge.lag != lag { edge.lag = lag }
        if edge.headerShift != headerShift { edge.headerShift = headerShift }
        if edge.drawerOffset != drawerOffset { edge.drawerOffset = drawerOffset }
        if edge.drawerAlpha != drawerAlpha { edge.drawerAlpha = drawerAlpha }
        let hidden = open < 0.01
        let shown = panel.isHidden && !hidden
        panel.isHidden = hidden
        if shown { onPanelShown?() }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let silhouette, let context = NSGraphicsContext.current?.cgContext else { return }
        let shapePath = silhouette.path(offset: origin)
        guard !shapePath.isEmpty else { return }

        // Layer 1 + Layer 2: Soft OLED ambient shadow scaled by open (or fillAlpha on menuBar) + pure OLED black fill.
        let shadowStrength = silhouette.hangsFromTop ? openProgress : fillAlpha
        context.saveGState()
        if shadowStrength > 0.01 {
            context.setShadow(offset: CGSize(width: 0, height: -6), blur: 16,
                              color: NSColor.black.withAlphaComponent(0.42 * shadowStrength).cgColor)
        }
        context.addPath(shapePath)
        context.setFillColor(NSColor.black.withAlphaComponent(fillAlpha).cgColor)
        context.fillPath()
        context.restoreGState()

        // Layer 3: Subtle top-to-bottom specular inner hairline rim (fades into the top bezel on `.notch`,
        // traces full perimeter on `.menuBar`, and shimmers subtly emerald on `.done`).
        let rimStrength = silhouette.hangsFromTop ? max(0.35, openProgress) : fillAlpha
        guard rimStrength > 0.01 else { return }
        context.saveGState()
        context.addPath(shapePath)
        context.clip()
        context.addPath(shapePath)
        context.setLineWidth(2)
        context.replacePathWithStrokedPath()
        context.clip()

        let box = shapePath.boundingBoxOfPath
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let colors: [CGColor]
        let locations: [CGFloat]
        if statusTone == .done {
            let emerald = NSColor(srgbRed: 0x45 / 255.0, green: 0xD9 / 255.0, blue: 0x7F / 255.0, alpha: 1)
            if silhouette.hangsFromTop {
                colors = [
                    NSColor.white.withAlphaComponent(0).cgColor,
                    emerald.withAlphaComponent(0.24 * rimStrength).cgColor,
                    emerald.withAlphaComponent(0.10 * rimStrength).cgColor,
                ]
                locations = [0, 0.22, 1]
            } else {
                colors = [
                    emerald.withAlphaComponent(0.24 * rimStrength).cgColor,
                    emerald.withAlphaComponent(0.10 * rimStrength).cgColor,
                ]
                locations = [0, 1]
            }
        } else if silhouette.hangsFromTop {
            colors = [
                NSColor.white.withAlphaComponent(0).cgColor,
                NSColor.white.withAlphaComponent(0.16 * rimStrength).cgColor,
                NSColor.white.withAlphaComponent(0.06 * rimStrength).cgColor,
            ]
            locations = [0, 0.18, 1]
        } else {
            colors = [
                NSColor.white.withAlphaComponent(0.16 * rimStrength).cgColor,
                NSColor.white.withAlphaComponent(0.06 * rimStrength).cgColor,
            ]
            locations = [0, 1]
        }
        if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: locations) {
            context.drawLinearGradient(gradient, start: CGPoint(x: box.midX, y: box.maxY),
                                       end: CGPoint(x: box.midX, y: box.minY), options: [])
        }
        context.restoreGState()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = superview != nil
            ? convert(point, from: superview)
            : NSPoint(x: point.x - frame.origin.x, y: point.y - frame.origin.y)
        guard shapeContains(local) else { return nil }
        return super.hitTest(point)
    }

    /// How tall the black shape stands (checks).
    var shapeHeight: CGFloat { silhouette?.rect.height ?? 0 }

    /// Where her mark stands on the display in the closed island's line and in the panel's row (checks).
    var marks: (compact: CGFloat, panel: CGFloat) {
        (clip.frame.minX + compact.frame.minX + IslandStyle.wingInset, clip.frame.minX + panel.frame.minX + IslandStyle.padding + edge.headerShift)
    }

    func shapeContains(_ point: NSPoint) -> Bool {
        silhouette?.contains(CGPoint(x: point.x + origin.x, y: point.y + origin.y)) ?? false
    }
}

/// Moves the island between rest, compact and open: two critically damped springs on the display link, one for the
/// compact shape (rest ↔ wing, a longer or shorter line) and one for opening. Reversals keep value and velocity. Under
/// Reduce Motion the springs jump and the window only fades.
@MainActor
final class IslandPresenter: NSObject {
    let panel = IslandPanel()
    private(set) var view: IslandView!
    private(set) var placement: IslandPlacement?
    private(set) var isPresented = false
    private var compactFrom = CGRect.zero, compactTo = CGRect.zero
    private var alphaFrom: CGFloat = 0, alphaTo: CGFloat = 0
    private var wing = IslandSpring(value: 1)
    private var opening = IslandSpring()
    /// The open panel's content height, on its own spring: when what it shows grows or shrinks, the lower edge
    /// follows smoothly (0.32 s growing, 0.24 s shrinking), whatever the opening is doing.
    private var height = IslandSpring(value: 180, bounds: 0...10_000, tolerance: 0.25)
    /// The tallest the panel has been since its height last settled: the window and the content keep that size until
    /// then, so neither is resized on every frame.
    private var heightReach: CGFloat = 180
    /// The content's height changed while the island closed (`contentHeightChanged`).
    private var waitingHeight: Double?
    private var link: CADisplayLink?
    private var lastTick: CFTimeInterval = 0
    private var fadeToken = 0
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    /// Watches a press in another app until the button comes up (`pressedOutside`).
    private var pressWatch: Timer?
    /// The menu bar symbol: clicks there belong to its own toggle and never count as outside clicks.
    var sourceRect: () -> NSRect = { .zero }
    var onClosed: (() -> Void)?
    /// The close has finished: the island may move to another display now.
    var onIdle: (() -> Void)?
    var isIdle: Bool { !isPresented && opening.isSettled && opening.value == 0 && height.isSettled }
    /// Escape while open: true when it was used (a question declined), otherwise the island closes.
    var onEscape: (() -> Bool)?
    var reduceMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    init(island: Island) {
        super.init()
        view = IslandView(island: island) { [weak self] height in self?.contentHeightChanged(height) }
        panel.contentView = view
        view.compact.onClick = { [weak island] in island?.compactClicked() }
        view.compact.onHover = { [weak island] in island?.setCompactHovered($0) }
        view.compact.onDrop = { [weak island] in island?.attach($0) }
        view.panel.onDrop = { [weak island] in island?.attach($0) }
        view.onPanelShown = { [weak island] in island?.panelShown() }
        // Its key comes up in another window, unseen from here.
        panel.onResignKey = { [weak self] in self?.shortcutCameUp() }
    }

    func setStatusTone(_ tone: IslandStatus.Tone) {
        view.statusTone = tone
    }

    /// A new display or menu bar position: everything jumps to its resting place there.
    func place(_ placement: IslandPlacement?, compactWidth: CGFloat?) {
        guard placement != self.placement else { return }
        self.placement = placement
        guard let placement else {
            close(animated: false)
            panel.orderOut(nil)
            return
        }
        compactTo = target(placement, compactWidth)
        compactFrom = compactTo
        alphaTo = Self.compactAlpha(placement, compactWidth)
        alphaFrom = alphaTo
        wing.snap(to: 1)
        if !isPresented { opening.snap(to: 0) }
        render()
    }

    /// At the notch the mark stays visible at rest; under the menu bar the capsule leaves.
    private static func compactAlpha(_ placement: IslandPlacement, _ width: CGFloat?) -> CGFloat {
        width != nil || placement.isNotch ? 1 : 0
    }

    private func target(_ placement: IslandPlacement, _ width: CGFloat?) -> CGRect {
        width.map { IslandGeometry.compact(placement, width: $0) } ?? IslandGeometry.rest(placement)
    }

    /// The wing appears, changes width or goes back to rest; nil is rest.
    func setCompact(width: CGFloat?) {
        guard let placement else { return }
        let target = target(placement, width)
        let alpha = Self.compactAlpha(placement, width)
        guard target != compactTo || alpha != alphaTo else { return }
        compactFrom = currentCompact
        alphaFrom = currentCompactAlpha
        compactTo = target
        alphaTo = alpha
        wing.snap(to: 0)
        wing.move(to: 1, IslandSpring.opening, reduceMotion: reduceMotion())
        if wing.isSettled { render() } else { startLink() }
    }

    private var currentCompact: CGRect {
        guard let placement else { return compactTo }
        return IslandGeometry.silhouette(placement, from: compactFrom, to: compactTo, progress: wing.value).rect
    }

    private var currentCompactAlpha: CGFloat {
        let w = CGFloat(wing.value)
        let t = alphaTo > alphaFrom ? IslandChoreography.smoothstep(0.5, 1, w) : IslandChoreography.smoothstep(0, 0.4, w)
        return alphaFrom + (alphaTo - alphaFrom) * t
    }

    /// Opens the island; `key` makes it key for typing (the person asked for it). A question that opens it by itself
    /// does not take the keyboard from the app in front.
    func open(key: Bool) {
        guard let placement else { return }
        // Already open, with the keyboard where it should be: the window order stays, so the window list (a synchronous
        // `CGWindowListCopyWindowInfo`) is not read again. Opening and taking the keyboard still order it.
        if isPresented, !key || panel.isKeyWindow { return }
        panel.allowsKey = true
        if key { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
        keepBehindNotchTool(placement)
        guard !isPresented else { return }
        isPresented = true
        installMonitors()
        // Called back while it closed: the height that waited counts again.
        if let waiting = waitingHeight { contentHeightChanged(CGFloat(waiting)) }
        if reduceMotion() {
            opening.snap(to: 1)
            render()
            fade(from: 0)
        } else {
            cancelFade()
            opening.retarget(1, IslandSpring.opening)
            startLink()
        }
    }

    func close(animated: Bool = true) {
        guard isPresented else { return }
        isPresented = false
        removeMonitors()
        shortcutCameUp()
        // Still open while it closes: another notch tool stays in front.
        releaseKeyboard()
        onClosed?()
        if !animated {
            opening.snap(to: 0)
            settleClosed()
            render()
            onIdle?()
        } else if reduceMotion() {
            fade(from: 1, to: 0) { [weak self] in
                self?.opening.snap(to: 0)
                self?.settleClosed()
                self?.render()
                self?.panel.alphaValue = 1
                self?.onIdle?()
            }
        } else {
            cancelFade()
            opening.retarget(0, IslandSpring.closing)
            startLink()
        }
    }

    /// Stays open, but the app in front has the keyboard again: a window that stays on screen keeps it until it is ordered
    /// out once.
    func releaseKeyboard() {
        panel.allowsKey = false
        // Still open, a click into its field takes the keyboard again.
        defer { panel.allowsKey = isPresented }
        guard panel.isKeyWindow else { return }
        panel.orderOut(nil)
        panel.orderFrontRegardless()
        if let placement { keepBehindNotchTool(placement) }
    }

    /// The key of ⌘R while it is held down here. Its repeats do nothing: they would scroll through a text and replace it
    /// unread. And the keyboard stays until it is up: in the app in front, a browser, the next repeat reloads the page.
    private var heldKey: UInt16?
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func shortcutIsUp() async {
        if heldKey != nil { await withCheckedContinuation { waiting.append($0) } }
    }

    private func shortcutCameUp() {
        heldKey = nil
        let ready = waiting
        waiting = []
        ready.forEach { $0.resume() }
    }

    /// `true`: a repeat, which goes nowhere.
    private func isHeld(_ event: NSEvent) -> Bool {
        if event.type == .keyDown, event.isARepeat { return event.keyCode == heldKey }
        guard event.type == .keyUp || event.type == .keyDown else { return false }
        if event.keyCode == heldKey { shortcutCameUp() }
        if event.type == .keyDown, event.window === panel, event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "r" { heldKey = event.keyCode }
        return false
    }

    /// The pointer is over the island.
    var isPointerInside: Bool { view.shapeContains(panel.convertPoint(fromScreen: NSEvent.mouseLocation)) }

    /// Another notch tool right of the housing (like tinyStats) stays in front of the open panel: the panel goes right
    /// behind its window, at its level if that is lower. Without one the panel is back at menu bar level.
    private func keepBehindNotchTool(_ placement: IslandPlacement) {
        let windows = Self.otherWindows()
        guard let index = IslandGeometry.notchTool(placement, windows: windows.map(\.frame)) else {
            panel.level = .statusBar
            return
        }
        let tool = windows[index]
        panel.level = NSWindow.Level(rawValue: min(NSWindow.Level.statusBar.rawValue, tool.layer))
        panel.order(.below, relativeTo: tool.number)
    }

    /// Other apps' on-screen windows at menu bar level or above: their number, level and frame in global AppKit
    /// coordinates. These need no permission (window titles would).
    private static func otherWindows() -> [(number: Int, layer: Int, frame: CGRect)] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let top = NSScreen.screens.first?.frame.maxY else { return [] }
        let me = ProcessInfo.processInfo.processIdentifier
        return list.compactMap { info in
            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            guard (info[kCGWindowOwnerPID as String] as? Int32) != me, layer >= Int(CGWindowLevelForKey(.mainMenuWindow)),
                  let number = info[kCGWindowNumber as String] as? Int,
                  !["Window Server", "Dock"].contains(info[kCGWindowOwnerName as String] as? String ?? ""),
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds) else { return nil }
            // Window lists count from the top left of the main display, AppKit from its bottom left.
            return (number, layer, CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height))
        }
    }

    private func contentHeightChanged(_ newHeight: CGFloat) {
        let target = Double(newHeight)
        guard newHeight > 0, abs(target - height.target) > 0.5 else { return }
        // On its way out the shape only shrinks: a new height waits until it is closed.
        guard isPresented || opening.value == 0 else { waitingHeight = target; return }
        waitingHeight = nil
        heightReach = max(heightReach, CGFloat(height.value), newHeight)
        // Closed nothing shows it; under Reduce Motion sizes jump.
        let shown = isPresented || opening.value > 0
        if !shown || reduceMotion() {
            height.snap(to: target)
        } else {
            height.retarget(target, target > height.value ? IslandSpring.opening : IslandSpring.closing)
        }
        // Now, not with the next frame: the taller content is already drawn in this one.
        render()
        if !height.isSettled { startLink() }
    }

    // MARK: Drawing

    private func render() {
        guard let placement else { return }
        if wing.isSettled { compactFrom = compactTo; alphaFrom = alphaTo }
        if height.isSettled { heightReach = CGFloat(height.target) }
        let openRect = IslandGeometry.open(placement, contentHeight: CGFloat(height.value))
        let reach = IslandGeometry.open(placement, contentHeight: ceil(heightReach))
        let showsOpen = opening.value > 0 || opening.target > 0
        let showsShadow = showsOpen || (!placement.isNotch && (alphaTo > 0 || alphaFrom > 0))
        let frame = IslandGeometry.windowFrame(placement, covering: [compactFrom, compactTo] + (showsOpen ? [reach] : []),
                                               shadowOutset: showsShadow ? 18 : 0)
        if panel.frame != frame {
            panel.setFrame(frame, display: false)
            view.frame = NSRect(origin: .zero, size: frame.size)
        }
        view.show(placement, compactShape: currentCompact, compactTarget: compactTo, compactAlpha: currentCompactAlpha,
                  open: CGFloat(opening.value), openRect: openRect, contentRect: reach,
                  lag: CGFloat(height.value - height.target), origin: frame.origin)
        // At the notch the resting island hides in the housing and takes a click there; under the menu bar it leaves.
        let visible = placement.isNotch || alphaTo > 0 || alphaFrom > 0 || showsOpen
        if visible, !panel.isVisible { panel.orderFrontRegardless() }
        if !visible, panel.isVisible { panel.orderOut(nil) }
    }

    private func startLink() {
        guard !isFilmed else { return }
        if link == nil {
            let link = view.displayLink(target: self, selector: #selector(tick(_:)))
            link.isPaused = true
            link.add(to: .main, forMode: .common)
            self.link = link
        }
        guard let link, link.isPaused else { return }
        lastTick = CACurrentMediaTime()
        link.isPaused = false
    }

    @objc private func tick(_ link: CADisplayLink) {
        // Step by presented frame time; callback time jitters from frame to frame.
        let now = link.targetTimestamp
        advance(by: now - lastTick)
        lastTick = now
    }

    /// One frame. Also how checks film the island: they stop the display link (`isFilmed`) and step by hand.
    func advance(by interval: TimeInterval) {
        wing.advance(by: interval)
        opening.advance(by: interval)
        height.advance(by: interval)
        // Closed, nothing shows the height: it does not keep the island from going idle.
        if !isPresented, opening.isSettled, opening.value == 0 { settleClosed() }
        render()
        guard isStill else { return }
        link?.isPaused = true
        if isIdle { onIdle?() }
    }

    /// Nothing moves.
    var isStill: Bool { wing.isSettled && opening.isSettled && height.isSettled }
    var isFilmed = false { didSet { if isFilmed { link?.isPaused = true } } }

    /// Closed: the height is that of what the panel holds now.
    private func settleClosed() {
        height.snap(to: waitingHeight ?? height.target)
        waitingHeight = nil
    }

    /// A spring takes over from a fade that is still running (Reduce Motion switched off mid-way).
    private func cancelFade() {
        fadeToken += 1
        panel.alphaValue = 1
    }

    /// Reduce Motion: the window fades instead of the shape moving.
    private func fade(from start: CGFloat, to end: CGFloat = 1, completion: (@MainActor @Sendable () -> Void)? = nil) {
        fadeToken += 1
        let token = fadeToken
        panel.alphaValue = start
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            panel.animator().alphaValue = end
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.fadeToken == token else { return }
                completion?()
            }
        }
    }

    // MARK: Events while open

    private func installMonitors() {
        removeMonitors()
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        let local = NSEvent.addLocalMonitorForEvents(matching: clicks.union([.keyDown, .keyUp])) { [weak self] event in
            if MainActor.assumeIsolated({ self?.isHeld(event) == true }) { return nil }
            if event.type == .keyUp { return event }
            // Escape is the island's only when typed there; in the chat window it stays the chat's.
            let inPanel = event.window === self?.panel
            let escape = event.type == .keyDown && event.keyCode == 53 && inPanel
            if event.type == .keyDown, inPanel, event.isARepeat {
                let submit = (event.keyCode == 36 || event.keyCode == 76)
                    && event.modifierFlags.intersection([.command, .control, .option]).isEmpty
                // A held key can outlast the question it first answered.
                if (escape || submit), MainActor.assumeIsolated({ !Approvals.shared.questions.isEmpty }) {
                    return nil
                }
            }
            if event.type == .keyDown && !escape { return event }
            let location = event.locationInWindow
            MainActor.assumeIsolated {
                guard let self else { return }
                if escape {
                    if self.onEscape?() != true { self.close() }
                } else if inPanel {
                    if !self.view.shapeContains(location) { self.close() }
                } else if !self.sourceRect().contains(NSEvent.mouseLocation) {
                    self.close()
                }
            }
            return escape ? nil : event
        }
        // Clicks in other apps are always outside; only the menu bar symbol keeps them.
        let global = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, !self.sourceRect().contains(NSEvent.mouseLocation) else { return }
                if event.type == .leftMouseDown { self.pressedOutside() } else { self.close() }
            }
        }
        monitors = [local, global].compactMap { $0 }
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.close()
            }
        })
    }

    /// A press in another app may be the start of a drag onto the island ("drop a file here"), so the island waits for
    /// the button to come up: a plain click closes it then, and so does a drag that ends anywhere else. A drag that
    /// ends on the island leaves it open with the files.
    func pressedOutside() {
        let drags = NSPasteboard(name: .drag).changeCount
        pressWatch?.invalidate()
        pressWatch = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, NSEvent.pressedMouseButtons & 1 == 0 else { return }
                self.pressWatch?.invalidate()
                self.pressWatch = nil
                let dragged = NSPasteboard(name: .drag).changeCount != drags
                let onIsland = self.view.shapeContains(self.panel.convertPoint(fromScreen: NSEvent.mouseLocation))
                if !(dragged && onIsland) { self.close() }
            }
        }
    }

    private func removeMonitors() {
        pressWatch?.invalidate()
        pressWatch = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        observers.removeAll()
    }
}
