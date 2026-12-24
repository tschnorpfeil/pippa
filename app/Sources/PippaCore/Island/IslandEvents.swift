import Foundation

/// Where the island's next event comes from. It reads only what macOS already allows and has no way to ask for more.
/// Which events count and where Join leads is decided behind it (`IslandEventReader.swift`), so that another reader of the
/// day can take its place as a whole.
public protocol IslandEventSource: Sendable {
    /// Events to be on time for that touch `interval`; empty without the permission or when nothing can be read.
    func events(in interval: DateInterval) async -> [IslandEvent]
}

/// An event as the island shows it. Title and place come from other people: one line, nothing invisible.
public struct IslandEvent: Sendable, Equatable, Identifiable {
    /// One occurrence of a series.
    public let id: String
    public let title: String
    public let start: Date
    public let end: Date
    public let place: String?
    /// Only a link to a known meeting service; anyone can write into an invitation.
    public let join: URL?

    public init(id: String, title: String, start: Date, end: Date, place: String? = nil, join: URL? = nil) {
        self.id = id; self.title = RoutineText.cleanLine(title, fallback: "", limit: 120); self.start = start; self.end = end
        self.place = place.map { RoutineText.cleanLine($0, fallback: "", limit: 80) }.flatMap { $0.isEmpty || $0.contains("://") ? nil : $0 }
        self.join = join
    }
}
