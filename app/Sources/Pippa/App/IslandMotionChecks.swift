import AppKit
import PippaCore

/// `Pippa --check-island [folder]`: the real island on this display with made-up content. Steps its springs by hand, so it
/// runs without a visible screen, and proves that opening, closing and a new height are one movement and that every way
/// out ends in the same clean state. With a folder it also leaves the film: one strip of pictures per movement and the
/// numbers beside it. Reads no calendar, opens no conversation of the person and asks no AI.
@MainActor
enum IslandMotionChecks {
    /// Stands in for the person's calendar, which no check reads, and counts how often it was asked.
    final class InventedDay: DaySource, @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        private let made: [CalendarEvent]
        init(_ events: [CalendarEvent] = []) { made = events }
        var reads: Int { lock.withLock { count } }
        func allows(_ integration: Integration) -> Bool { true }
        func events(in interval: DateInterval) async throws -> [CalendarEvent] { lock.withLock { count += 1 }; return made }
        func reminders(dueBefore: Date) async throws -> [ReminderItem] { [] }
    }

    private struct Frame { var height, compact, content, drop: CGFloat, oneMark: Bool, picture: NSBitmapImageRep? }

    static func run(into folder: URL?) async -> Int32 {
        var failures = 0
        func check(_ ok: Bool, _ name: String) {
            print("\(ok ? "PASS" : "FAIL") \(name)")
            if !ok { failures += 1 }
        }
        NSApp.setActivationPolicy(.accessory)
        let soon = Date().addingTimeInterval(90)
        let made = CalendarEvent(id: "e", title: "A made-up event", start: soon, end: soon.addingTimeInterval(1_800), calendar: "", url: "https://zoom.us/j/1")
        let calendar = InventedDay([made])
        IslandActivities.shared.source = calendar
        SetupModel.shared.showForSnapshot(.ready(adoptedFrom: nil))
        SettingsModel.shared.showForSnapshot(InferenceSettings())
        ProactivityCoordinator.shared.configureForSnapshot(enabled: false)
        let island = Island.shared, chat = ChatModel.shared
        chat.showSample([], current: nil, answering: false)
        island.start()
        guard island.isShown, let presenter = island.presenter, let here = presenter.placement else {
            print("No display for the island.")
            return 2
        }
        presenter.reduceMotion = { false }
        presenter.isFilmed = true
        if let folder { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

        /// Steps at 60 frames a second until nothing moves, at most two seconds.
        func film(_ name: String, limit: Int = 120, takesPictures: Bool = true) async -> [Frame] {
            var frames = [frame(presenter, picture: folder != nil && takesPictures)]
            for index in 1...limit where !presenter.isStill {
                presenter.advance(by: 1.0 / 60)
                if index % 3 == 0 { await Task.yield() }
                frames.append(frame(presenter, picture: folder != nil && takesPictures && index % 2 == 0))
            }
            if let folder { save(name, frames, to: folder) }
            return frames
        }
        /// SwiftUI lays out and reports its height a moment later.
        func settle() async {
            for _ in 0..<6 { try? await Task.sleep(for: .milliseconds(60)); presenter.view.layoutSubtreeIfNeeded() }
        }
        func rises(_ values: [CGFloat]) -> Bool { zip(values, values.dropFirst()).allSatisfy { $1 >= $0 - 0.01 } }
        func falls(_ values: [CGFloat]) -> Bool { rises(values.reversed()) }
        let visible = NSScreen.main?.visibleFrame ?? .zero
        let menuBar = IslandPlacement.menuBar(anchor: CGRect(x: visible.maxX - 160, y: visible.maxY, width: 30, height: 24), visible: visible)

        // MARK: One movement

        let field = SelectedText(app: FrontApp(name: "TextEdit", bundleID: "test.pippa.editor", pid: 1), element: SelectionHandle(1), text: "A made-up sentence that is a little longer than it needs to be.",
                                 range: nil, placing: .notAllowed)
        for (placement, side, tag) in [(here, here.isNotch ? "at the notch" : "under the menu bar", ""), (menuBar, "under the menu bar", "menubar-")]
            where tag.isEmpty || here.isNotch {
            island.placementForCheck = placement
            chat.showSample([], current: nil, answering: false)
            IslandSelection.shared.show(.nothing)
            island.toggle()
            IslandSelection.shared.show(.text(field))
            await settle()
            var frames = await film(tag + "open")
            check(frames.count > 10 && rises(frames.map(\.height)) && rises(frames.map(\.content)) && falls(frames.map(\.compact)) && falls(frames.map(\.drop))
                  && frames.last?.content == 1 && frames.last?.drop == 0,
                  "opening \(side): the shape only grows while its content only appears (\(frames.count) frames)")
            if placement.isNotch { check(frames.allSatisfy(\.oneMark), "opening \(side): there is one mark, and it moves") }
            let small = frames.last?.height ?? 0

            // A finished answer replaces the chip while the island is open.
            let answer = ChatMessage(role: .assistant, text: (1...9).map { "Line \($0) of a made-up answer." }.joined(separator: "\n\n"))
            chat.showSample([Conversation(id: "film", title: "Film", updated: Date(), messages: [ChatMessage(role: .user, text: "?"), answer])], current: "film", answering: false)
            IslandSelection.shared.show(.nothing)
            let top = header(presenter)
            island.showForSnapshot(.rest, fresh: answer.id)
            await settle()
            check(top != nil && header(presenter) == top, "a longer answer \(side): before the panel follows, the content still hangs from the top")
            frames = await film(tag + "grow")
            let tall = frames.last?.height ?? 0
            check(tall > small + 40 && rises(frames.map(\.height)) && frames.allSatisfy { $0.content == 1 && $0.drop == 0 },
                  "a longer answer \(side): the lower edge moves down once, the content never fades with it (\(Int(small)) to \(Int(tall)) pt)")
            island.showForSnapshot(.rest)
            await settle()
            frames = await film(tag + "shrink")
            check((frames.last?.height ?? 0) < tall - 40 && falls(frames.map(\.height)) && frames.allSatisfy { $0.content == 1 },
                  "less to show \(side): the lower edge moves up once")

            island.showForSnapshot(.rest, fresh: answer.id)
            await settle()
            _ = await film(tag + "grow-again", takesPictures: false)
            presenter.close()
            // What closing clears would change the height: not before the shape is gone.
            await settle()
            frames = await film(tag + "close")
            check(frames.count > 8 && falls(frames.map(\.height)) && falls(frames.map(\.content)) && rises(frames.map(\.compact)) && frames.last?.content == 0,
                  "closing \(side): the shape only shrinks while its content only goes (\(frames.count) frames)")
            if placement.isNotch { check(frames.allSatisfy(\.oneMark), "closing \(side): there is one mark, and it moves") }
            check(island.freshAnswer == nil, "an answer that was seen goes once the island is closed")

            // A long answer arrives while the island closes: it waits for the next opening.
            chat.showSample([], current: nil, answering: false)
            island.toggle()
            await settle()
            _ = await film(tag + "open-again", takesPictures: false)
            presenter.close()
            presenter.advance(by: 1.0 / 60)
            let late = ChatMessage(role: .assistant, text: (1...40).map { "Line \($0) of a long made-up answer." }.joined(separator: "\n\n"))
            chat.showSample([Conversation(id: "film", title: "Film", updated: Date(), messages: [ChatMessage(role: .user, text: "?"), late])], current: "film", answering: false)
            island.showForSnapshot(.rest, fresh: late.id)
            await settle()
            frames = await film(tag + "close-late", takesPictures: false)
            check(frames.count > 5 && falls(frames.map(\.height)) && island.freshAnswer == late.id,
                  "an answer that arrives while it closes \(side) does not push the shape open, and stays for the next opening")
            chat.showSample([], current: nil, answering: false)
            island.showForSnapshot(.rest)

            // Called back half way: from where it is, without a jump.
            island.toggle()
            for _ in 0..<8 { presenter.advance(by: 1.0 / 60) }
            presenter.close()
            for _ in 0..<4 { presenter.advance(by: 1.0 / 60) }
            let before = frame(presenter, picture: false)
            island.toggle()
            let after = frame(presenter, picture: false)
            frames = await film(tag + "reversal", takesPictures: false)
            var directions: [Bool] = []
            for (one, next) in zip(frames, frames.dropFirst()) where abs(next.height - one.height) > 0.01 { directions.append(next.height > one.height) }
            let turns = zip(directions, directions.dropFirst()).filter { $0 != $1 }.count
            check(abs(before.height - after.height) < 0.5 && turns <= 1, "opened again half way out \(side): it turns once and never jumps")

            // Reduce Motion: no shape moves, the window fades.
            presenter.close(animated: false)
            presenter.reduceMotion = { true }
            island.toggle()
            check(presenter.isStill && frame(presenter, picture: false).content == 1, "with Reduce Motion nothing moves: the open shape stands at once")
            presenter.close(animated: false)
            presenter.reduceMotion = { false }
        }
        island.placementForCheck = nil

        // MARK: Over a film, beside a selection, and a long text

        let activities = IslandActivities.shared, model = IslandSelection.shared
        func still() async {
            await settle()
            for _ in 0..<240 where !presenter.isStill { presenter.advance(by: 1.0 / 60) }
        }
        chat.showSample([], current: nil, answering: false)
        func answered(_ showsDay: Bool?, _ shown: Bool) async -> Bool {
            let before = calendar.reads
            if let showsDay { TodayModel.shared.setShowsDay(showsDay) }
            let gone = activities.events.isEmpty
            for _ in 0..<(shown ? 200 : 20) where !shown || activities.events.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
            return gone && activities.events == (shown ? [IslandEvent(made)] : []) && calendar.reads == before + (shown ? 1 : 0)
        }
        let undecided = await answered(nil, false), yes = await answered(true, true), no = await answered(false, false)
        check(undecided && yes && no, "the island reads the calendar only after a yes to showing the day, and a no takes the event away at once: \((undecided, yes, no))")
        activities.show(events: [IslandEvent(made)])
        activities.stageForCheck = .film
        island.refresh()
        let covered = island.status
        activities.stageForCheck = .desktop
        island.refresh()
        check(covered == .rest && island.status.tone == .notice("calendar"), "an event stays away over a film and shows on the desktop")
        activities.show()
        for (stage, opens) in [(IslandActivity.Stage.film, false), (.fullScreen, false), (.desktop, true)] {
            activities.stageForCheck = stage
            let asked = Task { await Approvals.shared.ask(IslandSnapshots.commandQuestion) }
            await still()
            let shown = island.status
            check(island.isOpen == opens && (opens || shown.showsCompact && shown == IslandStatus.words(for: .question, chat: chat, names: false)),
                  opens ? "on the desktop a question opens the island by itself" : "over an app that fills the display (\(stage)) a question shows small, without its content, and does not open the island")
            if !opens {
                activities.stageForCheck = .desktop
                island.refresh()
                await still()
                check(!island.isOpen && island.status.tone == .needsYou, "after that (\(stage)) it is still there and waits for a click")
                island.compactClicked()
                check(island.isOpen, "a click opens it")
            }
            Approvals.shared.cancelAll()
            _ = await asked.value
            await still()
            presenter.close(animated: false)
        }
        activities.stageForCheck = nil

        let sentence = "A made-up sentence that is a little longer than it needs to be."
        func selected(in access: IslandFlowChecks.Field) -> SelectedText? {
            if case .text(let text) = SelectionDesk(access).read(FrontApp(name: "TextEdit", bundleID: "com.apple.TextEdit", pid: 4711)) { text } else { nil }
        }
        func result(_ text: String, for selection: SelectedText) {
            let answer = ChatMessage(role: .assistant, text: "```draft\n\(text)\n```")
            chat.showSample([Conversation(id: "film", title: "Film", updated: Date(), messages: [ChatMessage(role: .user, text: "?"), answer])], current: "film", answering: false)
            model.show(.nothing, job: .init(selection: selection, task: .shorten, conversation: "film"))
            island.showForSnapshot(.rest, fresh: answer.id)
        }
        let access = IslandFlowChecks.Field("Hello. " + sentence + " Regards", selecting: sentence)
        if let selection = selected(in: access) {
            var heights: [String: [CGFloat]] = [:]
            for (name, show) in [("nothing", { model.show(.nothing) }), ("a selection", { model.show(.text(selection)) }), ("its result", { result("Short.", for: selection) })] as [(String, () -> Void)] {
                for events in [[], [IslandEvent(made)]] {
                    chat.showSample([], current: nil, answering: false)
                    activities.show(events: events)
                    island.toggle()
                    show()
                    island.refresh()
                    await still()
                    heights[name, default: []].append(presenter.view.shapeHeight)
                    presenter.close(animated: false)
                }
            }
            // Its button stands wherever the event does, as long as the host it leads to fits beside it. SwiftUI has its buttons
            // there only for an assistive app.
            NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true as NSNumber, with: "AXEnhancedUserInterface")
            let title = "A made-up event with a title that is far too long for one line", endless = String(repeating: "a", count: 60)
            var wrong: [String] = []
            for (url, label) in [("https://zoom.us/j/1", "Join"), ("https://accounts.google.com.praxis.example/t/1", "Open Link"), ("https://\(endless).example/x", nil)] {
                for works in [false, true] {
                    var event = made
                    (event.title, event.url) = (title, url)
                    let run = [ChatMessage(role: .user, text: "?"), ChatMessage(role: .assistant, text: "")]
                    chat.showSample(works ? [Conversation(id: "run", title: "", updated: Date(), messages: run)] : [], current: works ? "run" : nil, answering: works)
                    activities.show(events: [IslandEvent(event)])
                    island.toggle()
                    await still()
                    func has(_ key: String) -> Bool { button(T(key, table: "Today") + ", " + title, in: presenter.view.panel) != nil }
                    func isThere() -> Bool { button(T("Put this event away", table: "Island"), in: presenter.view.panel) != nil }
                    await until { isThere() && label.map(has) != false }
                    if !isThere() || ["Join", "Open Link"].filter(has) != [label].compactMap(\.self) { wrong.append("\(url), \(works ? "above a running answer" : "alone")") }
                    presenter.close(animated: false)
                }
            }
            chat.showSample([], current: nil, answering: false)
            check(wrong.isEmpty, "an event keeps its button, also above a running answer, unless the host it leads to doesn't fit: \(wrong)")
            func same(_ name: String) -> Bool { heights[name].map { $0.count == 2 && abs($0[0] - $0[1]) < 0.5 } == true }
            check(!same("nothing") && same("a selection") && same("its result"), "the next event shows in the open island, but not under a selection or its new text (\(heights))")

            // A text longer than the island: ⌘R goes through it first, and only then replaces.
            activities.show()
            let saved = (model.access, model.front)
            (model.access, model.front) = (access, { 4711 })
            let long = (1...40).map { "Line \($0) of a new made-up text." }.joined(separator: "\n")
            /// Through the app's own event queue, as from the keyboard.
            func key(_ type: NSEvent.EventType, again: Bool = false) {
                NSEvent.keyEvent(with: type, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: presenter.panel.windowNumber,
                                 context: nil, characters: "r", charactersIgnoringModifiers: "r", isARepeat: again, keyCode: 15).map { NSApp.postEvent($0, atStart: false) }
            }
            func pressReplace() { key(.keyDown); key(.keyUp) }
            presenter.panel.isKeyForCheck = false
            island.toggle()
            result(long, for: selection)
            await still()
            let unread = model.seen == nil
            key(.keyDown)
            // As a held key does it: between two repeats there is time to scroll.
            for _ in 0..<40 { key(.keyDown, again: true); try? await Task.sleep(for: .milliseconds(25)); presenter.view.layoutSubtreeIfNeeded() }
            await settle()
            check(model.seen == nil && access.text.contains(sentence), "⌘R held down shows one more page of a long new text and replaces nothing")
            key(.keyUp)
            var presses = 0
            while model.seen != long, presses < 20 { pressReplace(); presses += 1; await settle() }
            let untouched = access.text.contains(sentence)
            check(unread && presses > 1 && model.seen == long && untouched, "a long new text is shown to its end before it can replace anything (⌘R \(presses) times)")
            key(.keyDown)
            for _ in 0..<20 { key(.keyDown, again: true); try? await Task.sleep(for: .milliseconds(20)) }
            check(access.text.contains(sentence) && presenter.panel.isKeyWindow, "the keyboard stays in the island while ⌘R is held, so the app in front never gets it")
            key(.keyUp)
            for _ in 0..<100 where access.text.contains(sentence) { try? await Task.sleep(for: .milliseconds(10)) }
            await until { !model.isBusy }
            check(access.text == "Hello. " + long + " Regards", "then the same shortcut replaces the selection")
            presenter.close(animated: false)
            island.toggle()
            result("Short.", for: selection)
            await still()
            check(model.seen == "Short.", "a short new text can be replaced at once")
            presenter.close(animated: false)

            // The app names no field while the island has the keyboard. It gets it for the write, and the island has it back
            // when nothing was written.
            let field = IslandFlowChecks.Field("Hello. " + sentence + " Regards", selecting: sentence)
            field.keyboardIsAway = { Thread.isMainThread ? MainActor.assumeIsolated { presenter.panel.isKeyWindow } : DispatchQueue.main.sync { presenter.panel.isKeyWindow } }
            model.access = field
            island.toggle()
            result("Shorter.", for: selection)
            await still()
            let before = presenter.panel.isKeyWindow
            field.select("Hello")
            model.replace(with: "Shorter.")
            await until { !model.isBusy }
            check(before && model.note == .problem(.changed) && field.text.contains(sentence) && presenter.panel.isKeyWindow, "when nothing was written, the island has the keyboard again")
            field.select(sentence)
            model.replace(with: "Shorter.")
            await until { !model.isBusy }
            check(field.text == "Hello. Shorter. Regards" && island.isOpen && !presenter.panel.isKeyWindow, "for Replace the app in front has the keyboard, and keeps it for ⌘Z")
            presenter.close(animated: false)
            presenter.panel.isKeyForCheck = nil

            // The old text, from both places that offer it, into a pasteboard of its own.
            let board = NSPasteboard.withUniqueName(), general = model.pasteboard
            model.pasteboard = board
            for (name, show) in [("under the new text", { result("Short.", for: selection); model.show(.nothing, job: model.job, note: .problem(.unclear(app: "TextEdit", old: "The old text."))) }),
                                 ("alone", { chat.showSample([], current: nil, answering: false); model.show(.nothing, note: .problem(.undoGone(app: "TextEdit", old: "The old text."))) })] as [(String, () -> Void)] {
                board.clearContents()
                island.toggle()
                show()
                await still()
                // The first look only makes SwiftUI build them.
                var pressed = false
                await until { pressed = pressed || press(T("Copy Old Text", table: "Island"), in: presenter.view.panel); return pressed }
                check(pressed && board.string(forType: .string) == "The old text.", "Copy Old Text \(name) copies the old text")
                presenter.close(animated: false)
            }
            board.releaseGlobally()
            model.pasteboard = general
            (model.access, model.front) = saved
        } else {
            check(false, "the made-up field has a selection")
        }
        chat.showSample([], current: nil, answering: false)
        model.show(.nothing)
        island.showForSnapshot(.rest)

        // MARK: Every way out

        presenter.isFilmed = false
        func clean() -> String? {
            let state: [(Bool, String)] = [
                (!island.isOpen, "open"), (!presenter.isPresented, "presented"), (presenter.isStill && presenter.isIdle, "moving"),
                (presenter.panel.allowsKey == false && !presenter.panel.isKeyWindow, "has the keyboard"), (!island.dropMode, "drop tray"),
                (island.freshAnswer == nil, "old answer"), (island.continuing == nil && !island.startsFresh, "conversation choice"),
                (IslandSelection.shared.reading == .nothing, "selection"), (presenter.panel.alphaValue == 1, "faded"),
                (chat.draft == "half a question", "draft lost"),
            ]
            let wrong = state.filter { !$0.0 }.map(\.1)
            return wrong.isEmpty ? nil : wrong.joined(separator: ", ")
        }
        func post(_ event: NSEvent?) { if let event { NSApp.postEvent(event, atStart: false) } }
        let elsewhere = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 60, height: 40), styleMask: .borderless, backing: .buffered, defer: false)
        elsewhere.isReleasedWhenClosed = false
        elsewhere.orderFrontRegardless()
        let ways: [(String, () -> Void)] = [
            ("Escape", {
                post(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: presenter.panel.windowNumber,
                                      context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
            }),
            ("a click in another window of Pippa", {
                post(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 10, y: 10), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: elsewhere.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            }),
            ("a click in another app", { presenter.pressedOutside() }),
            ("⌥Space again", { presenter.panel.isKeyWindow ? island.ask(front: nil) : island.toggle() }),
            ("a display change", { NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil) }),
            ("another Space", { NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil) }),
        ]
        // The display link needs a display that draws; a locked or sleeping one does not.
        presenter.isFilmed = true
        for (moment, frames) in [("open", 60), ("half open", 6)] {
            for (name, leave) in ways {
                chat.draft = "half a question"
                island.ask(front: nil)
                IslandSelection.shared.show(.text(field))
                island.continuing = "film"
                for _ in 0..<frames { presenter.advance(by: 1.0 / 60) }
                let opened = island.isOpen
                leave()
                for _ in 0..<40 where island.isOpen { try? await Task.sleep(for: .milliseconds(10)) }
                for _ in 0..<120 where !presenter.isIdle { presenter.advance(by: 1.0 / 60) }
                try? await Task.sleep(for: .milliseconds(20))
                let wrong = clean()
                check(opened && wrong == nil, "\(name) while \(moment) ends in a clean state\(wrong.map { ": \($0)" } ?? "")")
            }
        }
        chat.draft = ""
        elsewhere.orderOut(nil)
        chat.showSample([], current: nil, answering: false)
        presenter.panel.orderOut(nil)
        return failures == 0 ? 0 : 1
    }

    /// The button with this label, pressed as VoiceOver presses it. SwiftUI's elements answer to the names of the
    /// accessibility methods, not to the protocol.
    private static func press(_ label: String, in view: NSView) -> Bool {
        guard let found = button(label, in: view) else { return false }
        found.perform(NSSelectorFromString("accessibilityPerformPress"))
        return true
    }

    private static func button(_ label: String, in view: NSView) -> NSObject? {
        func get(_ object: NSObject, _ name: String) -> Any? { object.responds(to: NSSelectorFromString(name)) ? object.value(forKey: name) : nil }
        var seen: Set<ObjectIdentifier> = [], open: [NSObject] = [view]
        while let object = open.popLast() {
            guard seen.insert(ObjectIdentifier(object)).inserted else { continue }
            if get(object, "accessibilityLabel") as? String == label, get(object, "accessibilityRole") as? String == NSAccessibility.Role.button.rawValue {
                return object
            }
            open += (object as? NSView)?.subviews ?? []
            open += ((get(object, "accessibilityChildren") as? [Any]) ?? []).compactMap { $0 as? NSObject }
        }
        return nil
    }

    private static func until(_ done: () -> Bool) async {
        for _ in 0..<200 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    private static func frame(_ presenter: IslandPresenter, picture: Bool) -> Frame {
        let view = presenter.view!
        var image: NSBitmapImageRep?
        if picture, view.bounds.width > 0, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            image = rep
        }
        // At the notch the header stays and the drawer below it comes and goes; under the menu bar the whole panel does.
        return Frame(height: view.shapeHeight, compact: view.compact.alphaValue, content: min(view.panel.alphaValue, view.edge.drawerAlpha), drop: view.edge.drawerOffset,
                     oneMark: abs(view.marks.compact - view.marks.panel) < 0.5, picture: image)
    }

    /// The top left of the open panel as drawn: her mark and her name.
    private static func header(_ presenter: IslandPresenter) -> Data? {
        let view = presenter.view!, panel = view.panel.convert(view.panel.bounds, to: view)
        let area = NSRect(x: panel.minX, y: panel.maxY - 30, width: 100, height: 30)
        guard let rep = view.bitmapImageRepForCachingDisplay(in: area) else { return nil }
        view.cacheDisplay(in: area, to: rep)
        return rep.tiffRepresentation
    }

    /// One strip of at most twelve pictures, and every frame's numbers.
    private static func save(_ name: String, _ frames: [Frame], to folder: URL) {
        let numbers = "frame\theight\tcompact\tcontent\tdrop\n" + frames.enumerated().map { index, frame in
            String(format: "%d\t%.1f\t%.3f\t%.3f\t%.1f", index, frame.height, frame.compact, frame.content, frame.drop)
        }.joined(separator: "\n") + "\n"
        try? Data(numbers.utf8).write(to: folder.appendingPathComponent("\(name).tsv"))
        let all = frames.compactMap(\.picture)
        guard !all.isEmpty else { return }
        let step = max(1, Int((Double(all.count) / 12).rounded(.up)))
        let shown = all.enumerated().filter { $0.offset % step == 0 || $0.offset == all.count - 1 }.map(\.element)
        let cell = NSSize(width: (shown.map(\.size.width).max() ?? 1) + 12, height: (shown.map(\.size.height).max() ?? 1) + 12)
        let strip = NSImage(size: NSSize(width: cell.width * CGFloat(min(6, shown.count)), height: cell.height * CGFloat((shown.count + 5) / 6)), flipped: false) { bounds in
            NSColor(srgbRed: 0.42, green: 0.48, blue: 0.6, alpha: 1).setFill()
            bounds.fill()
            for (index, rep) in shown.enumerated() {
                let origin = NSPoint(x: CGFloat(index % 6) * cell.width + 6, y: bounds.maxY - CGFloat(index / 6) * cell.height - rep.size.height)
                rep.draw(in: NSRect(origin: origin, size: rep.size), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            return true
        }
        guard let tiff = strip.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: folder.appendingPathComponent("\(name).png"))
    }
}
