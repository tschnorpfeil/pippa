import Foundation

/// The one thing the island tells right now. Everything that could be told competes here, and here alone it is decided what
/// wins, when it appears and when it goes.
///
/// Order: what the person's own hand is doing (a drag, dictation), then what waits for them, then what they would miss
/// (an event that starts now), then what they asked for, then what can wait.
public enum IslandActivity: Sendable, Equatable {
    /// Files are held over the island.
    case dragged
    /// Pippa can't go on without an answer.
    case question
    case listening
    case event(IslandEvent, minutes: Int)
    case answer
    /// An answer has just ended, well or not.
    case ended(failed: Bool)
    /// One PDF is being made.
    case conversion
    /// Her AI is loading, from 0 to 1.
    case download(Double)
    case preparing
    /// Her AI is missing: only the person can start the download.
    case setup
    /// A finished file nobody has taken yet.
    case file(URL)
    /// Setup has just finished.
    case ready
    /// A notice waits in For You; it has all day.
    case notice(title: String)

    /// Everything known at one moment.
    public struct Facts: Sendable, Equatable {
        public var dragged = false
        public var questions = 0
        public var listening = false
        public var answering = false
        /// Set for a few seconds after an answer.
        public var ended: Ended?
        public var converting = false
        public var setup: Setup?
        public var ready = false
        public var events: [IslandEvent] = []
        /// Events the person joined or put away.
        public var settledEvents: Set<String> = []
        public var file: File?
        /// The title of the notice nobody has seen yet.
        public var notice: String?

        public enum Ended: Sendable { case well, failed }
        public enum Setup: Sendable, Equatable { case preparing, downloading(Double), needed }
        public struct File: Sendable, Equatable {
            public var url: URL
            public var finished: Date
            public init(url: URL, finished: Date) { self.url = url; self.finished = finished }
        }
        public init() {}
    }

    /// An event shows this long before it starts.
    public static let lead: TimeInterval = 10 * 60
    /// This close to its start it comes before a running answer: that one waits, the event does not.
    static let urgent: TimeInterval = 2 * 60
    /// One that can be joined stays a little after the start, for whoever is late; otherwise it goes when it begins.
    static let late: TimeInterval = 5 * 60
    /// The wing offers a finished file this long. In the open island it stays until it was seen.
    public static let fileStays: TimeInterval = 2 * 60

    public static func current(_ facts: Facts, now: Date) -> IslandActivity? {
        let event = event(facts, now: now)
        if facts.dragged { return .dragged }
        if facts.questions > 0 { return .question }
        if facts.listening { return .listening }
        if let event, abs(event.start.timeIntervalSince(now)) <= urgent { return .event(event, minutes: minutes(event, now)) }
        if facts.answering { return .answer }
        if let ended = facts.ended { return .ended(failed: ended == .failed) }
        if let event { return .event(event, minutes: minutes(event, now)) }
        if facts.converting { return .conversion }
        switch facts.setup {
        case .downloading(let progress): return .download(progress)
        case .preparing: return .preparing
        case .needed: return .setup
        case nil: break
        }
        if let file = facts.file, now < file.finished.addingTimeInterval(fileStays) { return .file(file.url) }
        if facts.ready { return .ready }
        return facts.notice.map { .notice(title: $0) }
    }

    /// The event to be on time for: the first to start, as long as one can still be on time or join.
    public static func event(_ facts: Facts, now: Date) -> IslandEvent? {
        facts.events.filter { !facts.settledEvents.contains($0.id) && now >= $0.start.addingTimeInterval(-lead) && now < leaves($0) }
            .min { ($0.start, $0.id) < ($1.start, $1.id) }
    }

    private static func leaves(_ event: IslandEvent) -> Date {
        !event.isCall ? event.start : min(max(event.start, event.end), event.start.addingTimeInterval(late))
    }

    /// Full minutes until it starts, counted up: "in 1 minute" until it does. 0: it has started.
    public static func minutes(_ event: IslandEvent, _ now: Date) -> Int { max(0, Int((event.start.timeIntervalSince(now) / 60).rounded(.up))) }

    /// When something here changes only because time passes; `nil`: nothing will.
    public static func nextChange(_ facts: Facts, now: Date) -> Date? {
        var moments: [Date] = []
        for event in facts.events where !facts.settledEvents.contains(event.id) && now < leaves(event) {
            let appears = event.start.addingTimeInterval(-lead)
            // Then each full minute of the countdown, and with it the moment it becomes urgent and the start.
            moments += now < appears ? [appears] : [event.start.addingTimeInterval(-60 * Double(max(0, minutes(event, now) - 1))),
                                                    event.start.addingTimeInterval(urgent), leaves(event)]
        }
        if let file = facts.file { moments.append(file.finished.addingTimeInterval(fileStays)) }
        return moments.filter { $0 > now }.min()
    }

    // MARK: What is on the display

    /// What the island would hang in front of.
    public enum Stage: Sendable, Equatable {
        case desktop
        /// Another app fills the display.
        case fullScreen
        /// It fills the display and keeps the Mac awake: a film, a call or a talk.
        case film
    }

    /// Whether the closed island may show itself. Over a film, a call or a talk only a question does, because Pippa waits for
    /// the person: small, closed and without its content. Beside the camera nothing is covered in full screen; under the
    /// menu bar the capsule would hang over the app, so there too only a question may.
    public func shows(on stage: Stage, atNotch: Bool) -> Bool {
        switch stage {
        case .desktop: true
        case .fullScreen: atNotch || self == .question || self == .dragged
        case .film: self == .question || self == .dragged
        }
    }

    /// Whether the island opens by itself for a question, which then stands there for everybody to read. Not over an app that
    /// fills the display: it may be shared in a call that another app holds.
    public static func opensForQuestion(on stage: Stage) -> Bool { stage == .desktop }

    /// Whether the app in front keeps the display from sleeping, as players, calls and slide shows do. Only its own word
    /// counts: a player in the background says nothing about what fills the display. `assertions`: macOS' list by process.
    public static func keepsDisplayAwake(_ assertions: [Int32: [[String: Any]]], front: Int32?) -> Bool {
        guard let front else { return false }
        return (assertions[front] ?? []).contains { assertion in
            ["PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion"].contains(assertion["AssertType"] as? String) && (assertion["AssertLevel"] as? Int ?? 0) != 0
        }
    }

    /// Whether another app's window fills the display, from frames alone: `windows` are other apps' ordinary windows,
    /// `inset` is the strip beside the camera, which stays black in full screen. A large window under the menu bar looks
    /// the same there, so `menuBarGone` (macOS says that the front app hides it) has to agree.
    public static func fills(_ windows: [CGRect], screen: CGRect, inset: CGFloat, menuBarGone: Bool) -> Bool {
        windows.contains { window in
            let wide = window.minX <= screen.minX + 1 && window.maxX >= screen.maxX - 1 && window.minY <= screen.minY + 1
            return wide && (window.maxY >= screen.maxY - 1 || (menuBarGone && window.maxY >= screen.maxY - inset - 1))
        }
    }
}
