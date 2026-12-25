import AppKit

/// What happens on screen without a focus moving there, said by VoiceOver: an answer is finished, a question waits,
/// something was undone.
@MainActor
enum Spoken {
    /// `AccessibilityChecks` listens here.
    static var heard: ((String) -> Void)?

    static func say(_ text: String, priority: NSAccessibilityPriorityLevel = .high) {
        heard?(text)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: priority.rawValue])
    }
}
