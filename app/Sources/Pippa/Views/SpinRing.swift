import AppKit
import SwiftUI

/// A crisp arc that turns. The window server turns it: one drawn by SwiftUI kept the main thread busy a hundred times
/// a second for as long as an answer ran. Still with Reduce Motion and in snapshots.
struct SpinRing: NSViewRepresentable {
    var size: CGFloat = 12
    var lineWidth: CGFloat = 1.6
    var color: Color = Theme.accent
    /// How much of the ring the arc fills, and the seconds of one turn.
    var arc = 0.68
    var turn = 0.85

    func makeNSView(context: Context) -> SpinRingView { SpinRingView(arc: arc, turn: turn) }
    func updateNSView(_ view: SpinRingView, context: Context) { view.show(size: size, lineWidth: lineWidth, color: NSColor(color)) }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SpinRingView, context: Context) -> CGSize? { CGSize(width: size, height: size) }
}

final class SpinRingView: NSView {
    private let track = CAShapeLayer(), arc = CAShapeLayer()
    private var side: CGFloat = 0, line: CGFloat = 0, color = NSColor.clear
    private var turns: Bool { Theme.drawsGlass && !Theme.reduceMotion }

    private let share: Double, seconds: Double

    init(arc share: Double, turn seconds: Double) {
        (self.share, self.seconds) = (share, seconds)
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(false)
        for ring in [track, arc] { ring.fillColor = nil; ring.lineCap = .round; layer?.addSublayer(ring) }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    func show(size: CGFloat, lineWidth: CGFloat, color: NSColor) {
        guard size != side || lineWidth != line || color != self.color else { return }
        (side, line, self.color) = (size, lineWidth, color)
        refresh()
    }

    private func refresh() {
        // Snapshots draw views, not their layers (`draw`).
        for ring in [track, arc] { ring.isHidden = !Theme.drawsGlass }
        needsDisplay = true
        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            for (ring, end, alpha) in [(track, 1.0, 0.22), (arc, share, 1.0)] {
                ring.frame = bounds
                ring.path = CGPath(ellipseIn: bounds, transform: nil)
                ring.strokeEnd = end
                ring.lineWidth = line
                ring.strokeColor = color.withAlphaComponent(color.alphaComponent * alpha).cgColor
            }
        }
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        arc.removeAnimation(forKey: "turn")
        guard window != nil, turns else { return }
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.byValue = isFlipped ? 2 * Double.pi : -2 * Double.pi
        turn.duration = seconds
        turn.repeatCount = .infinity
        turn.isRemovedOnCompletion = false
        arc.add(turn, forKey: "turn")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !Theme.drawsGlass else { return }
        let centre = NSPoint(x: bounds.midX, y: bounds.midY)
        for (end, alpha) in [(1.0, 0.22), (share, 1.0)] {
            let ring = NSBezierPath()
            ring.appendArc(withCenter: centre, radius: side / 2, startAngle: 90, endAngle: 90 - 360 * end, clockwise: true)
            ring.lineWidth = line
            ring.lineCapStyle = .round
            color.withAlphaComponent(color.alphaComponent * alpha).setStroke()
            ring.stroke()
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
