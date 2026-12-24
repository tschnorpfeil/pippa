import Foundation

/// The link that Join opens for an event. Anyone can write into the notes of an invitation, so a link found in the notes
/// or the place counts only when it leads to a known meeting service. The event's own URL field may lead anywhere public;
/// it is shown with its host, and it is called a link, not a meeting, when Pippa doesn't know the service.
public struct MeetingLink: Sendable, Equatable {
    public let url: URL
    /// What the person sees before they press, in ASCII (`xn--…`), so a look-alike never passes for the real thing.
    public let host: String
    public let isKnownService: Bool

    /// The host as a line shows it. Its end, which says where the link really leads, is always there; what a stranger puts in
    /// front of it ("accounts.google.com.…") is what goes.
    public var shownHost: String {
        let labels = host.split(separator: ".")
        let end = labels.suffix(3).joined(separator: "."), whole = end.count <= 32 ? end : "\(end.prefix(8))…\(end.suffix(23))"
        return labels.count > 3 ? "…" + whole : whole
    }

    /// Notes of an invitation can be long; the link to join stands near the top.
    private static let searched = 20_000

    public static func find(in event: CalendarEvent) -> MeetingLink? {
        let own = event.url.flatMap(link)
        if let own, own.isKnownService { return own }
        for field in [event.location, event.notes] {
            if let known = field.flatMap(firstKnown) { return known }
        }
        return own
    }

    /// One https address on the public internet without a name or password in it.
    static func link(_ raw: String) -> MeetingLink? {
        guard let (url, host) = UpcomingMeetingPrepBuilder.publicHTTPSURL(raw) else { return nil }
        return MeetingLink(url: url, host: host, isKnownService: UpcomingMeetingPrepBuilder.isKnownMeetingService(host))
    }

    private static func firstKnown(in text: String) -> MeetingLink? {
        guard let regex = try? NSRegularExpression(pattern: #"https://[^\s<>"']+"#, options: [.caseInsensitive]) else { return nil }
        let head = String(text.prefix(searched))
        for match in regex.matches(in: head, range: NSRange(head.startIndex..., in: head)) {
            guard let range = Range(match.range, in: head), let found = link(String(head[range])), found.isKnownService else { continue }
            return found
        }
        return nil
    }
}
