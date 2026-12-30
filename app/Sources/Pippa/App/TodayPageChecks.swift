import AppKit
import PippaCore
import SwiftUI

/// Also run by `Pippa --check-approvals`: the start page is there at once and nothing moves when the day arrives, For You
/// answers to keys and takes things back, and a question that comes back is offered once. Made-up events and a folder of
/// their own: no calendar, no Keychain, nothing of the person's.
@MainActor
enum TodayPageChecks {
    private typealias Check = (Bool, String) -> Void

    static func run() async -> Int32 {
        var failures: Int32 = 0
        func check(_ ok: Bool, _ name: String) {
            print("\(ok ? "PASS" : "FAIL") today: \(name)")
            if !ok { failures += 1 }
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pippa-today-checks-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        Snapshots.reset()
        // The app's own model, which every other check here sends its questions past.
        let own = TodayModel.shared.learned
        check(!own.usesKeychain && own.file.path.hasPrefix(FileManager.default.temporaryDirectory.path), "in check and picture runs the app counts without the Keychain, in a temporary folder")
        await speed(check, folder)
        await stillness(check, folder)
        await room(check)
        await document(check)
        await keys(check)
        await narrow(check)
        await desk(check, folder)
        await notices(check, folder)
        await pausing(check, folder)
        await pausedPage(check)
        await offer(check, folder)
        await onlineAI(check, folder)
        Snapshots.reset()
        return failures == 0 ? 0 : 1
    }

    // MARK: Stand-ins

    /// A full calendar: 500 events and 300 reminders, handed over when the check says so.
    private final class FullCalendar: DaySource, @unchecked Sendable {
        private let lock = NSLock()
        private var open: Bool
        private let made: ([CalendarEvent], [ReminderItem])

        init(open: Bool = true, events: Int = 500, reminders: Int = 300) {
            self.open = open
            let start = Calendar.current.startOfDay(for: Date())
            made = ((0..<events).map { index in
                let begins = start.addingTimeInterval(Double(index % 192) * 900)
                return CalendarEvent(id: "e\(index)", title: "Event number \(index) with an ordinary title", start: begins, end: begins.addingTimeInterval(1800), calendar: "Work",
                                     location: "Room \(index % 9)", attendees: [.init(name: "Anna")],
                                     notes: String(repeating: "Agenda and details of the invitation. ", count: 40) + "https://us02web.zoom.us/j/\(index)")
            }, (0..<reminders).map { index in
                ReminderItem(id: "r\(index)", title: "Reminder number \(index)", list: "Home", due: start.addingTimeInterval(Double(index % 40) * -86_400), priority: index % 7 == 0 ? "high" : nil)
            })
        }

        func answer() { lock.withLock { open = true } }
        func allows(_ integration: Integration) -> Bool { true }
        private func wait() async { while !lock.withLock({ open }) { try? await Task.sleep(for: .milliseconds(2)) } }
        func events(in interval: DateInterval) async throws -> [CalendarEvent] { await wait(); return made.0 }
        func reminders(dueBefore: Date) async throws -> [ReminderItem] { await wait(); return made.1 }
    }

    private static func model(_ source: FullCalendar, _ folder: URL) -> TodayModel {
        let day = DayModel(source: source, language: "en")
        day.update(choice: true, calmNotices: false, matters: [])
        day.start(notifications: NotificationCenter(), workspace: NotificationCenter())
        return TodayModel(day: day, directory: folder, key: MemoryQuestionKey())
    }

    /// The real start page in a window off screen, without animations.
    static func window<V: View>(_ view: V, _ size: NSSize) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size), styleMask: [.titled, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.transaction { $0.animation = nil; $0.disablesAnimations = true })
        window.setContentSize(size)
        window.orderFrontRegardless()
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    static func views<V: NSView>(_ type: V.Type, in root: NSView?) -> [V] {
        guard let root else { return [] }
        return ((root as? V).map { [$0] } ?? []) + root.subviews.flatMap { views(type, in: $0) }
    }

    struct Element {
        let label: String, frame: NSRect, object: NSObject
        func press() { _ = object.perform(NSSelectorFromString("accessibilityPerformPress")) }
        var isSwitch: Bool { (object.value(forKey: "accessibilitySubrole") as? String) == NSAccessibility.Subrole.switch.rawValue || (object.value(forKey: "accessibilityRole") as? String) == NSAccessibility.Role.checkBox.rawValue }
        var isEnabled: Bool { object.value(forKey: "accessibilityEnabled") as? Bool ?? false }
    }

    /// What VoiceOver finds in the window, each with its place there (as in `SidePanelChecks`).
    static func elements(in window: NSWindow) -> [Element] {
        NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true as NSNumber, with: "AXEnhancedUserInterface")
        func get(_ object: NSObject, _ name: String) -> Any? { object.responds(to: NSSelectorFromString(name)) ? object.value(forKey: name) : nil }
        var seen: Set<ObjectIdentifier> = [], open: [NSObject] = [window.contentView].compactMap(\.self), found: [Element] = []
        while let object = open.popLast() {
            guard seen.insert(ObjectIdentifier(object)).inserted else { continue }
            let words = ["accessibilityLabel", "accessibilityValue"].compactMap { get(object, $0) as? String }.first { !$0.isEmpty }
            if let words, let frame = get(object, "accessibilityFrame") as? NSRect, !frame.isEmpty { found.append(Element(label: words, frame: window.convertFromScreen(frame), object: object)) }
            open += (object as? NSView)?.subviews ?? []
            open += ((get(object, "accessibilityChildren") as? [Any]) ?? []).compactMap { $0 as? NSObject }
        }
        return found
    }

    static func holds(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<400 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    // MARK: The start page

    private static func mainThreadTime() -> Double {
        var time = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
        return Double(time.tv_sec) * 1000 + Double(time.tv_nsec) / 1_000_000
    }

    private static func speed(_ check: Check, _ folder: URL) async {
        var totals: [Double] = [], firsts: [Double] = []
        for _ in 0..<5 {
            let today = model(FullCalendar(), folder)
            let begun = mainThreadTime()
            let window = window(Welcome(chat: .shared, setup: .shared, today: today), NSSize(width: 1000, height: 760))
            firsts.append(mainThreadTime() - begun)
            let arrived = await holds { today.day.day?.lines.count == 3 }
            window.contentView?.layoutSubtreeIfNeeded()
            CATransaction.flush()
            totals.append(mainThreadTime() - begun)
            if !arrived { check(false, "the day arrives (\(today.day.day?.lines.count ?? 0) lines)") }
            window.orderOut(nil); window.contentView = nil
        }
        // The first one also loads fonts and symbols for the whole process; it is printed, not judged.
        let page = firsts.dropFirst().max() ?? .infinity, all = totals.dropFirst().max() ?? .infinity
        print(String(format: "     start page with 500 events and 300 reminders, main thread: page %.0f ms, with its day %.0f ms (first of the process %.0f and %.0f ms)", page, all, firsts[0], totals[0]))
        check(all < 200, "the start page and its day take less than 200 ms of the main thread")
    }

    private static func stillness(_ check: Check, _ folder: URL) async {
        for size in [NSSize(width: 1000, height: 760), NSSize(width: 640, height: 480), NSSize(width: 1800, height: 1100)] {
            for (events, reminders, name) in [(500, 300, "a full day"), (0, 0, "an empty day"), (0, 1, "one line")] {
                let source = FullCalendar(open: false, events: events, reminders: reminders)
                let today = model(source, folder)
                let window = window(Welcome(chat: .shared, setup: .shared, today: today), size)
                func places() -> [NSRect] {
                    window.contentView?.layoutSubtreeIfNeeded()
                    let marks = views(MarkNSView.self, in: window.contentView).map { $0.convert($0.bounds, to: nil) }
                    let fields = (views(NSTextView.self, in: window.contentView) as [NSView] + views(NSTextField.self, in: window.contentView).filter(\.isEditable) as [NSView])
                    return marks + fields.map { $0.convert($0.bounds, to: nil) }
                }
                try? await Task.sleep(for: .milliseconds(30))
                let before = places(), hadDay = today.day.day != nil
                // Past the page's patience, so the waiting state is one of the steps.
                let waited = await holds { today.day.isSettled }
                let waiting = places()
                source.answer()
                let arrived = await holds { today.day.day != nil }
                try? await Task.sleep(for: .milliseconds(30))
                let after = places()
                check(!hadDay && waited && arrived && before.count >= 2 && before == waiting && before == after,
                      "\(Int(size.width))×\(Int(size.height)): the greeting and the composer stay where they are when \(name) arrives")
                window.orderOut(nil); window.contentView = nil
            }
        }
    }

    /// The day stands right under the composer with its next event in sight, and nothing takes a title's room.
    private static func room(_ check: Check) async {
        let now = Calendar.current.date(bySettingHour: 13, minute: 55, second: 0, of: Date()) ?? Date()
        func show(_ title: String, url: String, location: String? = nil) {
            let start = now.addingTimeInterval(300)
            let event = CalendarEvent(id: "e", title: title, start: start, end: start.addingTimeInterval(3600), calendar: "Work", location: location, url: url)
            let facts = DayFacts(events: .items([event]), reminders: .items((0..<3).map { ReminderItem(id: "\($0)", title: "Reminder \($0)", list: "Home", due: now) }), readAt: now)
            TodayModel.shared.day.show(.on, day: Day.make(facts, matters: [matter("Brief", .morningBrief), matter("Bill", .watchedFile)], now: now, calendar: .current, language: "en"))
        }
        func look(_ size: NSSize, _ read: ([Element]) -> Void) async {
            let window = window(ChatView(chat: .shared, setup: .shared), size)
            _ = await holds { elements(in: window).contains { $0.label == T("My week ahead", table: "App") || $0.label.contains("“") } }
            read(elements(in: window))
            window.orderOut(nil); window.contentView = nil
        }
        show("Team meeting", url: "https://zoom.us/j/1")
        for size in [NSSize(width: 900, height: 480), NSSize(width: 1240, height: 860)] {
            await look(size) { found in
                let name = "\(Int(size.width))×\(Int(size.height))"
                let send = found.first { $0.label == T("Send", table: "App") }?.frame
                let join = found.first { $0.label == T("Join", table: "Today") + ", Team meeting" }?.frame
                let prepare = found.first { $0.label.hasPrefix("Prepare for “Team meeting”") }?.frame
                guard let send, let join, let prepare else { return check(false, "\(name): the next event, its Join and one question about it are on the page") }
                check(join.minY >= 0 && join.maxY < send.minY && prepare.maxY < join.minY, "\(name): the next event with Join is in sight under the composer, the questions below it")
                let fixed = [T("Mails to answer", table: "App"), T("Explain a letter or bill…", table: "App"), T("My week ahead", table: "App"), T("Photos into 1 PDF…", table: "App")]
                check(found.filter { fixed.contains($0.label) }.count == 1, "\(name): beside it one question from the fixed list")
            }
        }
        let long = "Quarterly planning with the whole product organisation"
        for (host, place) in [("https://a-very-long-name-of-a-practice.example/x", nil), ("", "Primary School at the Old Market, Assembly Hall, Entrance B")] {
            show(long, url: host, location: place)
            await look(NSSize(width: 900, height: 700)) { found in
                let title = found.first { $0.label == long }?.frame.width ?? 0
                check(title > 300, "a long \(place == nil ? "host" : "place") leaves the title its room (\(Int(title)) pt)")
            }
        }
        await host(check)
        Snapshots.reset()
    }

    /// Where a stranger's link really leads stands there whole at every width, or there is no button.
    private static func host(_ check: Check) async {
        let now = Calendar.current.date(bySettingHour: 13, minute: 55, second: 0, of: Date()) ?? Date()
        var stranger = CalendarEvent(id: "e", title: "Your account needs attention", start: now.addingTimeInterval(-20 * 3600), end: now.addingTimeInterval(3600), calendar: "Work",
                                     url: "https://accounts.google.com.secure-login-session-4711.evil.example/x")
        func show(_ status: CalendarEvent.ParticipantStatus) {
            stranger.selfStatus = status
            TodayModel.shared.day.show(.on, day: Day.make(DayFacts(events: .items([stranger]), reminders: .items([]), readAt: now), matters: [], now: now, calendar: .current, language: "de"))
        }
        let button = T("Open Link", table: "Today") + ", " + stranger.title
        show(.pending)
        let open = window(DayCard(today: .shared), NSSize(width: 560, height: 300))
        _ = await holds { elements(in: open).contains { $0.label == stranger.title } }
        let offered = elements(in: open).map(\.label)
        open.orderOut(nil); open.contentView = nil
        check(offered.contains(stranger.title) && offered.contains { $0.contains("noch nicht beantwortet") } && !offered.contains { $0.contains("evil.example") || $0 == button },
              "an invitation nobody answered has no button and says so")
        show(.accepted)
        var wrong: [Int] = [], without: [Int] = []
        for width in stride(from: 160, through: 760, by: 24) {
            let window = window(DayCard(today: .shared), NSSize(width: width, height: 300))
            _ = await holds { elements(in: window).contains { $0.label == stranger.title } }
            let found = elements(in: window)
            window.orderOut(nil); window.contentView = nil
            guard found.contains(where: { $0.label == button }) else { without.append(width); continue }
            let host = found.first { $0.label.hasSuffix("evil.example") }
            let whole = host.map { NSHostingView(rootView: Text($0.label).font(Typo.footnote).monospacedDigit().fixedSize()).fittingSize.width } ?? .infinity
            if host == nil || host!.frame.width < whole - 1 || host!.frame.maxX > CGFloat(width) { wrong.append(width) }
        }
        // A window of 640 pt leaves the card 352.
        check(wrong.isEmpty && without.allSatisfy { $0 < 340 } && without.contains(160),
              "the end of a stranger's host stands there whole at every width, or without a button (cut at \(wrong), no button at \(without))")
    }

    /// The new document of the day: its button says that it asks, its name opens the file, and only asking is an answer.
    private static func document(_ check: Check) async {
        let coordinator = ProactivityCoordinator.shared, file = "/nowhere/Bill.pdf"
        var bill = matter("New document: Bill.pdf", .watchedFile)
        bill.preparedFiles = [file]
        coordinator.configureForSnapshot(enabled: true, openMatters: [bill])
        let day = Day.make(DayFacts(events: .items([]), reminders: .items([]), readAt: Date()), matters: [bill], now: Date(), calendar: .current, language: "en")
        TodayModel.shared.day.show(.on, day: day)
        let open = coordinator.openURL
        var opened: [String] = []
        coordinator.openURL = { opened.append($0.path); return true }
        let window = window(DayCard(today: .shared), NSSize(width: 560, height: 300))
        defer { coordinator.openURL = open; window.orderOut(nil); window.contentView = nil; Snapshots.reset() }
        _ = await holds { elements(in: window).contains { $0.label == "Bill.pdf" } }
        let found = elements(in: window)
        check(found.contains { $0.label == T("Ask About It", table: "Today") + ", Bill.pdf" } && !found.contains { $0.label.hasPrefix(T("Open", table: "Views") + ",") },
              "the button beside a new document says that it asks about it")
        found.filter { $0.label == "Bill.pdf" }.forEach { $0.press() }
        check(opened == [file] && coordinator.openMatters.count == 1, "a click on its name opens the file and leaves the item where it is: \(opened)")
    }

    // MARK: For You

    /// In a narrow window an amount and the day it is due stand there whole, and the buttons below them.
    private static func narrow(_ check: Check) async {
        let words = "An invoice from Stadtwerke for October, 84.20 €, due on 30 November."
        var bills = ["One", "Two"].map { matter($0, .watchedFile) }
        for index in bills.indices { bills[index].summary = words }
        ProactivityCoordinator.shared.configureForSnapshot(enabled: true, openMatters: bills)
        let window = window(ChatView(chat: .shared, setup: .shared, showingForYou: true), NSSize(width: 640, height: 860))
        defer { window.orderOut(nil); window.contentView = nil; Snapshots.reset() }
        _ = await holds { elements(in: window).filter { $0.label == words }.count == 2 }
        // The second one is a line, the first is in hand.
        let found = elements(in: window), text = found.filter { $0.label == words }.min { $0.frame.minY < $1.frame.minY }?.frame ?? .zero
        let whole = NSHostingView(rootView: Text(words).font(Typo.footnote).fixedSize(horizontal: false, vertical: true).frame(width: text.width)).fittingSize.height
        let done = found.filter { $0.label == T("Done", table: "Island") }.map(\.frame).min { $0.minY < $1.minY } ?? .zero
        check(text.height >= whole - 1 && whole > 20 && !done.isEmpty && done.maxY <= text.minY,
              "in a narrow window the line of an item is whole, its buttons below it (\(Int(text.height)) of \(Int(whole)) pt)")
    }

    private static func matter(_ title: String, _ kind: ProactiveMatterKind, _ minutesAgo: Double = 5, state: ProactiveMatterState = .open, until: Date? = nil) -> ProactiveMatter {
        let date = Date().addingTimeInterval(-minutesAgo * 60)
        return ProactiveMatter(kind: kind, matterKey: title, sourceRef: "check", sourceVersion: "1", title: title, summary: "Two words", preparedPrompt: "Look.",
                               state: state, snoozedUntil: until, createdAt: date, updatedAt: date)
    }

    /// Real key events through the real page.
    private static func keys(_ check: Check) async {
        let coordinator = ProactivityCoordinator.shared
        coordinator.configureForSnapshot(enabled: true, openMatters: [matter("Brief", .morningBrief, 1), matter("Bill", .watchedFile, 2), matter("Moved", .calendarChange, 3)])
        let window = window(ChatView(chat: .shared, setup: .shared, showingForYou: true), NSSize(width: 1240, height: 860))
        defer { window.orderOut(nil); window.contentView = nil }
        guard await holds({ views(KeyCatcher.Catcher.self, in: window.contentView).first?.handle != nil }),
              let catcher = views(KeyCatcher.Catcher.self, in: window.contentView).first else { return check(false, "For You listens to keys") }
        func press(_ characters: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = [], held: Bool = false) -> Bool {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                               characters: characters, charactersIgnoringModifiers: characters, isARepeat: held, keyCode: code) else { return false }
            return catcher.take(event)
        }
        func open() -> Set<String> { Set(coordinator.openMatters.map(\.title)) }

        window.makeFirstResponder(nil)
        for (characters, code) in [("e", UInt16(14)), ("l", 37), ("\u{7F}", 51)] { _ = press(characters, code, held: true) }
        check(open().count == 3 && coordinator.snoozedMatters.isEmpty, "a key held down answers nothing")
        coordinator.show(coordinator.openMatters)
        check(press("e", 14) && open() == ["Brief", "Moved"], "E marks the first item done, and what needs the person comes first")
        check(press("l", 37) && open() == ["Brief"] && coordinator.snoozedMatters.map(\.title) == ["Moved"], "L puts the next one off")
        check((coordinator.snoozedMatters.first?.snoozedUntil ?? .distantPast) > Date(), "until a moment that lies ahead")
        check(press("z", 6, .command) && open() == ["Brief", "Moved"] && coordinator.snoozedMatters.isEmpty, "⌘Z brings it back")
        check(press("z", 6, .command) && open() == ["Brief", "Bill", "Moved"], "and the one before that")
        check(!press("z", 6, .command), "with nothing left to take back ⌘Z belongs to the rest of the app")
        check(press("\u{F701}", 125) && press("\u{F701}", 125) && press("\u{7F}", 51) && open() == ["Bill", "Moved"], "the arrows choose the item and ⌫ marks it done")
        check(!press("e", 14, .command) && !press("a", 0) && open().count == 2, "other keys pass through")

        // While somebody types in the search field, its letters are letters.
        let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 80, height: 20))
        window.contentView?.addSubview(field)
        window.makeFirstResponder(field)
        check(!press("e", 14) && !press("z", 6, .command) && open().count == 2, "typing in a field never answers an item")
        field.removeFromSuperview()

        // The trackpad's swipes, as the list itself reports them.
        func swipes(_ edge: NSTableView.RowActionEdge) -> [[String]] {
            views(NSTableView.self, in: window.contentView).flatMap { table in
                (0..<table.numberOfRows).compactMap { table.delegate?.tableView?(table, rowActionsForRow: $0, edge: edge).map(\.title) }.filter { !$0.isEmpty }
            }
        }
        let later = LaterChoice.choices(now: Date(), calendar: .autoupdatingCurrent).map { $0.title(language: RoutineUI.language) }
        // The list catches up with the keys above first.
        let settled = await holds { swipes(.leading) == [[T("Done", table: "Island")], [T("Done", table: "Island")]] }
        let trailing = swipes(.trailing)
        check(settled && trailing.count == 2 && trailing.allSatisfy { Set($0) == Set(later) },
              "a swipe to one side is Done, to the other the times to come back")
    }

    /// The actions with a real store in a folder of their own.
    private static func desk(_ check: Check, _ folder: URL) async {
        let base = folder.appendingPathComponent("desk", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            var settings = PippaSettings.load(from: base)
            var calm = settings.effectiveProactivity
            calm.enabled = true
            settings.proactivity = calm
            try settings.save(to: base)
            let store = try ProactiveMatterStore(baseDirectory: base)
            func prepare(_ title: String) async throws {
                _ = try await store.upsertPrepared(ProactiveMatterDraft(kind: .watchedFile, matterKey: title, sourceRef: "check", sourceVersion: "1", title: title, summary: "",
                                                                        preparedPrompt: "Look."), now: Date().addingTimeInterval(-60))
            }
            try await prepare("Bill")
            try await prepare("Letter")
            let coordinator = ProactivityCoordinator(directory: base), desk = MorningDesk(coordinator: coordinator)
            coordinator.readAgain()
            guard await holds({ coordinator.openMatters.count == 2 }), let first = desk.current else { return check(false, "For You reads what is prepared") }
            desk.done(first)
            check(coordinator.openMatters.count == 1 && desk.receipt?.title == first.title && desk.current?.id != first.id, "Done leaves at once and offers Undo")
            guard await holdsAsync({ try await store.matter(id: first.id)?.state == .resolved }) else { return check(false, "Done is written down") }
            desk.undo()
            check(coordinator.openMatters.count == 2 && desk.current?.id == first.id && desk.receipt == nil, "Undo brings it back at once, into the hand")
            check(await holdsAsync { try await store.matter(id: first.id)?.state == .open }, "and in the store")

            // Undo right after Done, before the store has written anything.
            desk.done(first)
            let saved = desk.receipt?.answer.saved
            desk.undo()
            // Until Done really is in the store, however busy the Mac; then Undo has to follow, and stay.
            let written = await saved?.value != nil
            var steady = 0
            for _ in 0..<400 where steady < 10 {
                try await Task.sleep(for: .milliseconds(10))
                steady = try await store.matter(id: first.id)?.state == .open && coordinator.openMatters.count == 2 ? steady + 1 : 0
            }
            check(written && steady == 10, "Undo in the same moment wins")

            // Put off, and its time passes while nothing else happens.
            _ = try await store.apply(.snooze(until: Date().addingTimeInterval(0.1)), to: first.id)
            try await Task.sleep(for: .milliseconds(150))
            coordinator.readAgain()
            check(await holds { coordinator.openMatters.count == 2 && coordinator.snoozedMatters.isEmpty }, "what was put off is open again when its time has come")

            // Somebody deleted the item under the page: the answer can't be saved, and the page says so.
            let gone = matter("Gone", .watchedFile)
            coordinator.show(coordinator.openMatters + [gone])
            desk.done(gone)
            check(await holds { desk.failed && desk.receipt == nil }, "an answer that couldn't be saved is not called done")

            let broken = folder.appendingPathComponent("broken", isDirectory: true)
            try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
            try settings.save(to: broken)
            try Data("no folder".utf8).write(to: broken.appendingPathComponent("Proactivity"))
            let unreadable = ProactivityCoordinator(directory: broken)
            unreadable.readAgain()
            check(await holds { unreadable.couldNotRead }, "a store that can't be opened is not an empty day")
        } catch { check(false, "For You with a store: \(error)") }
    }

    /// A notice nobody has seen comes back after a restart. Once seen it makes room for the next one and stays in For You.
    private static func notices(_ check: Check, _ folder: URL) async {
        let base = folder.appendingPathComponent("notices", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            var settings = PippaSettings.load(from: base)
            settings.proactivity = ProactivitySettings(enabled: true, quietHoursEnabled: false)
            try settings.save(to: base)
            let store = try ProactiveMatterStore(baseDirectory: base), now = Date()
            func prepare(_ title: String) async throws -> ProactiveMatter? {
                try await store.upsertPrepared(ProactiveMatterDraft(kind: .watchedFile, matterKey: title, sourceRef: "check", sourceVersion: "1", title: title, summary: "",
                                                                    preparedPrompt: "Look."), now: now.addingTimeInterval(-60)).matter
            }
            guard let first = try await prepare("Bill") else { return check(false, "a notice is prepared") }
            _ = try await store.recordDelivery(matterID: first.id, kind: first.kind, dayKey: ProactiveMatterStore.dayKey(for: now), cap: 2)
            let coordinator = ProactivityCoordinator(directory: base)
            coordinator.focusReader = StubFocusStatusReader()
            await coordinator.evaluateIslandDelivery(matterStore: store, now: now)
            check(coordinator.activeNudge?.id == first.id, "a notice nobody has seen is back after a restart")
            coordinator.noticeSeen(first.id)
            await coordinator.evaluateIslandDelivery(matterStore: store, now: now)
            await coordinator.refreshPublishedState()
            let state = try await store.matter(id: first.id)?.state
            check(coordinator.activeNudge == nil && coordinator.openMatters.map(\.id) == [first.id] && state == .offered, "a seen notice does not come back and stays open in For You")
            let second = try await prepare("Letter")
            await coordinator.evaluateIslandDelivery(matterStore: store, now: now)
            check(second != nil && coordinator.activeNudge?.id == second?.id, "and the next notice can come")
            coordinator.update { $0.enabled = false }
            coordinator.update { $0.enabled = true }
            await coordinator.evaluateIslandDelivery(matterStore: store, now: now)
            check(second != nil && coordinator.activeNudge?.id == second?.id, "a notice nobody has seen is back after a pause, not the seen one")
            coordinator.update { $0.enabled = false }
        } catch { check(false, "notices with a store: \(error)") }
    }

    /// Pausing takes nothing away: what is prepared and the routines stay in view, also after a restart, and can be
    /// answered and changed. Nothing new comes and no notice shows.
    private static func pausing(_ check: Check, _ folder: URL) async {
        let base = folder.appendingPathComponent("paused", isDirectory: true), never = folder.appendingPathComponent("never", isDirectory: true)
        do {
            for place in [base, never] { try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true) }
            var settings = PippaSettings.load(from: base)
            settings.proactivity = settings.effectiveProactivity
            settings.proactivity?.enabled = true
            try settings.save(to: base)
            let matters = try ProactiveMatterStore(baseDirectory: base), routines = try ProactiveRoutineStore(baseDirectory: base)
            for title in ["Bill", "Letter"] {
                _ = try await matters.upsertPrepared(ProactiveMatterDraft(kind: .watchedFile, matterKey: title, sourceRef: "check", sourceVersion: "1", title: title, summary: "",
                                                                          preparedPrompt: "Look."), now: Date().addingTimeInterval(-60))
            }
            let routine = ProactiveRoutine(title: "Unread invoices", instruction: "Check my unread mail for invoices.", template: .customCheck,
                                           trigger: .schedule(.daily(hour: 8, minute: 30)), executionMode: .prepareForChat, deliveryMode: .deskOnly, createdAt: Date())
            try await routines.upsert(routine)
            func isThere(_ coordinator: ProactivityCoordinator) -> Bool { coordinator.openMatters.count == 2 && coordinator.routines.map(\.title) == [routine.title] }

            let running = ProactivityCoordinator(directory: base)
            running.readAgain()
            guard await holds({ isThere(running) }) else { return check(false, "For You reads what is prepared and the routines") }
            let named = running.menuNotice != nil
            running.setEnabled(false)
            try await Task.sleep(for: .milliseconds(50))
            check(isThere(running) && running.isPaused, "pausing For You leaves what is prepared and the routines in view")
            check(named && running.menuNotice == nil && running.activeNudge == nil && running.nextScheduledSummary == nil, "while it is paused nothing is announced")

            let restarted = ProactivityCoordinator(directory: base), desk = MorningDesk(coordinator: restarted)
            restarted.start()
            check(await holds { isThere(restarted) } && restarted.isPaused, "after a restart it is still paused, with everything there")
            guard let first = desk.current else { return check(false, "an item is in hand while For You is paused") }
            desk.done(first)
            check(await holdsAsync { try await matters.matter(id: first.id)?.state == .resolved } && restarted.openMatters.count == 1, "an item can be answered while For You is paused")
            restarted.toggleRoutine(routine.id, enabled: false)
            check(await holdsAsync { try await routines.routine(id: routine.id)?.enabled == false } && restarted.isPaused, "and a routine switched off, which resumes nothing")

            let new = ProactivityCoordinator(directory: never)
            new.start()
            try await Task.sleep(for: .milliseconds(100))
            check(!new.isPaused && !FileManager.default.fileExists(atPath: never.appendingPathComponent("Proactivity").path), "who never switched For You on has no store on disk")
        } catch { check(false, "For You while paused: \(error)") }
    }

    private static func pausedPage(_ check: Check) async {
        ProactivityCoordinator.shared.configureForSnapshot(enabled: false, openMatters: [matter("Bill", .watchedFile), matter("Moved", .calendarChange)],
                                                           routines: [ProactiveRoutine(title: "Unread invoices", instruction: "", template: .customCheck, trigger: .schedule(.daily(hour: 8, minute: 30)), createdAt: Date())])
        let window = window(ChatView(chat: .shared, setup: .shared, showingForYou: true), NSSize(width: 1240, height: 860))
        defer { window.orderOut(nil); window.contentView = nil; Snapshots.reset() }
        _ = await holds { elements(in: window).contains { $0.label.contains("Moved") } }
        let labels = elements(in: window).map(\.label)
        check(labels.contains(T("Paused. Your routines wait until you resume.", table: "Today")) && ["Bill", "Moved"].allSatisfy { title in labels.contains { $0.hasSuffix(title) } }
              && labels.contains(T("Resume", table: "Views")), "the page says that it is paused, shows the items and offers to resume")
    }

    private static func holdsAsync(_ condition: () async throws -> Bool) async -> Bool {
        for _ in 0..<200 {
            if (try? await condition()) == true { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    // MARK: A question that comes back

    private static func offer(_ check: Check, _ folder: URL) async {
        let base = folder.appendingPathComponent("offer", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let chat = ChatModel.shared, question = "Weather in Cologne tomorrow?", key = MemoryQuestionKey()
        final class Stand { var now = Date(), isInFront = false }
        let stand = Stand()
        let monday = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 8, minute: 10)) ?? Date()
        func day(_ index: Int) -> Date { Calendar.current.date(byAdding: .day, value: index, to: monday) ?? monday }
        let today = TodayModel(day: DayModel(source: FullCalendar(events: 0, reminders: 3)), directory: base, key: key,
                               isInFront: { stand.isInFront }, now: { stand.now })
        func conversation(_ id: String, _ answer: ChatMessage = ChatMessage(role: .assistant, text: "Dry.")) {
            chat.showSample([Conversation(id: id, title: id, updated: Date(), messages: [ChatMessage(role: .user, text: question), answer])], current: id, answering: false)
        }
        func ask(_ text: String, on index: Int, files: Bool = false, opens: Bool = true, in id: String = "a") async {
            stand.now = day(index)
            today.sent(text, withFiles: files, opensConversation: opens, in: id)
            try? await Task.sleep(for: .milliseconds(60))
        }
        let file = base.appendingPathComponent("Proactivity/questions.json")

        conversation("a")
        for index in 0..<4 { await ask(question, on: index) }
        check(!FileManager.default.fileExists(atPath: file.path), "nothing is counted before the app has started (snapshots, checks, --ask)")
        today.start()

        // What the chat itself says about a message: with a file, the first one, a later one.
        let numbers = base.appendingPathComponent("numbers.pdf")
        chat.startForCheck = { _, _, _ in }
        for index in 0..<4 {
            stand.now = day(index)
            chat.showSample([], current: nil, answering: false)
            chat.submit(ShareComposer(text: "Explain all the numbers", files: [numbers]))
            conversation("a")
            chat.submit(ShareComposer(text: "And the day after tomorrow"))
            try? await Task.sleep(for: .milliseconds(60))
        }
        check(!FileManager.default.fileExists(atPath: file.path), "a message with a file or inside a conversation is not counted")
        chat.showSample([], current: nil, answering: false)
        chat.submit(ShareComposer(text: "Which trains go to the airport"))
        check(await holds { FileManager.default.fileExists(atPath: file.path) }, "one that opens a conversation is")
        try? FileManager.default.removeItem(at: file)
        chat.startForCheck = nil

        // Pippa's own buttons on the start page: her words, not a habit.
        today.setShowsDay(true)
        var asked: Set<String> = []
        chat.startForCheck = { _ = ($0, $2); asked.insert($1) }
        for index in 0..<4 {
            stand.now = day(index)
            for name in ["Go through 3 due reminders", T("Mails to answer", table: "App")] {
                chat.showSample([], current: nil, answering: false)
                let page = window(Welcome(chat: chat, setup: .shared, today: today), NSSize(width: 1000, height: 760))
                _ = await holds { elements(in: page).contains { $0.label == name } }
                elements(in: page).first { $0.label == name }?.press()
                try? await Task.sleep(for: .milliseconds(60))
                page.orderOut(nil); page.contentView = nil
            }
            // And one of the island's.
            chat.showSample([], current: nil, answering: false)
            Island.shared.sendQuickPrompt(T("Find any deadlines, dates, or action items in this.", table: "Island").replacingOccurrences(of: " in this", with: ""))
            try? await Task.sleep(for: .milliseconds(60))
        }
        chat.startForCheck = nil
        today.setShowsDay(false)
        check(asked.count == 3 && !FileManager.default.fileExists(atPath: file.path) && today.offer == nil, "Pippa's own suggestions are no habit (\(asked.count) asked)")
        try? FileManager.default.removeItem(at: file)

        // None of these is a habit: a file, a later message, a question For You prepared, a routine in the person's own words.
        chat.suggest("What changes for my Friday?")
        chat.composer = ShareComposer()
        for index in 0..<4 {
            await ask("Explain the numbers in here", on: index, files: true)
            await ask("And the day after that", on: index, opens: false)
            await ask("What changes for my Friday?", on: index)
            await ask("Every morning at 8 check my unread mail", on: index)
            await ask(T("Summarize the web page I have open in Safari.", table: "Island"), on: index)
        }
        check(!FileManager.default.fileExists(atPath: file.path) && today.offer == nil, "files, later messages, prepared questions and routines are not counted")

        for index in 0..<2 { await ask(question, on: index) }
        check(today.offer == nil && FileManager.default.fileExists(atPath: file.path), "two days are no habit")
        await ask(question, on: 2)
        check(today.offer == nil, "nothing is offered while the window is not in front")
        stand.isInFront = true
        conversation("b")
        try? await Task.sleep(for: .milliseconds(60))
        check(today.offer == nil, "or while another conversation is open")
        var failed = ChatMessage(role: .assistant, text: ""), stopped = ChatMessage(role: .assistant, text: "Dr")
        failed.error = "No connection"; stopped.stopped = true
        for answer in [failed, stopped] {
            conversation("a", answer)
            try? await Task.sleep(for: .milliseconds(60))
            check(today.offer == nil, "or under an answer that failed or was stopped")
        }
        conversation("a")
        check(await holds { today.offer != nil }, "the third day offers in the conversation it was asked in")
        check(today.offer?.question == question && today.offer?.schedule == .weekdays(hour: 8, minute: 15), "with the usual time filled in")
        if let offer = today.offer {
            let form = RoutineForm(seed: .learned(offer.question, offer.schedule))
            check(form.trigger == .schedule(offer.schedule) && form.instruction == question && form.canSave, "and the editor opens ready to save")
            // This routine only brings the question back, so neither the bar nor the editor may promise an answer.
            TodayModel.shared.showForSnapshot(offer: offer)
            let bar = window(LearnedRoutineBar(chat: chat), NSSize(width: 700, height: 80))
            let words = elements(in: bar).map(\.label).joined(separator: "\n")
            bar.orderOut(nil); bar.contentView = nil
            var quiet = form
            quiet.executionMode = .localAIReadOnly
            check(form.routine(language: "en").executionMode == .prepareForChat && words.contains("bring the question back") && !words.contains("ready for you")
                  && form.outcome.contains("your question waits") && quiet.outcome.contains("without the web"),
                  "the offer and the editor say what the routine does: it brings the question back, and the AI on this Mac has no web")
            TodayModel.shared.showForSnapshot()
        }
        await ask("Thanks, and on Sunday", on: 2, opens: false)
        check(today.offer == nil, "it goes with the next message")
        for index in 3..<8 { await ask(question, on: index) }
        check(today.offer == nil, "and never comes back for this question")

        await ask("Emails to answer today", on: 7)
        func counts() -> Bool { ((try? String(contentsOf: file, encoding: .utf8)) ?? "").contains("2026-12") }
        let counted = counts()
        // Four weeks later nothing countable was asked: the next launch forgets the days all the same.
        let later = TodayModel(day: DayModel(source: FullCalendar(events: 0, reminders: 0)), directory: base, key: key, isInFront: { false }, now: { day(40) })
        later.start()
        check(await holds { !counts() } && counted, "counts are gone after four weeks, whether or not anything is asked")

        await ask("Emails to answer today", on: 8)
        let again = counts()
        today.setLearnsRoutines(false)
        check(again && !counts() && PippaSettings.load(from: base).today?.learnsRoutines == false, "the switch deletes the counts before it returns and is remembered")
        chat.onSend = nil; chat.onOwnWords = nil
    }

    /// An online AI that may not read this Mac can't answer a question about the day, so none is offered.
    private static func onlineAI(_ check: Check, _ folder: URL) async {
        let base = folder.appendingPathComponent("online", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        try? TodaySettings(showsDay: true).save(to: base)
        let model = PiModelSelection(providerID: "openai", modelID: "gpt-fixture", providerName: "OpenAI"), online = ShareDestination(model, recipient: "account-a")
        var settings = InferenceSettings(piModel: model)
        SettingsModel.shared.showForSnapshot(settings, destination: online)
        let today = TodayModel(day: DayModel(source: FullCalendar(), language: "en"), directory: base, key: MemoryQuestionKey())
        today.start()
        let window = window(Welcome(chat: .shared, setup: .shared, today: today), NSSize(width: 1000, height: 760))
        func found(_ words: String) -> Bool { elements(in: window).contains { $0.label.hasPrefix(words) } }
        check(await holds { found("Join, ") && found(T("Write a polite reply…", table: "App")) } && !found("Prepare for “"),
              "beside an online AI without Mac access the day suggests nothing")
        settings.macAccess = online
        SettingsModel.shared.showForSnapshot(settings, destination: online)
        check(await holds { found("Prepare for “") }, "with Mac access it does")
        window.orderOut(nil); window.contentView = nil
        ChatModel.shared.onSend = nil; ChatModel.shared.onOwnWords = nil
    }
}
