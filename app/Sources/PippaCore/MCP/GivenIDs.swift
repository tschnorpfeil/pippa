import Foundation

/// The ids Pippa gave the AI since she started: in a list a tool returned, or with something the person picked with @.
/// Only of those can a reader say "it is no longer there". Anything else the model made up ("1", "2").
enum GivenIDs {
    private static let given = Given()

    static func give(_ id: String?) { if let id, !id.isEmpty { given.insert(id) } }
    static func gave(_ id: String) -> Bool { given.contains(id) }

    /// What to do instead, in words a small model can follow. `list`: the call that lists.
    static func unknown(_ id: String, list: String) -> String {
        (id.allSatisfy(\.isWhitespace) ? "id is empty. Leave it out" : "“\(id.prefix(40))” is not an id from Pippa")
            + ". First call \(list), then copy the id from that list."
    }

    private final class Given: @unchecked Sendable {
        private let lock = NSLock()
        private var ids: Set<String> = []
        func insert(_ id: String) { lock.withLock { _ = ids.insert(id) } }
        func contains(_ id: String) -> Bool { lock.withLock { ids.contains(id) } }
    }
}
