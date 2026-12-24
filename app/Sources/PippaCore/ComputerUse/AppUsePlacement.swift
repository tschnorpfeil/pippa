import CoreGraphics

/// Where the line with Stop goes: next to the element Pippa uses, never on it, and always whole on the screen.
/// Pure geometry; every rectangle counts from the bottom left, as AppKit does.
public enum AppUsePlacement {
    public static let gap: CGFloat = 12
    public static let edge: CGFloat = 12

    /// From Accessibility's coordinates (from the top left of the main display) to AppKit's.
    public static func flipped(_ rect: CGRect, mainHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: mainHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// `element`: what must stay free. Without one, or when it leaves no room (a text that fills the screen), the bottom centre.
    public static func pill(_ size: CGSize, beside element: CGRect?, in screen: CGRect) -> CGRect {
        let room = screen.insetBy(dx: edge, dy: edge)
        func clamped(_ x: CGFloat, _ y: CGFloat) -> CGRect {
            CGRect(x: min(max(x, room.minX), max(room.minX, room.maxX - size.width)), y: min(max(y, room.minY), max(room.minY, room.maxY - size.height)),
                   width: size.width, height: size.height)
        }
        let bottom = clamped(room.midX - size.width / 2, room.minY)
        guard let element, element.intersects(screen) else { return bottom }
        // To the right first: below a field is usually the next one, and what is above or to the left names it.
        let places = [clamped(element.maxX + gap, element.midY - size.height / 2), clamped(element.midX - size.width / 2, element.minY - gap - size.height),
                      clamped(element.midX - size.width / 2, element.maxY + gap), clamped(element.minX - gap - size.width, element.midY - size.height / 2),
                      bottom, clamped(room.midX - size.width / 2, room.maxY - size.height)]
        return places.first { !$0.intersects(element.insetBy(dx: -gap / 2, dy: -gap / 2)) } ?? bottom
    }
}
