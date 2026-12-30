import CoreGraphics
import Foundation
import PippaCore

/// What the island tells when several things could be told, when each begins and ends, and what it never covers.
func runIslandActivityChecks() {
    typealias Facts = IslandActivity.Facts
    let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    func event(_ id: String = "a", at: TimeInterval = 0, length: TimeInterval = 3600, url: String? = "https://zoom.us/j/1") -> IslandEvent {
        IslandEvent(CalendarEvent(id: id, title: "Team", start: start.addingTimeInterval(at), end: start.addingTimeInterval(at + length), calendar: "Work", url: url))
    }
    func facts(_ change: (inout Facts) -> Void) -> Facts { var facts = Facts(); change(&facts); return facts }
    /// `minute` relative to the event's start.
    func at(_ minute: Double, _ facts: Facts) -> IslandActivity? { IslandActivity.current(facts, now: start.addingTimeInterval(minute * 60)) }

    check("Activity: one at a time, in this order, each showing once the one before it is gone") {
        let file = URL(fileURLWithPath: "/tmp/a.pdf")
        var all = facts {
            $0.dragged = true; $0.questions = 2; $0.listening = true; $0.answering = true; $0.ended = .well; $0.converting = true
            $0.setup = .downloading(0.4); $0.events = [event()]; $0.file = .init(url: file, finished: start.addingTimeInterval(-540)); $0.ready = true; $0.notice = "Bill"
        }
        var told: [IslandActivity?] = []
        func tell() { told.append(at(-8, all)) }
        tell(); all.dragged = false; tell(); all.questions = 0; tell(); all.listening = false; tell(); all.answering = false; tell()
        all.ended = nil; tell(); all.settledEvents = [event().id]; tell(); all.converting = false; tell(); all.setup = nil; tell(); all.file = nil; tell(); all.ready = false; tell(); all.notice = nil; tell()
        return told == [.dragged, .question, .listening, .answer, .ended(failed: false), .event(event(), minutes: 8), .conversion, .download(0.4), .file(file), .ready, .notice(title: "Bill"), nil]
    }
    check("Activity: an event comes ten minutes ahead, counts down and comes before a running answer in the last two") {
        let free = facts { $0.events = [event()] }, busy = facts { $0.events = [event()]; $0.answering = true }
        return at(-10.1, free) == nil && at(-10, free) == .event(event(), minutes: 10) && at(-9.5, free) == .event(event(), minutes: 10)
            && at(-0.2, free) == .event(event(), minutes: 1) && at(0, free) == .event(event(), minutes: 0)
            && at(-5, busy) == .answer && at(-2, busy) == .event(event(), minutes: 2) && at(1, busy) == .event(event(), minutes: 0) && at(3, busy) == .answer
    }
    check("Activity: an event that can be joined stays five minutes for whoever is late, any other goes when it starts") {
        let linked = facts { $0.events = [event()] }, plain = facts { $0.events = [event(url: nil)] }, own = facts { $0.events = [event(url: "https://praxis.example/t/1")] }, short = facts { $0.events = [event(length: 120)] }
        return at(4.9, linked) == .event(event(), minutes: 0) && at(5, linked) == nil && at(-0.1, plain) != nil && at(0, plain) == nil && at(-0.1, own) != nil && at(0, own) == nil
            && at(1.9, short) != nil && at(2, short) == nil
    }
    check("Activity: the first event wins, and one that was joined or put away makes room for the next") {
        var both = facts { $0.events = [event("b", at: 180), event("a")] }
        let first = at(-1, both)
        both.settledEvents = [event("a").id]
        return first == .event(event("a"), minutes: 1) && at(-1, both) == .event(event("b", at: 180), minutes: 4)
    }
    check("Activity: a finished file is offered two minutes, and it wakes only when time changes something") {
        let file = URL(fileURLWithPath: "/tmp/a.pdf"), one = facts { $0.file = .init(url: file, finished: start) }, next = facts { $0.events = [event()] }
        func change(_ minute: Double, _ facts: Facts) -> Double? {
            IslandActivity.nextChange(facts, now: start.addingTimeInterval(minute * 60)).map { $0.timeIntervalSince(start) / 60 }
        }
        return at(1.9, one) == .file(file) && at(2, one) == nil && change(0, one) == 2 && change(2, one) == nil && change(0, Facts()) == nil
            && change(-60, next) == -10 && change(-10, next) == -9 && change(-9.5, next) == -9 && change(-1, next) == 0 && change(0, next) == 2 && change(2, next) == 5 && change(5, next) == nil
    }
    check("Activity: walking from wake to wake sees every change, never one in between") {
        let all = facts { $0.events = [event(), event("b", at: 240, url: nil)]; $0.file = .init(url: URL(fileURLWithPath: "/tmp/a.pdf"), finished: start.addingTimeInterval(-700)) }
        var wake = start.addingTimeInterval(-1200), shown = IslandActivity.current(all, now: wake), wakes = 0
        var second = wake
        while let next = IslandActivity.nextChange(all, now: wake), wakes < 60 {
            while second < next { if IslandActivity.current(all, now: second) != shown { return false }; second += 1 }
            wake = next; second = max(second, next); shown = IslandActivity.current(all, now: wake); wakes += 1
        }
        return wakes > 10 && wakes < 40 && shown == nil
    }
    check("Activity: over a film only a question shows, and in full screen only what covers nothing or a question") {
        let quiet: [IslandActivity] = [.question, .answer, .event(event(), minutes: 3), .conversion, .file(URL(fileURLWithPath: "/tmp/a.pdf")), .ended(failed: false), .notice(title: "Bill")]
        return [true, false].allSatisfy { notch in quiet.filter { $0.shows(on: .film, atNotch: notch) } == [.question] }
            && quiet.allSatisfy { $0.shows(on: .fullScreen, atNotch: true) && $0.shows(on: .desktop, atNotch: false) }
            && quiet.filter { $0.shows(on: .fullScreen, atNotch: false) } == [.question]
    }
    check("Activity: it is a film only while the app in front itself keeps the display awake") {
        let awake: [String: Any] = ["AssertType": "PreventUserIdleDisplaySleep", "AssertLevel": 255], old: [String: Any] = ["AssertType": "NoDisplaySleepAssertion", "AssertLevel": 255]
        let off: [String: Any] = ["AssertType": "PreventUserIdleDisplaySleep", "AssertLevel": 0], busy: [String: Any] = ["AssertType": "PreventUserIdleSystemSleep", "AssertLevel": 255]
        func film(_ all: [Int32: [[String: Any]]], _ front: Int32? = 7) -> Bool { IslandActivity.keepsDisplayAwake(all, front: front) }
        return film([7: [busy, awake]]) && film([7: [old]]) && !film([8: [awake]]) && !film([7: [busy], 8: [awake]]) && !film([7: [off]]) && !film([7: [awake]], nil) && !film([:])
    }
    check("Activity: a question opens the island by itself only on the desktop, never over an app that fills the display") {
        IslandActivity.opensForQuestion(on: .desktop) && !IslandActivity.opensForQuestion(on: .fullScreen) && !IslandActivity.opensForQuestion(on: .film)
    }
    check("Activity: a window that fills the display is told from a large one under the menu bar and from another display") {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982), below = CGRect(x: 0, y: 0, width: 1512, height: 950)
        func fills(_ window: CGRect, gone: Bool) -> Bool { IslandActivity.fills([window], screen: screen, inset: 32, menuBarGone: gone) }
        return fills(screen, gone: false) && fills(below, gone: true) && !fills(below, gone: false) && !fills(below.offsetBy(dx: 1512, dy: 0), gone: true)
            && !fills(CGRect(x: 0, y: 0, width: 756, height: 982), gone: true) && !fills(CGRect(x: 0, y: 60, width: 1512, height: 890), gone: true)
    }
}

/// Hands over these events and counts how often it was asked.
private final class CountedDay: DaySource, @unchecked Sendable {
    var allowed = true, fails = false, made: [CalendarEvent] = []
    private(set) var reads = 0
    func allows(_ integration: Integration) -> Bool { allowed }
    func events(in interval: DateInterval) async throws -> [CalendarEvent] {
        reads += 1
        if fails { throw CancellationError() }
        return made.filter { $0.start < interval.end && $0.end > interval.start }
    }
    func reminders(dueBefore: Date) async throws -> [ReminderItem] { reads += 1; return [] }
}

func runIslandEventChecks() async {
    let calendar = Calendar(identifier: .gregorian), noon = calendar.startOfDay(for: Date(timeIntervalSinceReferenceDate: 800_000_000)).addingTimeInterval(12 * 3600)
    func made(_ id: String, _ minutes: Double = 5, _ change: (inout CalendarEvent) -> Void = { _ in }) -> CalendarEvent {
        let start = noon.addingTimeInterval(minutes * 60)
        var event = CalendarEvent(id: id, title: id, start: start, end: start.addingTimeInterval(1800), calendar: "Work", status: .confirmed)
        change(&event); return event
    }
    func next(_ day: CountedDay, _ showsDay: Bool? = true) async -> [IslandEvent] { await IslandEvent.next(from: day, showsDay: showsDay, now: noon, calendar: calendar) }

    await checkAsync("Island event: nothing is read before a yes to showing the day, after a no, or without the permission") {
        let day = CountedDay()
        day.made = [made("a")]
        let undecided = await next(day, nil), no = await next(day, false)
        day.allowed = false
        let denied = await next(day), before = day.reads
        day.allowed = true
        let yes = await next(day), reads = day.reads
        day.fails = true
        let failed = await next(day)
        return undecided.isEmpty && no.isEmpty && denied.isEmpty && before == 0 && yes.map(\.title) == ["a"] && reads == 1 && failed.isEmpty
    }
    await checkAsync("Island event: the start page's rules choose, and an invitation nobody answered is nothing to be on time for") {
        let day = CountedDay()
        day.made = [made("all day") { $0.allDay = true }, made("cancelled") { $0.status = .cancelled }, made("declined") { $0.declined = true }, made("open") { $0.selfStatus = .pending },
                    made("over", -60), made("later", 300), made("tomorrow", 24 * 60), made("in three days", 72 * 60), made("just begun", -4),
                    made("one", 5) { $0.title = "twice" }, made("two", 5) { $0.title = "twice"; $0.notes = "https://zoom.us/j/9" }, made("maybe", 6) { $0.selfStatus = .tentative }]
        let found = await next(day)
        return Set(found.map(\.title)) == ["later", "tomorrow", "just begun", "twice", "maybe"] && found.count == 5 && found.first { $0.title == "twice" }?.isCall == true
    }
    check("Island event: one clean line, a place that is one, and the start page's link: a stranger's never, an unknown one of its own as a link and no call") {
        let noted = IslandEvent(made("Team\n\u{202E}Meeting") { $0.notes = "Room 3\n<https://teams.microsoft.com/l/meetup-join/abc>\nhttps://evil.example/x"; $0.location = "https://zoom.us/j/1" })
        let evil = IslandEvent(made("a") { $0.notes = "https://zoom.us.evil.example/j/1"; $0.location = "Room 3" }), own = IslandEvent(made("a") { $0.url = "https://praxis.example/t/1" })
        return noted.title == "Team Meeting" && noted.link?.host == "zoom.us" && noted.isCall && noted.place == nil && evil.link == nil && evil.place == "Room 3"
            && own.link?.host == "praxis.example" && !own.isCall && IslandEvent(made("a", 5)).id != IslandEvent(made("a", 1445)).id
    }
}
