import CoreGraphics
import Foundation
import PippaCore

/// What the island tells when several things could be told, when each begins and ends, and what it never covers.
func runIslandActivityChecks() {
    typealias Facts = IslandActivity.Facts
    let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    let link = URL(string: "https://zoom.us/j/1")!
    func event(_ id: String = "a", at: TimeInterval = 0, length: TimeInterval = 3600, join: Bool = true) -> IslandEvent {
        IslandEvent(id: id, title: "Team", start: start.addingTimeInterval(at), end: start.addingTimeInterval(at + length), join: join ? link : nil)
    }
    func facts(_ change: (inout Facts) -> Void) -> Facts { var facts = Facts(); change(&facts); return facts }
    /// `minute` relative to the event's start.
    func at(_ minute: Double, _ facts: Facts) -> IslandActivity? { IslandActivity.current(facts, now: start.addingTimeInterval(minute * 60)) }

    check("Activity: one at a time, in this order, each showing once the one before it is gone") {
        let file = URL(fileURLWithPath: "/tmp/a.pdf")
        var all = facts {
            $0.dragged = true; $0.questions = 2; $0.listening = true; $0.answering = true; $0.ended = .well; $0.converting = true
            $0.setup = .downloading(0.4); $0.events = [event()]; $0.file = .init(url: file, finished: start.addingTimeInterval(-540)); $0.ready = true
        }
        var told: [IslandActivity?] = []
        func tell() { told.append(at(-8, all)) }
        tell(); all.dragged = false; tell(); all.questions = 0; tell(); all.listening = false; tell(); all.answering = false; tell()
        all.ended = nil; tell(); all.settledEvents = ["a"]; tell(); all.converting = false; tell(); all.setup = nil; tell(); all.file = nil; tell(); all.ready = false; tell()
        return told == [.dragged, .question, .listening, .answer, .ended(failed: false), .event(event(), minutes: 8), .conversion, .download(0.4), .file(file), .ready, nil]
    }
    check("Activity: an event comes ten minutes ahead, counts down and comes before a running answer in the last two") {
        let free = facts { $0.events = [event()] }, busy = facts { $0.events = [event()]; $0.answering = true }
        return at(-10.1, free) == nil && at(-10, free) == .event(event(), minutes: 10) && at(-9.5, free) == .event(event(), minutes: 10)
            && at(-0.2, free) == .event(event(), minutes: 1) && at(0, free) == .event(event(), minutes: 0)
            && at(-5, busy) == .answer && at(-2, busy) == .event(event(), minutes: 2) && at(1, busy) == .event(event(), minutes: 0) && at(3, busy) == .answer
    }
    check("Activity: with a link an event stays five minutes for whoever is late, without one it goes when it starts") {
        let linked = facts { $0.events = [event()] }, plain = facts { $0.events = [event(join: false)] }, short = facts { $0.events = [event(length: 120)] }
        return at(4.9, linked) == .event(event(), minutes: 0) && at(5, linked) == nil && at(-0.1, plain) != nil && at(0, plain) == nil
            && at(1.9, short) != nil && at(2, short) == nil
    }
    check("Activity: the first event wins, and one that was joined or put away makes room for the next") {
        var both = facts { $0.events = [event("b", at: 180), event("a")] }
        let first = at(-1, both)
        both.settledEvents = ["a"]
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
        let all = facts { $0.events = [event(), event("b", at: 240, join: false)]; $0.file = .init(url: link, finished: start.addingTimeInterval(-700)) }
        var wake = start.addingTimeInterval(-1200), shown = IslandActivity.current(all, now: wake), wakes = 0
        var second = wake
        while let next = IslandActivity.nextChange(all, now: wake), wakes < 60 {
            while second < next { if IslandActivity.current(all, now: second) != shown { return false }; second += 1 }
            wake = next; second = max(second, next); shown = IslandActivity.current(all, now: wake); wakes += 1
        }
        return wakes > 10 && wakes < 40 && shown == nil
    }
    check("Activity: over a film only a question shows, and in full screen only what covers nothing or a question") {
        let quiet: [IslandActivity] = [.question, .answer, .event(event(), minutes: 3), .conversion, .file(link), .ended(failed: false)]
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

    check("Island event: titles are one clean line, only a known meeting service can be joined, and nothing to be on time for is left out") {
        func made(_ change: (inout CalendarEvent) -> Void) -> IslandEvent? {
            var event = CalendarEvent(id: "x", title: "Team\n\u{202E}Meeting", start: start, end: start.addingTimeInterval(1800), calendar: "Arbeit", status: .confirmed)
            change(&event); return IslandEvent(event)
        }
        let noted = made { $0.notes = "Raum 3\nTeilnehmen: <https://teams.microsoft.com/l/meetup-join/abc>\nhttps://evil.example/x" }
        let evil = made { $0.notes = "https://zoom.us.evil.example/j/1 https://evil.example/zoom.us"; $0.url = "http://zoom.us/j/2" }
        return noted?.title == "Team Meeting" && noted?.join?.host() == "teams.microsoft.com" && noted?.place == nil && evil != nil && evil?.join == nil
            && made { $0.location = "Raum 3" }?.place == "Raum 3" && made { $0.location = "https://zoom.us/j/9" }?.join?.absoluteString == "https://zoom.us/j/9"
            && made { $0.allDay = true } == nil && made { $0.status = .cancelled } == nil && made { $0.declined = true } == nil
            && made { $0.start = $0.start.addingTimeInterval(86_400) }?.id != noted?.id
    }
    check("Island event: a page of a meeting service that only leads on is no meeting, and an open invitation does not show") {
        func made(_ change: (inout CalendarEvent) -> Void) -> IslandEvent? {
            var event = CalendarEvent(id: "x", title: "Team", start: start, end: start.addingTimeInterval(1800), calendar: "Arbeit", status: .confirmed)
            change(&event); return IslandEvent(event)
        }
        let away = ["https://meet.google.com/linkredirect?dest=https://evil.example/x", "https://meet.google.com/linkredirect?dest=https%3A%2F%2Fevil.example",
                    "https://meet.google.com/", "https://meet.google.com/new", "https://meet.google.com/landing/abc-defg-hij", "https://meet.google.com/abc-defg-hijk",
                    "https://meet.google.com/ABC-1234-xyz", "https://zoom.us/launch?next=//evil.example"]
        let real = ["https://meet.google.com/abc-defg-hij", "https://meet.google.com/abc-defg-hij?authuser=0", "https://meet.google.com/lookup/abcdef", "https://us02web.zoom.us/j/123?pwd=abc.1"]
        return away.allSatisfy { link in made { $0.notes = link }.map { $0.join == nil } == true } && real.allSatisfy { link in made { $0.notes = link }?.join?.absoluteString == link }
            && made { $0.selfStatus = .pending } == nil && made { $0.selfStatus = .accepted } != nil && made { $0.selfStatus = .tentative } != nil
    }
}

func runIslandEventSourceChecks() async {
    await checkAsync("Island event: without the permission the source is empty and never asks") {
        let now = Date(), interval = DateInterval(start: now, duration: 3600)
        let demo = DemoIntegrations()
        demo.calendarEvents = [CalendarEvent(id: "x", title: "Team", start: now.addingTimeInterval(300), end: now.addingTimeInterval(900), calendar: "Arbeit")]
        let before = await demo.access(.calendar), none = await SystemIslandEvents(demo).events(in: interval), after = await demo.access(.calendar)
        _ = await demo.requestAccess(.calendar)
        let some = await SystemIslandEvents(demo).events(in: interval)
        demo.calendarFails = true
        let failed = await SystemIslandEvents(demo).events(in: interval)
        return before == .notDetermined && after == .notDetermined && none.isEmpty && some.count == 1 && failed.isEmpty
    }
}
