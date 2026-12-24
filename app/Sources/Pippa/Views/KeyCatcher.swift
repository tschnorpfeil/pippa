import AppKit
import SwiftUI

/// Plain keys for a page without a text field, whatever has the focus on it. Typing in a field, a sheet over the window
/// and other windows are left alone.
struct KeyCatcher: NSViewRepresentable {
    /// Returns whether the key was used.
    var handle: @MainActor (NSEvent) -> Bool

    func makeNSView(context: Context) -> Catcher { Catcher() }
    func updateNSView(_ view: Catcher, context: Context) { view.handle = handle }
    static func dismantleNSView(_ view: Catcher, coordinator: ()) { view.stop() }

    final class Catcher: NSView {
        var handle: (@MainActor (NSEvent) -> Bool)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                self?.take(event) == true ? nil : event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        func take(_ event: NSEvent) -> Bool {
            guard let window, event.window === window, window.attachedSheet == nil,
                  (window.firstResponder as? NSText)?.isEditable != true else { return false }
            return handle?(event) == true
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
