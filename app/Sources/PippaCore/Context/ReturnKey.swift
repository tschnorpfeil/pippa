import Foundation

/// What Return does in a field with a list under it. The field's keys, its "send" and its shortcut all ask here, so no key
/// gets past an open list.
public enum ReturnKey {
    public enum Meaning: Sendable, Equatable {
        /// The list keeps the key: it takes what is chosen, or nothing.
        case choose
        /// The list for what was just typed is on its way: it is waited for, and then asked again.
        case wait
        case send
    }

    /// Return and Enter on the keypad are one key, also with ⇧ or ⌘. ⌥Return is a new line.
    public static func isReturn(_ key: Character, option: Bool) -> Bool { !option && (key == "\r" || key == "\u{3}") }

    /// `asked`: the "@" or "/" being typed, `answered`: the one the list was made for, `hasList`: it shows something.
    public static func meaning(asked: ComposerTrigger?, answered: ComposerTrigger?, hasList: Bool) -> Meaning {
        guard let asked else { return .send }
        guard asked == answered else { return .wait }
        return hasList ? .choose : .send
    }
}
