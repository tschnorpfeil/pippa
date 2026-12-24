import Foundation

// Goes as a whole once the start page's reader and its rules for meeting links (`DaySource`, `MeetingLink`) are here: what
// is left to write then is one `IslandEventSource` that hands their events on.

/// Apple's Calendar on this Mac.
public struct SystemIslandEvents: IslandEventSource {
    private let integrations: any AppIntegrations
    public init(_ integrations: any AppIntegrations = SystemIntegrations()) { self.integrations = integrations }

    public func events(in interval: DateInterval) async -> [IslandEvent] {
        guard await integrations.access(.calendar) == .granted else { return [] }
        return ((try? await integrations.events(in: interval, limit: 50))?.events ?? []).compactMap(IslandEvent.init)
    }
}

extension IslandEvent {
    /// `nil`: nothing to be on time for (all day, cancelled, declined, or an invitation the person has not answered).
    public init?(_ event: CalendarEvent) {
        guard !event.allDay, event.status != .cancelled, !event.declined, event.selfStatus != .pending else { return nil }
        self.init(id: "\(event.id) \(event.start.timeIntervalSinceReferenceDate)", title: event.title, start: event.start, end: event.end, place: event.location,
                  join: [event.url, event.location, event.notes].lazy.compactMap { $0.flatMap(Self.meeting) }.first)
    }

    /// The first link to a meeting at a known service near the top of `text`.
    private static func meeting(in text: String) -> URL? {
        for part in text.prefix(20_000).split(whereSeparator: { $0.isWhitespace || "<>\"'".contains($0) }) {
            guard let at = part.range(of: "https://", options: .caseInsensitive) else { continue }
            if let url = UpcomingMeetingPrepBuilder.extractJoinLineURL(from: "• Join: " + part[at.lowerBound...]), isMeeting(url) { return url }
        }
        return nil
    }

    /// Not the service's front page, and no page of it that only leads on (`meet.google.com/linkredirect?dest=…`).
    private static func isMeeting(_ url: URL) -> Bool {
        guard let page = url.path.split(separator: "/").first else { return false }
        let leadsOn = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.value?.contains("//") == true } == true
        let isRoom = url.host()?.lowercased() != "meet.google.com" || page == "lookup" || page.wholeMatch(of: /[a-z]{3}-[a-z]{4}-[a-z]{3}/) != nil
        return isRoom && !leadsOn
    }
}
