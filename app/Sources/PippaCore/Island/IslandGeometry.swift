import CoreGraphics

/// Where Pippa Island lives on a display. Global AppKit coordinates (origin bottom left, y up).
public enum IslandPlacement: Equatable, Sendable {
    /// Hanging from the camera housing: `housing` is its bounding box, `screen` the display's frame.
    case notch(housing: CGRect, screen: CGRect)
    /// Under the menu bar symbol `anchor`, kept inside `visible` (the display's `visibleFrame`).
    case menuBar(anchor: CGRect, visible: CGRect)

    public var isNotch: Bool { if case .notch = self { true } else { false } }
}

/// The black shape at one moment: a rectangle with rounded lower corners. At the notch it is flush with the top of
/// the display and meets the menu bar with concave flares; under the menu bar symbol it floats with four round corners.
public struct IslandSilhouette: Equatable, Sendable {
    public var rect: CGRect
    public var radius: CGFloat
    /// Width of the concave flares beside the top edge (notch only, 0 while the shape is inside the housing).
    public var flare: CGFloat
    public var hangsFromTop: Bool

    /// Apple's continuous squircle corner extent factor (`1.52866483 × radius`).
    private static let continuityFactor: CGFloat = 1.52866483
    /// Tangential handle ratio for concave notch shoulder flares (slightly softer than a circular quadrant).
    private static let flareHandle: CGFloat = 0.58

    /// The outline in global coordinates; `offset` moves it into a window (pass the window origin).
    public func path(offset: CGPoint = .zero) -> CGPath {
        let r = rect.offsetBy(dx: -offset.x, dy: -offset.y)
        let path = CGMutablePath()
        guard r.width > 0.01, r.height > 0.01 else { return path }
        guard hangsFromTop else {
            let maxExtent = min(r.width / 2, r.height / 2)
            let radius = min(self.radius, maxExtent)
            guard radius > 0.01 else {
                path.addRect(r)
                return path
            }
            let (extent, smoothness) = Self.cornerProfile(radius: radius, maxExtent: maxExtent)
            path.move(to: CGPoint(x: r.minX + extent, y: r.maxY))
            path.addLine(to: CGPoint(x: r.maxX - extent, y: r.maxY))
            Self.addContinuousCorner(to: path, vertex: CGPoint(x: r.maxX, y: r.maxY),
                                     inward: CGPoint(x: -1, y: 0), outward: CGPoint(x: 0, y: -1),
                                     radius: radius, smoothness: smoothness)
            path.addLine(to: CGPoint(x: r.maxX, y: r.minY + extent))
            Self.addContinuousCorner(to: path, vertex: CGPoint(x: r.maxX, y: r.minY),
                                     inward: CGPoint(x: 0, y: 1), outward: CGPoint(x: -1, y: 0),
                                     radius: radius, smoothness: smoothness)
            path.addLine(to: CGPoint(x: r.minX + extent, y: r.minY))
            Self.addContinuousCorner(to: path, vertex: CGPoint(x: r.minX, y: r.minY),
                                     inward: CGPoint(x: 1, y: 0), outward: CGPoint(x: 0, y: 1),
                                     radius: radius, smoothness: smoothness)
            path.addLine(to: CGPoint(x: r.minX, y: r.maxY - extent))
            Self.addContinuousCorner(to: path, vertex: CGPoint(x: r.minX, y: r.maxY),
                                     inward: CGPoint(x: 0, y: -1), outward: CGPoint(x: 1, y: 0),
                                     radius: radius, smoothness: smoothness)
            path.closeSubpath()
            return path
        }
        let f = min(flare, r.height / 2)
        let maxExtent = min(r.width / 2, max(0, r.height - f))
        let radius = min(self.radius, maxExtent)
        let (extent, smoothness) = Self.cornerProfile(radius: radius, maxExtent: maxExtent)
        let k = f * Self.flareHandle

        path.move(to: CGPoint(x: r.minX - f, y: r.maxY))
        path.addLine(to: CGPoint(x: r.maxX + f, y: r.maxY))
        if f > 0.01 {
            path.addCurve(to: CGPoint(x: r.maxX, y: r.maxY - f),
                          control1: CGPoint(x: r.maxX + f - k, y: r.maxY),
                          control2: CGPoint(x: r.maxX, y: r.maxY - f + k))
        }
        path.addLine(to: CGPoint(x: r.maxX, y: r.minY + extent))
        if radius > 0.01 {
            Self.addContinuousCorner(to: path, vertex: CGPoint(x: r.maxX, y: r.minY),
                                     inward: CGPoint(x: 0, y: 1), outward: CGPoint(x: -1, y: 0),
                                     radius: radius, smoothness: smoothness)
        }
        path.addLine(to: CGPoint(x: r.minX + extent, y: r.minY))
        if radius > 0.01 {
            Self.addContinuousCorner(to: path, vertex: CGPoint(x: r.minX, y: r.minY),
                                     inward: CGPoint(x: 1, y: 0), outward: CGPoint(x: 0, y: 1),
                                     radius: radius, smoothness: smoothness)
        }
        path.addLine(to: CGPoint(x: r.minX, y: r.maxY - f))
        if f > 0.01 {
            path.addCurve(to: CGPoint(x: r.minX - f, y: r.maxY),
                          control1: CGPoint(x: r.minX, y: r.maxY - f + k),
                          control2: CGPoint(x: r.minX - f + k, y: r.maxY))
        }
        path.closeSubpath()
        return path
    }

    /// Computes clamped corner extent and squircle smoothness `0...1` (0 = circular pill, 1 = full Apple continuous corner).
    private static func cornerProfile(radius: CGFloat, maxExtent: CGFloat) -> (extent: CGFloat, smoothness: CGFloat) {
        guard radius > 0.01 else { return (0, 0) }
        let full = radius * continuityFactor
        let extent = min(full, maxExtent)
        let smoothness = min(max((extent / radius - 1) / (continuityFactor - 1), 0), 1)
        return (extent, smoothness)
    }

    /// Appends a 3-cubic G2 continuous corner matching `CALayerCornerCurve.continuous` (`smoothness = 1`) and blending
    /// cleanly to a circular arc (`smoothness = 0`) when constrained to a pill half-height.
    private static func addContinuousCorner(to path: CGMutablePath, vertex: CGPoint,
                                            inward: CGPoint, outward: CGPoint,
                                            radius: CGFloat, smoothness: CGFloat) {
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * smoothness }
        func pt(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
            CGPoint(x: vertex.x + (u * inward.x + v * outward.x) * radius,
                    y: vertex.y + (u * inward.y + v * outward.y) * radius)
        }
        // Circular 3-cubic decomposition (0° → 22.5° → 67.5° → 90°) blended toward G2 squircle (extent 1.52866483 R).
        let c1u = mix(0.868678, 1.062742), c1v: CGFloat = 0
        let c2u = mix(0.738642, 0.837312), c2v = mix(0.025866, 0)
        let p1u = mix(0.617317, 0.631494), p1v = mix(0.076120, 0.074912)
        let c3u = mix(0.372288, 0.372824), c3v = mix(0.177614, 0.169060)

        path.addCurve(to: pt(p1u, p1v), control1: pt(c1u, c1v), control2: pt(c2u, c2v))
        path.addCurve(to: pt(p1v, p1u), control1: pt(c3u, c3v), control2: pt(c3v, c3u))
        path.addCurve(to: pt(0, mix(1, continuityFactor)), control1: pt(c2v, c2u), control2: pt(c1v, c1u))
    }

    /// Hit area: inside the shape, flares excluded.
    public func contains(_ point: CGPoint) -> Bool { path().contains(point) && rect.contains(point) }
}

/// Frames of Pippa Island. Pure functions of the display's public geometry (`NSScreen.frame`, `safeAreaInsets.top`,
/// `auxiliaryTopLeftArea`, `auxiliaryTopRightArea`, `visibleFrame`) and the menu bar symbol, so checks can run them
/// for any Mac. Three resting shapes: `rest` (Pippa's mark just left of the housing, or nothing), `compact` (a wing on
/// the left of the housing, or a small capsule under the symbol) and `open` (the panel).
///
/// At the notch Pippa keeps to the left of the housing: tools like tinyStats live on its right, and the menu bar
/// symbols there should stay readable. The shapes reach into the housing up to 6 pt from its right edge: there they
/// stay hidden in the camera cutout (their corner curves up before the housing's does), and a click anywhere on the
/// notch still opens the island. Open, the panel is centred on the housing; another notch tool right of it
/// (`notchTool`) stays in front of the panel.
public enum IslandGeometry {
    public static let openWidth: CGFloat = 380
    public static let cornerRadius: CGFloat = 22
    public static let wingRadius: CGFloat = 10
    public static let flare: CGFloat = 6
    /// Distance to the display's edges.
    public static let margin: CGFloat = 8
    /// Between the menu bar and a floating island.
    public static let menuBarGap: CGFloat = 6
    public static let capsuleHeight: CGFloat = 28
    /// Width of the wing left of the housing.
    public static let wingWidth: ClosedRange<CGFloat> = 40...260
    /// At rest at the notch: just Pippa's mark, left of the housing.
    public static let earWidth: CGFloat = 40
    public static let capsuleMaxWidth: CGFloat = 300

    /// The camera housing's bounding box, or nil on a display without one. The auxiliary areas are the menu bar parts
    /// left and right of the housing; AppKit reports them in global coordinates, some displays relative to the screen,
    /// so both are accepted.
    public static func housing(screen: CGRect, leftArea: CGRect?, rightArea: CGRect?, topInset: CGFloat) -> CGRect? {
        guard var left = leftArea, var right = rightArea, !left.isEmpty, !right.isEmpty, !screen.isEmpty,
              topInset.isFinite, topInset >= 16 else { return nil }
        if abs(left.maxY - screen.maxY) > 0.5, abs(left.maxY - screen.height) <= 0.5 {
            left = left.offsetBy(dx: screen.minX, dy: screen.minY)
            right = right.offsetBy(dx: screen.minX, dy: screen.minY)
        }
        guard abs(left.maxY - screen.maxY) <= 0.5, abs(right.maxY - screen.maxY) <= 0.5,
              left.minX >= screen.minX - 0.5, right.maxX <= screen.maxX + 0.5,
              right.minX - left.maxX >= 40 else { return nil }
        return CGRect(x: left.maxX, y: screen.maxY - topInset, width: right.minX - left.maxX, height: topInset)
    }

    /// Lower edge a floating island hangs from: just below the menu bar (the symbol is shorter than the bar).
    static func attachY(anchor: CGRect, visible: CGRect) -> CGFloat {
        min(anchor.minY, visible.maxY) - menuBarGap
    }

    /// At rest: Pippa's mark left of the housing (it takes a click there and on the notch); under the menu
    /// bar, a line with no height under the symbol.
    public static func rest(_ placement: IslandPlacement) -> CGRect {
        switch placement {
        case .notch:
            return compact(placement, width: earWidth)
        case .menuBar(let anchor, let visible):
            let x = min(max(anchor.minX, visible.minX + margin), visible.maxX - margin - anchor.width)
            return CGRect(x: x, y: attachY(anchor: anchor, visible: visible), width: anchor.width, height: 0)
        }
    }

    /// Working, needs you, done: `width` is the wing's width left of the housing at the notch, the whole capsule under
    /// the menu bar. The wing ends inside the housing, where no corner of it can show.
    public static func compact(_ placement: IslandPlacement, width: CGFloat) -> CGRect {
        switch placement {
        case .notch(let housing, let screen):
            let wing = min(max(width, wingWidth.lowerBound), wingWidth.upperBound, max(0, housing.minX - screen.minX - margin))
            return CGRect(x: housing.minX - wing, y: housing.minY, width: wing + housing.width - 6, height: housing.height)
        case .menuBar(let anchor, let visible):
            let width = min(max(width, capsuleHeight), capsuleMaxWidth, visible.width - 2 * margin)
            let top = attachY(anchor: anchor, visible: visible)
            return CGRect(x: clampedX(center: anchor.midX, width: width, in: visible), y: top - capsuleHeight,
                          width: width, height: capsuleHeight)
        }
    }

    /// The open panel, `contentHeight` tall below the housing (or below the menu bar). At the notch it is centred on
    /// the housing, and the row left of the housing holds Pippa's mark and name.
    public static func open(_ placement: IslandPlacement, contentHeight: CGFloat) -> CGRect {
        switch placement {
        case .notch(let housing, let screen):
            let width = min(openWidth, screen.width - 2 * margin)
            let height = housing.height + max(0, contentHeight)
            return CGRect(x: clampedX(center: housing.midX, width: width, in: screen), y: screen.maxY - height,
                          width: width, height: height)
        case .menuBar(let anchor, let visible):
            let width = min(openWidth, visible.width - 2 * margin)
            let top = attachY(anchor: anchor, visible: visible)
            let height = min(max(0, contentHeight), max(0, top - visible.minY - margin))
            return CGRect(x: clampedX(center: anchor.midX, width: width, in: visible), y: top - height,
                          width: width, height: height)
        }
    }

    /// Which of another app's windows (global AppKit frames of on-screen windows at menu bar level or above, none of
    /// Pippa's) is a notch tool right of the housing, like tinyStats: it hangs from the top of the display, starts in the
    /// housing or right at its edge as notch tools do, and continues to its right. Menu bar symbols keep a gap to the
    /// housing; overlays as wide as half the display are no notch tool. Using `lastIndex` orders the open panel behind
    /// all right-side notch tools (window lists arrive front-to-back).
    public static func notchTool(_ placement: IslandPlacement, windows: [CGRect]) -> Int? {
        guard case .notch(let housing, let screen) = placement else { return nil }
        return windows.lastIndex { w in
            abs(w.maxY - screen.maxY) <= 2 && w.width < screen.width / 2
                && w.minX <= housing.maxX + 2 && w.maxX > housing.maxX + 8
        }
    }

    /// Whether a file drag at `point` (global AppKit coordinates) on `screen` is heading for the island. Uses a
    /// horizontal proximity funnel centered on the housing or menu bar symbol, with hysteresis once already open.
    public static func isNearDrag(point: CGPoint, placement: IslandPlacement, screen: CGRect, alreadyOpen: Bool) -> Bool {
        let anchorPoint: CGPoint
        switch placement {
        case .notch(let housing, _): anchorPoint = CGPoint(x: housing.midX, y: housing.midY)
        case .menuBar(let anchor, _): anchorPoint = CGPoint(x: anchor.midX, y: anchor.midY)
        }
        guard screen.contains(point), screen.contains(anchorPoint) else { return false }
        let reachY: CGFloat = alreadyOpen ? 240 : 150
        let reachX: CGFloat = alreadyOpen ? 420 : 320
        return point.y >= screen.maxY - reachY && abs(point.x - anchorPoint.x) <= reachX
    }

    private static func clampedX(center: CGFloat, width: CGFloat, in bounds: CGRect) -> CGFloat {
        let low = bounds.minX + margin, high = bounds.maxX - margin - width
        return min(max((center - width / 2).rounded(), low), max(low, high))
    }

    /// The shape between `from` (rest or compact) and `to` (compact or open) at `progress` 0...1. Width leads height
    /// (`IslandChoreography.widthProgress`); the top edge stays where both shapes have it.
    public static func silhouette(_ placement: IslandPlacement, from: CGRect, to: CGRect, progress: CGFloat) -> IslandSilhouette {
        let p = min(max(progress, 0), 1)
        let w = IslandChoreography.widthProgress(p)
        func mix(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
        let minX = mix(from.minX, to.minX, w), maxX = mix(from.maxX, to.maxX, w)
        let maxY = mix(from.maxY, to.maxY, p), minY = mix(from.minY, to.minY, p)
        let rect = CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
        switch placement {
        case .notch(let housing, _):
            func radius(_ r: CGRect) -> CGFloat { r.height > housing.height + 1 ? cornerRadius : wingRadius }
            // The flare beside the left edge; the right one lies inside the housing until the panel opens.
            let flare = max(0, min(Self.flare, housing.minX - rect.minX, rect.maxX - housing.minX))
            return IslandSilhouette(rect: rect, radius: mix(radius(from), radius(to), p), flare: flare, hangsFromTop: true)
        case .menuBar:
            return IslandSilhouette(rect: rect, radius: min(cornerRadius, rect.height / 2, rect.width / 2), flare: 0, hangsFromTop: false)
        }
    }

    /// One window large enough for every shape in `rects` (and the flares and optional ambient shadow beside them), in
    /// whole points. On `.notch`, top stays pinned flush to `screen.maxY` even with `shadowOutset > 0`; on `.menuBar`,
    /// top outset is capped to `menuBarGap` so the `.statusBar`-level window never overlaps the menu bar, while bottom
    /// adds extra room for the downward shadow offset.
    public static func windowFrame(_ placement: IslandPlacement, covering rects: [CGRect], shadowOutset: CGFloat = 0) -> CGRect {
        let union = rects.dropFirst().reduce(rects.first ?? .zero) { $0.union($1) }
        let shadow = max(0, shadowOutset)
        let sideOutset = (placement.isNotch ? flare : 0) + shadow
        let topOutset = placement.isNotch ? 0 : min(shadow, menuBarGap)
        let bottomOutset = shadow > 0 ? shadow + 10 : 0
        let minX = (union.minX - sideOutset).rounded(.down), maxX = (union.maxX + sideOutset).rounded(.up)
        let minY = (union.minY - bottomOutset).rounded(.down), maxY = (union.maxY + topOutset).rounded(.up)
        return CGRect(x: minX, y: minY, width: maxX - minX, height: max(1, maxY - minY))
    }
}
