import AppKit
import PiRPC
import PippaCore
import SwiftUI

/// A question in the middle of an answer: its buttons are in sight, she says that she waits, and nothing jumps when she
/// goes on. And what stands at the end of an answer can be read and clicked.
extension AnswerChecks {
    static func asking(_ check: (Bool, String) -> Void) async {
        ChatWindow.shared.staysClosed = true
        await opening(check)
        await waiting(check)
        await goingOn(check)
        await below(check)
        await jumping(check)
        await words(check)
    }

    private static let yes = "Search Now", no = "Not Now"
    private static let short = PiUIRequest(id: "short", method: "confirm", title: "Search the web?", message: "For: rent", options: [no, yes])
    /// As high as a card gets.
    private static let mail = PiUIRequest(id: "mail", method: "confirm", title: "Send this mail?",
                                          message: "To: anna@example.org\nCc: berger@example.org\n\nSubject: Friday\nFrom: me@example.org\n\nHello Anna,\n\n"
                                              + (1...30).map { "Point \($0): read the meters and take photos of the rooms." }.joined(separator: "\n"), options: [no, yes])
    private static let choice = PiUIRequest(id: "choice", method: "select", title: "Which calendar?", message: "", options: ["Private", "Work", "Family", "Something else…"])

    /// A running answer that has read one file and written nothing.
    private static func running(after earlier: Int = 0) -> [ChatMessage] {
        var answer = ChatMessage(role: .assistant, text: "")
        answer.steps = [Snapshots.step("a1", "read", ["path": "/Rent.md"], done: false, seconds: 6)]
        return (0..<earlier).flatMap { [asked("Question \($0)", 90), answered(String(repeating: "A sentence of an earlier answer that is long enough to wrap. ", count: 12))] }
            + [asked("What does it cost?", 5), answer]
    }

    private static func ask(_ request: PiUIRequest) { Task { _ = await Approvals.shared.ask(request) } }

    /// Where the words stand on the screen; the last ones, when they are there more than once.
    private static func place(_ words: String, in stage: Stage) -> NSRect? { said(in: stage.window.contentView).filter { $0.words == words && !$0.frame.isEmpty }.map(\.frame).min { $0.minY < $1.minY } }

    /// The upper edge of what lies over the conversation at the bottom: the message field with its buttons.
    private static func floor(_ stage: Stage) -> CGFloat {
        guard let field = stage.views(NSTextView.self).filter({ $0.isEditable && !($0 is AnswerTextView) }).last else { return .infinity }
        return stage.window.convertToScreen(field.convert(field.bounds, to: nil)).maxY
    }

    private static func opening(_ check: (Bool, String) -> Void) async {
        for (name, request, last) in [("short", short, yes), ("a long mail", mail, yes), ("a choice", choice, T("Cancel", table: "App"))] {
            for (width, height, earlier) in [(1240, 760, 0), (640, 560, 0), (1000, 700, 3)] as [(CGFloat, CGFloat, Int)] {
                for when in ["with", "in the middle of", "on a busy Mac with"] {
                    let stage = Stage(running(after: earlier), answering: true, width: width, height: height)
                    // VoiceOver reads along from the start: rows laid out before it are not in its tree until they change.
                    _ = said(in: stage.window.contentView)
                    if when == "in the middle of" { await stage.wait(1.4) }
                    ask(request)
                    // The first layout takes longer than the window may settle by the clock.
                    if when.hasPrefix("on") { Task { usleep(1_200_000) } }
                    let sees = await stage.holds { place(last, in: stage).map { $0.minY >= floor(stage) && $0.maxY < stage.window.frame.maxY - 40 } == true }
                    await stage.wait(1.3)
                    let button = place(last, in: stage), stays = button.map { $0.minY >= floor(stage) && $0.maxY < stage.window.frame.maxY - 40 } == true
                    check(sees && stays, "\(name) question \(when) an answer, \(Int(width)) pt wide, \(earlier) before: its buttons are in sight (\(Int(button?.minY ?? -1)) over \(Int(floor(stage))))")
                    let title = place(request.title, in: stage), step = stage.views(AnswerBodyView.self).last.map { stage.window.convertToScreen($0.convert($0.bounds, to: nil)) }
                    check((title.flatMap { title in step.map { $0.maxY - title.maxY } } ?? .infinity) < 60, "and it stands right under the line that says what she does (\(Int((step?.maxY ?? 0) - (title?.maxY ?? 0))) pt)")
                    Approvals.shared.cancelAll()
                    stage.close()
                }
            }
        }
    }

    /// While she waits for the person nothing looks like work.
    private static func waiting(_ check: (Bool, String) -> Void) async {
        let stage = Stage(running(), answering: true)
        defer { stage.close() }
        await stage.wait(0.8)
        let turning = stage.views(SpinRingView.self).count, started = stage.chat.answerStarted
        ask(short)
        await stage.wait(2)
        let said = said(in: stage.window.contentView).map(\.words)
        func clock(_ words: [String]) -> [String] { words.filter { $0.range(of: #"(^|, )(\d+ min )?\d+ s$"#, options: .regularExpression) != nil } }
        check(said.contains("Waiting for your answer") || said.contains("Wartet auf deine Antwort"), "with a question open, the line says that she waits")
        check(clock(said).isEmpty, "and no clock runs (\(clock(said)))")
        check(turning >= 2 && stage.views(SpinRingView.self).isEmpty, "no ring turns, neither around Stop nor in the list (\(turning) → \(stage.views(SpinRingView.self).count))")
        check(said.filter { $0 == T("Pippa has a question", table: "Island") }.count == 1, "the list has a sign for it that VoiceOver reads")
        Approvals.shared.answer("short", .confirmed(true))
        await stage.wait(0.5)
        let after = AnswerChecks.said(in: stage.window.contentView).map(\.words), moved = (stage.chat.answerStarted ?? .distantPast).timeIntervalSince(started ?? .distantFuture)
        check(!clock(after).isEmpty && stage.views(SpinRingView.self).count == turning, "after the answer she works again, with clock and rings")
        check((1.8...4).contains(moved), "the wait is not counted as work (\(moved) s)")

        // The same to the end: "Worked for …".
        let chat = stage.chat
        chat.piSender = { _, _, emit in
            emit(.toolStarted(id: "w1", name: "web_search", arguments: "{}", parent: nil))
            ask(short)
            try? await Task.sleep(for: .seconds(2.5))
            Approvals.shared.answer("short", .confirmed(true))
            emit(.textDelta("Found it."))
        }
        chat.showSample([], current: nil, answering: false)
        chat.draft = "And now?"; chat.send()
        try? await Task.sleep(for: .seconds(1))
        await ended(chat)
        let answer = chat.current?.messages.last
        check(answer?.text == "Found it." && (answer?.duration ?? 99) < 1.5 && (answer?.steps.first?.duration ?? 99) < 1.5, "nor in “Worked for …” (\(answer?.duration ?? -1) s, step \(answer?.steps.first?.duration ?? -1) s)")

        // Stop with the question still open.
        chat.piSender = { _, _, emit in
            emit(.toolStarted(id: "w2", name: "web_search", arguments: "{}", parent: nil))
            ask(short)
            try? await Task.sleep(for: .seconds(2.5))
            await MainActor.run { chat.stop() }
        }
        chat.showSample([], current: nil, answering: false)
        chat.draft = "And then?"; chat.send()
        try? await Task.sleep(for: .seconds(1))
        await ended(chat)
        let stopped = chat.current?.messages.last
        check(stopped?.stopped == true && (stopped?.duration ?? 99) < 1.5 && (stopped?.steps.first?.duration ?? 99) < 1.5 && Approvals.shared.questions.isEmpty, "nor when Stop closes the question (\(stopped?.duration ?? -1) s, step \(stopped?.steps.first?.duration ?? -1) s)")
        check(stopped?.answeredQuestions?.count == 1, "the closed question is noted once")
    }

    /// The person answers and the words come in: what stands above stays where it is.
    private static func goingOn(_ check: (Bool, String) -> Void) async {
        for (name, request, earlier) in [("a short question", short, 0), ("a long mail", mail, 0), ("a short question", short, 3), ("a long mail", mail, 3)] {
            AnswerFlow.showsEverywhere = true
            let stage = Stage(running(after: earlier), answering: true)
            defer { stage.close() }
            await stage.wait(1.4)
            ask(request)
            await stage.wait(1.2)
            func line() -> CGFloat? { stage.views(AnswerBodyView.self).last.map { stage.window.convertToScreen($0.convert($0.bounds, to: nil)).maxY.rounded() } }
            func question() -> CGFloat? { place("What does it cost?", in: stage)?.maxY.rounded() }
            let before = question()
            Approvals.shared.answer(request.id, .confirmed(true))
            await stage.wait(0.6)
            let after = question()
            stage.type("It costs 184 euros a month. ")
            await stage.wait(0.6)
            check(before != nil && before == after && question() == after, "after \(name), \(earlier) before, the conversation stays where it is (\(before ?? -1) → \(after ?? -1) → \(question() ?? -1))")
            check((line() ?? -1) > floor(stage), "and her words are in sight (\(line() ?? -1))")
        }
    }

    /// Scrolled up while a question waits: the way down says so.
    private static func below(_ check: (Bool, String) -> Void) async {
        let stage = Stage(running(after: 6), answering: true)
        defer { stage.close(); Approvals.shared.cancelAll() }
        await stage.wait(1.4)
        ask(short)
        await stage.wait(1.4)
        stage.scrollUp(600)
        await stage.wait(0.5)
        let said = said(in: stage.window.contentView).filter { $0.words == T("Pippa has a question", table: "Island") }
        check(said.count == 2, "a question below the window: the button to the end says so, like the list (\(said.count))")
    }

    /// The button to the end lies over nothing that can be clicked where an answer ends, and it moves nothing.
    private static func jumping(_ check: (Bool, String) -> Void) async {
        let text = String(repeating: "A sentence of the answer that is long enough to wrap. ", count: 40) + "\n\n| Year | Heating | Water |\n|---|---:|---:|\n"
            + (2018...2026).map { "| \($0) | \($0 - 1300),10 € | \($0 - 1700),40 € |" }.joined(separator: "\n")
        for width in [640, 1000, 1240, 1700] as [CGFloat] {
            let stage = Stage([asked("One", 90), answered(text), asked("Two", 60), answered(text)], answering: false, width: width)
            defer { stage.close() }
            // In turns, as the page itself counts while it settles: on a busy Mac that takes longer.
            for _ in 0..<16 { await stage.wait(0.1) }
            var hits: [String] = [], shown = 0, moved = 0
            for up in [60, 90, 120, 150, 40] as [CGFloat] {
                var top = stage.top
                // The stack guesses the height of rows out of sight and corrects itself when one comes into view. A step
                // that ran into that says nothing about the button and is taken again.
                for _ in 0..<4 {
                    let content = stage.scroll?.documentView?.frame.height
                    top = stage.top
                    stage.scrollUp(up)
                    _ = await stage.holds { said(in: stage.window.contentView).contains { $0.words == T("Jump to the latest", table: "App") } }
                    await stage.wait(0.4)
                    if stage.scroll?.documentView?.frame.height == content { break }
                }
                // The simulated wheel is off by a point or two.
                if abs(stage.top - (top - up)) > 5 { moved += 1 }
                let onPage = said(in: stage.window.contentView)
                guard let scroll = stage.scroll else { continue }
                let edge = stage.window.convertToScreen(scroll.convert(scroll.bounds, to: nil)).minY + scroll.contentInsets.bottom
                guard let jump = onPage.first(where: { $0.words == T("Jump to the latest", table: "App") })?.frame else { continue }
                shown += 1
                // Only what is above the bar at the bottom can be read and clicked.
                let over = jump.intersection(NSRect(x: jump.minX, y: edge, width: jump.width, height: 9999))
                hits += onPage.filter { $0.frame.intersection(over).height > 1 && $0.frame.intersection(over).width > 1 && $0.frame.height < 60 && $0.words != T("Jump to the latest", table: "App") }.map { "\($0.words) \(up)" }
            }
            check(shown == 5 && hits.isEmpty, "\(Int(width)) pt wide, the button to the end covers nothing (\(shown) places, over \(hits))")
            check(moved == 0, "and the text stays where the person scrolled (\(moved))")
        }
    }

    /// What single lines and cards say.
    private static func words(_ check: (Bool, String) -> Void) async {
        func said(_ view: some View, width: CGFloat = Layout.column) async -> [(words: String, frame: NSRect)] {
            let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: width, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: view)
            window.orderFrontRegardless()
            defer { window.orderOut(nil); window.contentView = nil }
            try? await Task.sleep(for: .milliseconds(400))
            window.contentView?.layoutSubtreeIfNeeded()
            return AnswerChecks.said(in: window.contentView)
        }
        let clock = await said(WorkView(message: running().last!, live: true, started: Date().addingTimeInterval(-85))).map(\.words)
        check(clock.contains { $0.hasSuffix("1 min 25 s") || $0.hasSuffix("1 min 26 s") }, "after a minute the clock counts minutes (\(clock.filter { $0.hasSuffix(" s") }))")

        func right(_ header: [String], _ rows: [[String]], growing: Bool = false) -> [Bool] { RenderedTable(header: header, rows: rows, island: false).isNumeric(growing: growing) }
        let costs = [["2023", "744 €"], ["2024", "780 €"], ["2025", "812 €"]]
        check([false, true].allSatisfy { right(["Year", "Heating"], costs, growing: $0) == [false, true] }, "a first column of years stands on the left, like any heading of a row, also while it grows")
        check(right(["Heating", "Year"], costs.map { $0.reversed() }) == [true, true] && right(["No.", "Name"], [["1998", "a"], ["12", "b"]]) == [true, false],
              "years elsewhere and other numbers stay on the right")

        let draft = Snapshots.sampleMailDraft()[0].messages.last!.cards
        let cards = await said(ResultCardsView(cards: draft, arrivingFrom: nil)).map(\.words)
        let badges = ["Not sent", "Nicht gesendet", "Paste in Mail", "In Mail einfügen"]
        check(cards.contains { $0.contains(T("Draft in Mail, not sent", table: "Views")) } && !cards.contains { words in badges.contains { words == $0 || words.hasSuffix(", " + $0) } },
              "a mail draft says once that it was not sent (\(cards.filter { words in badges.contains { words.hasSuffix($0) } }))")

        // The online AI needs a break: no failure, so nothing is red.
        func ground(_ view: some View, _ dark: Bool) -> [Int]? {
            let renderer = ImageRenderer(content: view.frame(width: Layout.column, alignment: .topLeading).background(Color(nsColor: Theme.chatTint)).environment(\.colorScheme, dark ? .dark : .light))
            guard let image = renderer.cgImage, let color = NSBitmapImageRep(cgImage: image).colorAt(x: 4, y: 22) else { return nil }
            return [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
        }
        var paused = ChatMessage(role: .assistant, text: "")
        paused.error = "Pause"; paused.resumeAfter = Date().addingTimeInterval(60)
        for dark in [false, true] {
            let box = ground(MessageView(chat: .shared, message: paused, live: false, isLast: true, answering: false, resumes: true, undoing: []), dark)
            let amber = ground(Color.clear.frame(height: 44).background(Theme.needTint), dark), red = ground(Color.clear.frame(height: 44).background(Theme.badTint), dark)
            check(box != nil && box == amber && amber != red, "a break of the online AI is amber\(dark ? " in the dark, too" : "") (\(box ?? []), amber \(amber ?? []), red \(red ?? []))")
        }
        await lists({ await said($0, width: $1) }, check)
    }

    /// Names where the person looks for them: the changes behind a receipt, the sites behind an answer, the browser's address.
    private static func lists(_ said: (AnyView, CGFloat) async -> [(words: String, frame: NSRect)], _ check: (Bool, String) -> Void) async {
        let run = RunSummary(run: UUID(), changes: 2, checked: 1, unclear: 1)
        PippaMCPService.sampleChanges[run.run] = RunChange.sorted([RunChange(name: "Dentist", standing: .done, place: .calendar), RunChange(name: "School play", standing: .unclear, place: .calendar)])
        defer { PippaMCPService.sampleChanges[run.run] = nil }
        let folded = await said(AnyView(RunReceiptRow(summary: run)), 600), open = await said(AnyView(RunReceiptRow(summary: run).environment(\.expandsWork, true)), 600)
        func top(_ words: String) -> CGFloat { open.filter { $0.words.hasPrefix(words) }.map(\.frame.maxY).max() ?? -1 }
        check(folded.contains { $0.words == RunReceiptRow.title(run) } && !folded.contains { $0.words == "Dentist" }, "a receipt starts as one line")
        check(top("School play") > top("Dentist") && top("Dentist") > 0 && open.filter { $0.words == T("Open Calendar", table: "App") }.count == 1
              && open.contains { $0.words == T("Unclear. Please look in %@.", table: "App", Integration.calendar.appName) },
              "opened, it names each change, the unclear one first, says where to look and leads there (\(open.map(\.words)))")

        if let card = WebSourcesCard(queries: ["rent"], pagesRead: ["https://www.example.org/advice/rent-2026.html"], searchResults: [], now: Date(), calendar: .current) {
            let tile = await said(AnyView(WebSourcesCardView(card: card).environment(\.expandsWork, true)), 600).map(\.words)
            check(WebSourcesCardView.lines(card.items[0]) == ("example.org", "advice › rent-2026") && !tile.contains("1"), "a source is titled with its site, the page below it, and no number (\(tile))")
        }
        check(BrowserPanelView.parts("example.org/a/b?c=1") == ("example.org", "/a/b?c=1") && BrowserPanelView.parts("http://example.org") == ("http://example.org", ""),
              "the browser's address keeps the site apart from the page: only the page gives way")
    }
}
