import CoreGraphics
import Foundation

/// The windows on this Space from front to back, as macOS lists them: number, owner and place, never a title or content.
public struct AppUseWindow: Sendable, Equatable {
    public var number: Int
    public var pid: pid_t
    public var layer: Int
    /// From the top left of the main display.
    public var bounds: CGRect
    public init(number: Int, pid: pid_t, layer: Int = 0, bounds: CGRect) { self.number = number; self.pid = pid; self.layer = layer; self.bounds = bounds }

    public static func onScreen() -> [AppUseWindow] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { window in
            guard let number = window[kCGWindowNumber as String] as? Int, let pid = window[kCGWindowOwnerPID as String] as? pid_t,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = (window[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }) else { return nil }
            return AppUseWindow(number: number, pid: pid, layer: window[kCGWindowLayer as String] as? Int ?? 0, bounds: bounds)
        }
    }

    /// The one on top at a point, Pippa's own overlay aside.
    public static func top(at point: CGPoint, in windows: [AppUseWindow], except own: Set<Int>) -> AppUseWindow? {
        windows.first { !own.contains($0.number) && $0.bounds.contains(point) }
    }
}

/// Holds the frame to its element: where the element was in its window when the step began.
public struct AppUseAnchor: Sendable, Equatable {
    public var window: AppUseWindow
    public var element: CGRect

    /// The app's frontmost window at the element, also while another app's window still covers it. `nil`: there is none.
    public init?(_ element: CGRect, of app: AppUseApp, in windows: [AppUseWindow]) {
        guard let window = windows.first(where: { $0.pid == app.pid && $0.bounds.contains(CGPoint(x: element.midX, y: element.midY)) }) else { return nil }
        self.window = window; self.element = element
    }

    /// Where the element is now. It goes where its window goes. `nil`: nobody can tell, so there is no frame: the window is
    /// closed, minimised or on another Space, it has another size and so another layout, or something covers the place.
    public func place(in windows: [AppUseWindow], except own: Set<Int> = []) -> CGRect? {
        guard let now = windows.first(where: { $0.number == window.number && $0.pid == window.pid }), now.bounds.size == window.bounds.size else { return nil }
        let moved = element.offsetBy(dx: now.bounds.minX - window.bounds.minX, dy: now.bounds.minY - window.bounds.minY)
        return AppUseWindow.top(at: CGPoint(x: moved.midX, y: moved.midY), in: windows, except: own)?.number == window.number ? moved : nil
    }
}
