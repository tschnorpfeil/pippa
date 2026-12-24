import Foundation

/// Where the island's next event comes from. It reads only what macOS already allows and has no way to ask for more.
public protocol IslandEventSource: Sendable {
    /// Events that touch `interval`; empty without the permission or when nothing can be read.
    func events(in interval: DateInterval) async -> [CalendarEvent]
}

/// Apple's Calendar on this Mac.
public struct SystemIslandEvents: IslandEventSource {
    private let integrations: any AppIntegrations
    public init(_ integrations: any AppIntegrations = SystemIntegrations()) { self.integrations = integrations }

    public func events(in interval: DateInterval) async -> [CalendarEvent] {
        guard await integrations.access(.calendar) == .granted else { return [] }
        return (try? await integrations.events(in: interval, limit: 50))?.events ?? []
    }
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
        self.id = id; self.title = title; self.start = start; self.end = end; self.place = place; self.join = join
    }

    /// `nil`: nothing to be on time for (all day, cancelled, declined).
    public init?(_ event: CalendarEvent) {
        guard !event.allDay, event.status != .cancelled, !event.declined else { return nil }
        let join = [event.url, event.location, event.notes].lazy.compactMap { $0.flatMap(Self.meeting) }.first
        let place = event.location.map { RoutineText.cleanLine($0, fallback: "", limit: 80) }.flatMap { $0.isEmpty || $0.contains("://") ? nil : $0 }
        self.init(id: "\(event.id) \(event.start.timeIntervalSinceReferenceDate)", title: RoutineText.cleanLine(event.title, fallback: "", limit: 120),
                  start: event.start, end: event.end, place: place, join: join)
    }

    /// The first link to a known meeting service near the top of `text`.
    private static func meeting(in text: String) -> URL? {
        for part in text.prefix(20_000).split(whereSeparator: { $0.isWhitespace || "<>\"'".contains($0) }) {
            guard let at = part.range(of: "https://", options: .caseInsensitive) else { continue }
            if let url = UpcomingMeetingPrepBuilder.extractJoinLineURL(from: "• Join: " + part[at.lowerBound...]) { return url }
        }
        return nil
    }
}
