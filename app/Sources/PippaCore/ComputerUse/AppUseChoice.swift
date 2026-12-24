import Foundation

/// Choosing an option of a pop-up or menu button that has to be opened first. Its order, apart from macOS so that it can
/// be checked: Stop and pause count before each press, only the option on the card is pressed, and once something was
/// pressed nobody says that nothing happened unless the menu showed what the press did.
public struct AppUseChoice<Item> {
    public typealias Option = (title: String, enabled: Bool, item: Item)
    /// Empty: no menu is open.
    var options: () -> [Option]
    /// Presses the control. An app may answer only once its menu is closed again, so silence is no failure.
    var open: () throws -> Void
    /// Waits until the menu shows, for a while.
    var settle: () -> Void
    var press: (Item) throws -> Void
    /// Closes the menu and waits until it is gone, for a while.
    var close: () -> Void
    var go: () -> Bool

    public init(options: @escaping () -> [Option], open: @escaping () throws -> Void, settle: @escaping () -> Void, press: @escaping (Item) throws -> Void,
                close: @escaping () -> Void, go: @escaping () -> Bool) {
        self.options = options; self.open = open; self.settle = settle; self.press = press; self.close = close; self.go = go
    }

    /// The title of the option that was pressed.
    public func choose(_ option: String) throws -> String {
        if options().isEmpty {
            guard go() else { throw AppUseError.interrupted }
            try open()
            settle()
        }
        let now = options()
        // It was pressed and is no menu, or one that Pippa can't see.
        guard !now.isEmpty else { throw AppUseError.unclear }
        guard let match = AppUseMenu.exact(option, in: now.map(\.title)), let found = now.first(where: { $0.title == match }), found.enabled else {
            away()
            throw AppUseError.noSuchItem(now.filter(\.enabled).map(\.title))
        }
        // The menu may have taken seconds to open.
        guard go() else { away(); throw AppUseError.interrupted }
        try press(found.item)
        return match
    }

    /// Nobody is told that she stopped while the menu still stands there.
    private func away() { for _ in 0..<3 where !options().isEmpty { close() } }
}
