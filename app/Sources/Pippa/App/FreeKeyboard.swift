import AppKit
import CoreGraphics

/// Whether something that arrives by itself (a card with a field) may take the keyboard. A list of what is allowed: only
/// where nothing in the window has it, or where the question field has it, is empty, and nobody typed a moment ago.
@MainActor
enum FreeKeyboard {
    /// Seconds since a key was pressed on this Mac; checks set their own.
    static var sinceLastKey: () -> TimeInterval = { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) }
    /// Long enough that the next letter of a word never lands in the card.
    static let pause: TimeInterval = 1.5

    static func isFree(_ chat: ChatModel = .shared) -> Bool {
        guard !PaletteModel.shared.isOpen, !ComposerMenu.shared.isOpen, !VoiceInputModel.shared.isActive,
              NSApp.modalWindow == nil, RunLoop.main.currentMode != .eventTracking,
              let window = NSApp.keyWindow ?? NSApp.windows.first(where: \.isKeyWindow), window.attachedSheet == nil,
              sinceLastKey() > pause else { return false }
        guard let has = window.firstResponder, has !== window else { return true }
        return chat.composerHasKeyboard && chat.composer.isEmpty && (has as? NSTextView).map { $0.string.isEmpty && !$0.hasMarkedText() } == true
    }
}
