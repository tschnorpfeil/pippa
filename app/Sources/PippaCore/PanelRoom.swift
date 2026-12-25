import Foundation

/// Who gets how much of the chat window: the conversation list, the conversation, and the panel beside it.
public enum PanelRoom {
    /// Below this window width the conversation list and the panel take turns: there is room for one of them.
    public static let compactBelow: CGFloat = 1100
    public static let minPanel: CGFloat = 320
    public static let maxPanel: CGFloat = 760
    /// The conversation beside the open panel never gets narrower. In a window too small for both, the panel covers it.
    public static let minConversation: CGFloat = 420
    /// The list as Pippa opens it; the person may drag it wider.
    public static let list: CGFloat = 248

    /// What the list leaves to the other two.
    private static func rest(window: CGFloat, list: CGFloat) -> CGFloat { window - (window < compactBelow ? 0 : list) }

    public static func covers(window: CGFloat, list: CGFloat) -> Bool { rest(window: window, list: list) < minConversation + minPanel }

    /// The panel's widest: the conversation keeps its minimum, and so does the list where both are shown.
    public static func limit(window: CGFloat, list: CGFloat) -> CGFloat {
        covers(window: window, list: list) ? window : min(maxPanel, rest(window: window, list: list) - minConversation)
    }
}
