import Foundation

/// Outcome of one calendar read. "No access", "technical error" and "nothing in the calendar" stay separate:
/// only `.read` with empty days means that really nothing is in the period.
public enum CalendarReadResult: Sendable, Equatable {
    case read(CalendarDigest)
    /// Never asked (or only "Add only" allowed): first the sentence with the benefit, then the system prompt.
    case needsAccess
    /// Denied or restricted; changeable only in System Settings.
    case denied
    /// Technical error, with a sentence for the person. Never says the calendar is empty.
    case failed(String)

    /// Only after a real read with zero events.
    public static var emptyText: String { L("Nothing in your calendar for this period.", table: "Calendar") }

    public static var failureText: String {
        L("I couldn’t read your calendar just now. That doesn’t mean it’s empty. Please try again.", table: "Calendar")
    }
}

/// Reads appointments of a period, read only, bounded, without ever asking for permissions itself.
public enum CalendarReader {
    /// Hard cap on occurrences per read; more are reported as „N von M“, never silently dropped.
    public static let limit = 60

    /// `id`: only this event. Of a series only the day that begins in `range`: one that began earlier is another day of it.
    public static func read(_ range: CalendarRange, from integrations: any AppIntegrations, now: Date = Date(),
                            calendar: Calendar = .autoupdatingCurrent, id: String? = nil, query: String? = nil) async -> CalendarReadResult {
        guard range.end > range.start else { return .failed(failureText) }
        switch await integrations.access(.calendar) {
        case .granted: break
        case .notDetermined: return .needsAccess
        case .denied: return .denied
        case .unavailable(let why): return .failed(why)
        }
        do {
            var fetch = try await integrations.events(in: range.interval, limit: id == nil && query == nil ? limit : .max)
            if let id {
                fetch.events.removeAll { $0.id != id || $0.recurring && $0.start < range.start }
                fetch.total = fetch.events.count
            }
            if range.kind == .soon {
                fetch.events.removeAll { $0.start < range.start || $0.allDay }
                fetch.total = fetch.events.count
            }
            if let query { fetch = CalendarSearch.matches(fetch, query: query, now: now, wholeWindow: range.kind == .search) }
            DiagnosticsLog.shared.event("kalender-gelesen", ["termine": String(fetch.total), "kalender": String(fetch.calendars.count)])
            return .read(CalendarDigest.make(fetch, range: range, now: now, calendar: calendar))
        } catch PippaError.accessDenied {
            return .denied
        } catch {
            DiagnosticsLog.shared.event("kalender-fehler", [:])
            return .failed(failureText)
        }
    }

    private static var failureText: String { CalendarReadResult.failureText }

    /// Answer to `read_calendar`: compute the period in code, read, return as checked data.
    public static func toolReply(_ request: CalendarToolRequest, from integrations: any AppIntegrations, now: Date = Date(),
                                 calendar: Calendar = .autoupdatingCurrent, id: String? = nil, query: String? = nil) async -> CalendarToolReply {
        let window = request.period.isEmpty && query != nil ? CalendarRange.searchWindow(now: now, calendar: calendar)
            : CalendarRange.resolve(request, now: now, calendar: calendar)
        guard let range = window else { return CalendarToolReply(status: .invalidRange) }
        switch await read(range, from: integrations, now: now, calendar: calendar, id: id, query: query) {
        case .read(let digest):
            // Only the calendar itself can say that the event no longer exists.
            if let id, digest.total == 0 {
                guard let exists = try? await integrations.hasEvent(id: id) else { return CalendarToolReply(status: .failed) }
                return CalendarToolReply(status: exists ? .notInPeriod : .gone)
            }
            let payload = try? JSONSerialization.data(withJSONObject: digest.toolPayload(), options: [.sortedKeys])
            return payload.map { CalendarToolReply(status: .ok, payload: $0, card: digest.card) } ?? CalendarToolReply(status: .failed)
        case .needsAccess: return CalendarToolReply(status: .needsAccess)
        case .denied: return CalendarToolReply(status: .denied)
        case .failed: return CalendarToolReply(status: .failed)
        }
    }
}
