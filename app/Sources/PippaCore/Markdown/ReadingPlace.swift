import Foundation

/// Where the reader is in a conversation. It follows the end while the end is in view; the first movement up, by
/// wheel, trackpad, key or scroll bar, ends that. Growing text, a resized window and the bounce at the end never do.
public struct ReadingPlace: Equatable, Sendable {
    public struct Geometry: Equatable, Sendable {
        /// The conversation's height, the part of it above the window, and the window's own size.
        public var content: Double, top: Double, height: Double, width: Double

        public init(content: Double, top: Double, height: Double, width: Double) {
            self.content = content; self.top = top; self.height = height; self.width = width
        }

        /// How much is still below the window.
        public var below: Double { content - top - height }
    }

    public private(set) var follows = true
    /// This close to the end counts as being there.
    static let near = 24.0

    public init() {}

    /// `byPerson`: wheel or trackpad are moving right now.
    public mutating func moved(from old: Geometry, to new: Geometry, byPerson: Bool = false) {
        // The scroll view itself moves the text when the window changes.
        guard old.width == new.width, old.height == new.height else { return }
        if new.top < old.top - 0.5 {
            // Rows that are laid out late, or something that went away, move the page up as well.
            guard byPerson || old.content == new.content else { return }
            // At the end the text only settles: a bounce, or a line that went away.
            if new.below > 1 { follows = false }
        } else if new.top > old.top + 0.5, new.below <= Self.near {
            follows = true
        }
    }

    /// A search opened a place further up.
    public mutating func leaveEnd() { follows = false }

    /// The person went to the end, asked something or opened another conversation.
    public mutating func toEnd() { follows = true }
}
