import Foundation

/// The link that Join opens for an event. Anyone can write into the notes of an invitation, so a link found in the notes
/// or the place counts only when it leads to a known meeting service. The event's own URL field may lead anywhere public;
/// it is shown with its host, and it is called a link, not a meeting, when Pippa doesn't know the service.
public struct MeetingLink: Sendable, Equatable {
    public let url: URL
    /// What the person sees before they press, in ASCII (`xn--…`), so a look-alike never passes for the real thing.
    public let host: String
    public let isKnownService: Bool

    /// The host as a line may show it, the longest first and always cut in front, where a stranger can write anything
    /// ("accounts.google.com.…"). Even the shortest holds the whole name somebody registered: where the link really leads.
    public var shownHosts: [String] {
        let labels = host.split(separator: "."), pair = labels.suffix(2).joined(separator: ".")
        // "co.uk" and "github.io" are nobody's own name: there the one in front of it says whose it is.
        let isShared = labels.count > 2 && (labels[labels.count - 2].count <= 3 || Self.sharedEnds.contains(pair))
        return (isShared ? [3] : [3, 2]).filter { $0 == 3 || labels.count > 2 }.map { count in
            (labels.count > count ? "…" : "") + labels.suffix(count).joined(separator: ".")
        }
    }

    /// Where anybody can get a name of their own.
    private static let sharedEnds: Set<String> = [
        "github.io", "gitlab.io", "web.app", "firebaseapp.com", "pages.dev", "workers.dev", "trycloudflare.com", "vercel.app", "netlify.app", "onrender.com",
        "herokuapp.com", "blogspot.com", "wordpress.com", "weebly.com", "azurewebsites.net", "cloudfront.net", "amazonaws.com", "ngrok.io", "ngrok.app",
    ]

    /// Notes of an invitation can be long; the link to join stands near the top.
    private static let searched = 20_000

    /// None for an invitation the person has not answered: whoever sent it gets no button on a page of Pippa's.
    public static func find(in event: CalendarEvent) -> MeetingLink? {
        guard !event.isUnanswered else { return nil }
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
        let isKnown = UpcomingMeetingPrepBuilder.isKnownMeetingService(host)
        guard !isKnown || isMeeting(url, at: host) else { return nil }
        return MeetingLink(url: url, host: host, isKnownService: isKnown)
    }

    /// Not the service's front page, and no page of it that only leads on (`meet.google.com/linkredirect?dest=…`): its host
    /// would stand for wherever that goes.
    private static func isMeeting(_ url: URL, at host: String) -> Bool {
        guard let page = url.path.split(separator: "/").first else { return false }
        let leadsOn = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.value?.contains("//") == true } == true
        return !leadsOn && (host != "meet.google.com" || page == "lookup" || page.wholeMatch(of: /[a-z]{3}-[a-z]{4}-[a-z]{3}/) != nil)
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
