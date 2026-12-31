import Foundation

/// Links to video calls in what others wrote: which ones Pippa may offer as a button.
public enum MeetingService {
    /// Whether `host` belongs to a trusted video-conferencing domain (never loopback, `.local`, or raw IP addresses).
    public static func isVideoCallHost(_ host: String) -> Bool {
        if isKnownMeetingService(host) { return true }
        // BigBlueButton instances hosted at `bbb.<domain>.<tld>` (public domain only). Anyone can own such a name, so this
        // is no proof for a link in somebody else's text (`MeetingLink`).
        guard let labels = publicLabels(host) else { return false }
        return labels.first == "bbb" && labels.count >= 3
    }

    /// Whether `host` belongs to one of the meeting services Pippa knows by name.
    public static func isKnownMeetingService(_ host: String) -> Bool {
        guard let lower = publicLabels(host)?.joined(separator: ".") else { return false }
        let trustedDomains = [
            "zoom.us", "zoom.com", "zoomgov.com",
            "teams.microsoft.com", "teams.live.com", "teams.cloud.microsoft",
            "meet.google.com",
            "webex.com",
            "meet.jit.si",
            "facetime.apple.com",
            "whereby.com",
            "app.gather.town",
            "around.co",
            "huddle.slack.com",
            "bluejeans.com",
            "gotomeet.me",
            "gotomeeting.com",
            "chime.aws",
        ]
        return trustedDomains.contains { lower == $0 || lower.hasSuffix("." + $0) }
    }

    /// The lowercased labels of a public DNS name, or `nil` for anything else.
    private static func publicLabels(_ host: String) -> [String]? {
        var lower = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.hasPrefix("["), lower.hasSuffix("]") { return nil }
        while lower.hasSuffix(".") { lower.removeLast() }
        guard !lower.isEmpty,
              !lower.hasPrefix("."),
              !lower.contains(".."),
              !lower.contains(":"),
              !lower.contains(where: { $0.isWhitespace || $0.isNewline })
        else { return nil }
        let labels = lower.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard labels.count >= 2,
              labels.allSatisfy({ label in
                  !label.isEmpty
                  && !label.hasPrefix("-") && !label.hasSuffix("-")
                  && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
              })
        else { return nil }
        let localNames = ["localhost", "local", "internal", "home.arpa", "lan", "fritz.box", "localdomain", "arpa"]
        if localNames.contains(where: { lower == $0 || lower.hasSuffix("." + $0) }) { return nil }
        if let last = labels.last,
           last.allSatisfy({ $0.isASCII && $0.isNumber }) || (last.hasPrefix("0x") && last.dropFirst(2).allSatisfy({ $0.isASCII && $0.isHexDigit })) {
            return nil
        }
        return labels
    }

    /// Extracts and validates the video-call join URL from a meeting prep's `• Join: ` or `• Link: ` line only.
    public static func extractJoinLineURL(from summary: String) -> URL? {
        let prefixes = ["• Join: ", "• Link: "]
        for line in summary.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            for prefix in prefixes where line.hasPrefix(prefix) {
                let rest = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
                guard let token = rest.split(maxSplits: 1, whereSeparator: { $0.isWhitespace }).first,
                      let validated = validatedHTTPSURL(String(token))
                else { continue }
                return validated.url
            }
        }
        return nil
    }

    private static func validatedHTTPSURL(_ raw: String) -> (string: String, url: URL, host: String)? {
        guard let (url, host) = publicHTTPSURL(raw), isVideoCallHost(host) else { return nil }
        return (url.absoluteString, url, host)
    }

    /// An https address on the public internet without credentials, and its host; whose it is, the caller decides.
    static func publicHTTPSURL(_ raw: String) -> (url: URL, host: String)? {
        var candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = candidate.last, ".,;:!?)>]".contains(last) {
            if last == ")", candidate.filter({ $0 == "(" }).count >= candidate.filter({ $0 == ")" }).count { break }
            candidate.removeLast()
        }
        guard !candidate.isEmpty, candidate.utf8.count <= 500,
              !candidate.contains(where: { $0.isWhitespace || $0.isNewline }),
              !candidate.unicodeScalars.contains(where: RoutineText.isUnsafeScalar),
              let comps = URLComponents(string: candidate),
              comps.scheme?.lowercased() == "https",
              comps.user == nil, comps.password == nil,
              let url = comps.url,
              url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil,
              PippaMCPBrowserTool.isAllowedURL(url),
              let host = PippaMCPBrowserTool.normalizedHost(url)
        else { return nil }
        return (url, host)
    }

    private static func httpsURLs(in text: String) -> [(string: String, url: URL, host: String)] {
        guard let regex = try? NSRegularExpression(pattern: #"https://[^\s<>"']+"#, options: [.caseInsensitive]) else {
            return []
        }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard let r = Range(match.range, in: text) else { return nil }
            return validatedHTTPSURL(String(text[r]))
        }
    }

    /// The call of an appointment as a reader gives it. Not for an invitation the person has left open: For You makes this
    /// link its main button.
    static func joinURL(_ event: [String: Any]) -> URL? {
        guard event["selfStatus"] as? String != CalendarEvent.ParticipantStatus.pending.rawValue else { return nil }
        if let own = (event["url"] as? String).flatMap(validatedHTTPSURL) { return own.url }
        // Anyone can write into an invitation: only a service Pippa knows by name counts there (`MeetingLink`).
        return ["location", "notes"].lazy.compactMap { event[$0] as? String }.compactMap { httpsURLs(in: $0).first { isKnownMeetingService($0.host) }?.url }.first
    }
}
