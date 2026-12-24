import Foundation

/// Names of menu items, matched the way a person would: without case, accents, a trailing "…" or doubled spaces.
enum AppUseMenu {
    /// "File > Export To > PDF…" as its parts.
    static func path(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == ">" || $0 == "›" || $0 == "→" }).map { AppUseText.line(String($0)) }.filter { !$0.isEmpty }
    }

    static func key(_ title: String) -> String {
        var text = AppUseText.folded(title)
        while let last = text.last, last == "." || last == "…" || last == " " { text.removeLast() }
        return text
    }

    /// Only the whole name. For options that are first seen once the pop-up is open: nothing but the name on the card may run.
    static func exact(_ title: String, in options: [String]) -> String? {
        let wanted = key(title)
        let same = options.filter { key($0) == wanted }
        return !wanted.isEmpty && same.count == 1 ? same[0] : nil
    }

    /// For what the AI asks for, before the card: the exact name, else the only one that starts with it. Two that fit are
    /// none. After the card only the very title on it counts.
    static func match(_ title: String, in options: [String]) -> String? {
        let wanted = key(title)
        guard !wanted.isEmpty else { return nil }
        if options.contains(where: { key($0) == wanted }) { return exact(title, in: options) }
        let near = options.filter { key($0).hasPrefix(wanted) }
        return near.count == 1 ? near[0] : nil
    }

    /// A menu command goes to the window with the keyboard or to the main one. An app in the background may name two
    /// different ones: a window it opens itself becomes the main one, and the keyboard stays with the old one. Only where
    /// every window it names is the one that was seen does the card say where the command goes.
    static func goes<Window: Equatable>(to seen: Window, focused: Window?, main: Window?) -> Bool {
        [focused, main].allSatisfy { $0 == nil || $0 == seen }
    }
}
