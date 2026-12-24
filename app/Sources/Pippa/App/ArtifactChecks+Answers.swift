import AppKit
import PiRPC
import PippaCore
import SwiftUI
import WebKit

/// What the person made of an answer: it is in everything that leaves it, it is not lost unasked, and only finished work
/// becomes a version. And how fast a table grows.
extension ArtifactChecks {
    private static func svg(_ title: String) -> String { "```svg\n<svg viewBox='0 0 9 9'><title>\(title)</title><rect width='9' height='9'/></svg>\n```" }

    static func answers(_ check: Check) async {
        Snapshots.reset()
        defer { Snapshots.reset() }
        let chat = ChatModel.shared
        let draft = "An: Anna <anna@example.org>\nBetreff: Hallo\n\nPasst 10:00?\nBis dann"
        let same = "```draft\n\(draft)\n```"
        let answer = ChatMessage(role: .assistant, text: "Zwei gleiche:\n\n\(same)\n\n\(same)\n\n- [ ] eins\n- [ ] zwei")
        func show(_ message: ChatMessage) {
            chat.showSample([Conversation(id: "work", title: "Work", updated: Date(), messages: [ChatMessage(role: .user, text: "Frage"), message])], current: "work", answering: false)
        }
        var now: ChatMessage { chat.current?.messages.last ?? answer }

        // MARK: One text for everything

        show(answer)
        chat.edit(DraftEdit(block: 2, source: draft, to: "Anna <anna@example.org>", subject: "Hallo", body: "Passt 11:30?\nBis dann"), in: answer.id)
        let corrected = answer.text.range(of: same, options: .backwards).map { answer.text.replacingCharacters(in: $0, with: same.replacingOccurrences(of: "10:00", with: "11:30")) }
        check(now.text == corrected, "a correction changes the answer's own text, and of two equal drafts the right one")
        check(now.drafts?.first?.source == draft && now.drafts?.count == 1, "the first wording is kept beside it")

        var sent: [(id: String, text: String, outgoing: PiSession.Outgoing)] = []
        chat.startForCheck = { sent.append(($0, $1, $2)) }
        defer { chat.startForCheck = nil }
        chat.tick(1, done: true, in: answer.id)
        chat.draft = "Und jetzt?"
        chat.send()
        if case .local(let prompt)? = sent.first?.outgoing {
            check(prompt.contains("zwei") && prompt.contains("11:30") && !prompt.contains("Bis dann") && prompt.count < 700, "the next question tells Pi what was ticked and what was corrected, in short")
        } else { check(false, "the next question goes to Pi") }

        // The failed question is asked again: Pi may never have heard of it.
        chat.retry()
        show(answer)
        chat.tick(1, done: true, in: answer.id)
        sent = []
        chat.draft = "Und jetzt?"
        chat.send()
        var failed = ChatMessage(role: .assistant, text: "")
        failed.error = "No answer"
        chat.showSample([Conversation(id: "work", title: "Work", updated: Date(), messages: (chat.current?.messages ?? []) + [ChatMessage(role: .user, text: "Und jetzt?"), failed])], current: "work", answering: false)
        chat.retry()
        let prompts = sent.compactMap { if case .local(let prompt) = $0.outgoing { prompt } else { nil } }
        check(prompts.count == 2 && prompts.allSatisfy { $0.contains("ticked \"zwei\"") }, "Try Again after a failed question tells Pi of the changes once more (\(prompts.map { $0.contains("ticked") }))")

        // Through a whole answer, with a stand-in for Pi: told until it has answered, and then never again.
        chat.startForCheck = nil
        let sender = chat.piSender
        defer { chat.piSender = sender }
        var heard: [String] = []
        func answered(_ ask: () -> Void, _ work: @escaping @MainActor (@escaping (PiRPCEvent) -> Void) throws -> Void) async -> String {
            chat.piSender = { question, _, event in
                if case .local(let prompt) = question.outgoing { heard.append(prompt) }
                try work(event)
            }
            ask()
            for _ in 0..<200 where chat.isAnswering { try? await Task.sleep(for: .milliseconds(20)) }
            return heard.last ?? ""
        }
        func question() { chat.draft = "Und jetzt?"; chat.send() }
        show(answer)
        chat.tick(0, done: true, in: answer.id)
        let lost = await answered(question) { _ in throw URLError(.networkConnectionLost) }
        let retried = await answered({ chat.retry() }) { event in
            event(.textDelta("Gut."))
            // Changed while Pi writes: that is news for the next question.
            chat.tick(1, done: true, in: answer.id)
        }
        let next = await answered(question) { $0(.textDelta("Gut.")) }, last = await answered(question) { $0(.textDelta("Gut.")) }
        check([lost, retried].allSatisfy { $0.contains("ticked \"eins\"") } && !next.contains("eins") && next.contains("ticked \"zwei\"") && !last.contains("ticked") && heard.count == 4,
              "Pi is told of a change until it has answered, and not again after that")
        chat.startForCheck = { sent.append(($0, $1, $2)) }

        // The result starts at a character of the text: a longer draft before it moves the place.
        var led = ChatMessage(role: .assistant, text: "\(same)\n\nDas Ergebnis.")
        led.lead = led.text.distance(from: led.text.startIndex, to: led.text.range(of: "Das Ergebnis")!.lowerBound)
        for body in ["Passt 10:00 Uhr oder doch lieber später am Abend, wenn alle Kisten und Möbel schon in der neuen Wohnung stehen?", "Ja"] {
            show(led)
            chat.edit(DraftEdit(block: 0, source: draft, to: "", subject: "Hallo", body: body), in: led.id)
            check(now.lead.map { String(now.text.dropFirst($0)) } == "Das Ergebnis.", "after a correction the result still starts where it did (\(body.count) letters)")
        }

        // MARK: Ask Again

        sent = []
        show(answer)
        chat.tick(0, done: true, in: answer.id)
        chat.retry()
        check(sent.isEmpty && chat.current?.messages.count == 2 && now.text.contains("- [x] eins"), "Ask Again asks first when the person changed something in the answer")
        check(chat.retryQuestion?.loses == [T("your ticks", table: "Artifacts")], "and says what goes")
        chat.confirmRetry()
        check(sent.count == 1 && sent.first?.text == "Frage" && chat.retryQuestion == nil, "with their yes it asks again")
        var handed = answer
        handed.receipts = [PippaMCPWriteReceipt(action: "reminderAdd", outcome: "done", name: "eins")]
        sent = []
        show(handed)
        chat.edit(DraftEdit(block: 1, source: draft, to: "", subject: "Hallo", body: "Kurz"), in: answer.id)
        chat.retry()
        check(sent.isEmpty && chat.retryQuestion?.loses.count == 2, "it also says that corrections and the Undo of reminders go \(chat.retryQuestion?.loses ?? [])")
        chat.retryQuestion = nil
        // What the answer changed on the Mac: the same as for an edit of its question.
        for undone in [false, true] {
            var changed = ChatMessage(role: .assistant, text: "Verschoben.")
            changed.run = RunSummary(run: UUID(), changes: 2, checked: 2, undoable: undone ? 0 : 2, undone: undone ? 2 : 0)
            sent = []
            show(changed)
            if let question = chat.current?.messages.first { chat.edit(question) }
            let edit = chat.editScope?.keepsChanges
            chat.cancelEdit()
            chat.retry()
            check(edit == !undone && sent.isEmpty == !undone && (chat.retryQuestion?.loses ?? []).count == (undone ? 0 : 1),
                  undone ? "nor when all of it is undone" : "Ask Again asks before Undo for changed files goes, like an edit (\(chat.retryQuestion?.loses ?? []))")
            chat.retryQuestion = nil
        }
        sent = []
        show(answer)
        chat.retry()
        check(sent.count == 1, "and not when they did not")

        // MARK: Versions

        let library = ArtifactLibrary.shared
        let first = ChatMessage(role: .assistant, text: svg("Plan")), third = ChatMessage(role: .assistant, text: svg("Plan"))
        var stopped = ChatMessage(role: .assistant, text: "```svg\n<svg viewBox='0 0 9 9'><title>Plan</title><rect wid")
        stopped.stopped = true
        func show(_ answers: [ChatMessage]) {
            chat.showSample([Conversation(id: "versions", title: "Versions", updated: Date(), messages: answers.flatMap { [ChatMessage(role: .user, text: "Frage"), $0] })], current: "versions", answering: false)
            library.refresh(chat.current, in: chat)
        }
        var plan: ArtifactLibrary.Entry? { library.entries["versions"]?.first { $0.title == "Plan" } }
        show([first, stopped])
        check(plan?.versions.map(\.message) == [first.id] && library.entries["versions"]?.count == 1, "half a drawing of a stopped answer is no version")
        // The same for a table: its last row may be half a row, and more were to come.
        let table = "**Preise**\n\n| Firma | Preis |\n|---|---|\n| A | 1 € |\n| B | 2"
        for way in ["stopped", "failed"] {
            var broken = ChatMessage(role: .assistant, text: table)
            if way == "stopped" { broken.stopped = true } else { broken.error = "No answer" }
            show([ChatMessage(role: .assistant, text: table + " € |"), broken])
            check(library.entries["versions"]?.map(\.versions.count) == [1], "nor is the table a \(way) answer broke off in")
        }
        show([first, third])
        if let plan { library.choose(plan.versions[0], in: plan) }
        let fourth = ChatMessage(role: .assistant, text: svg("Plan"))
        show([first, third, fourth])
        check(plan.map { library.shown($0).message } == fourth.id && plan?.versions.count == 3, "a newer version shows, also after an older one was chosen")

        // MARK: The table on screen

        // One of the two is not how this Mac writes numbers.
        for (text, sum) in [("Here are the offers of the companies for the move.\n\n| Company | Price |\n|---|---:|\n| Blitz | 1,200 € |\n| North | 980 € |\n| Miller | 12,000 € |", "14,180 €"),
                            ("Hier sind die Angebote der Firmen für den Umzug.\n\n| Firma | Preis |\n|---|---:|\n| Blitz | 1.200 € |\n| Nord | 980 € |\n| Müller | 12.000 € |", "14.180 €")] {
            var shown: RenderedTable?
            for block in MarkdownRender().blocks(for: text, style: .chat, live: false) { if case .table(let table) = block.content { shown = table } }
            check(shown?.live.summary(of: 1).sum == sum, "a table on screen is read the way its answer writes numbers (\(shown?.live.summary(of: 1).sum ?? "–"))")
        }
        // What stands under a column never makes the answer wider than it is.
        let state = TableState()
        state.column = 1
        for rows in [[["Transport", "1.234.567.890,00 €"], ["Kartons", "80,50 €"]], [["Transport", "1.240,00 €"], ["Kartons", "80,50 €"], ["Zu zahlen", "1.320,50 €"]], [["Transport", "1.240,00 €"], ["Kartons", "80,50 €"], ["Gesamtkosten", "1.320,50 €"]]] {
            let table = RenderedTable(header: ["Posten", "Betrag"], rows: rows, island: false)
            for width: CGFloat in [180, 240, 372] {
                let size = NSHostingController(rootView: TableSummary(table: table, state: state)).sizeThatFits(in: CGSize(width: width, height: 500))
                check(size.width <= width && size.height > 8, "the line under a table fits \(Int(width)) pt (\(Int(size.width)) × \(Int(size.height)))")
            }
        }
    }

    // MARK: Speed

    /// A drawing is measured only once it is loaded. The words around it make room for it then, and it covers none.
    static func room(_ check: Check) async {
        Snapshots.reset()
        let stage = SidePanelChecks.Stage()
        defer { stage.close(); Snapshots.reset() }
        for tall in [120, 400, 700] {
            let drawing = "```svg\n<svg viewBox='0 0 720 \(tall)'><rect width='720' height='\(tall)' fill='#dde'/></svg>\n```"
            let answer = ChatMessage(role: .assistant, text: "Davor:\n\n\(drawing)\n\nDanach.")
            ChatModel.shared.showSample([Conversation(id: "room", title: "Room", updated: Date(), messages: [ChatMessage(role: .user, text: "Frage"), answer])], current: "room", answering: false)
            var said = ""
            let isRight = await stage.holds {
                guard let page = stage.views(ArtifactWebView.Page.self).first, page.contentHeight > 0, let body = stage.views(AnswerBodyView.self).first else { return false }
                let texts = stage.views(AnswerTextView.self, in: body), drawing = page.convert(page.bounds, to: body)
                said = "words to \(texts.first?.frame.maxY ?? 0), drawing \(drawing.minY) to \(drawing.maxY), words from \(texts.last?.frame.minY ?? 0) in \(body.frame.height)"
                return texts.count == 2 && page.frame.height == min(page.contentHeight.rounded(.up), ArtifactWebView.tallest) && texts[0].frame.maxY <= drawing.minY
                    && drawing.maxY <= texts[1].frame.minY && texts[1].frame.maxY <= body.frame.height + 1
            }
            check(isRight, "a drawing \(tall) high covers no words (\(said))")
        }
    }

    private enum Place: String { case chat, island }

    /// What one more word costs at this size, in this thread's own time: styling, reading and measuring it, and with `drawn`
    /// also laying the answer out in a window.
    private static func cost(rows: Int, columns: Int, last: Int, drawn: Place?) -> (mean: Double, most: Double) {
        func now() -> Double { var t = timespec(); clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t); return Double(t.tv_sec) * 1000 + Double(t.tv_nsec) / 1e6 }
        func line(_ row: Int) -> String { "| Posten \(row) |" + (1..<columns).map { $0 % 3 == 2 ? " **Notiz** \(row) |" : " \(1_000 + row * $0 % 9_000),\(10 + row % 89) € |" }.joined() + "\n" }
        let head = "|" + (0..<columns).map { " Spalte \($0) |" }.joined() + "\n|" + String(repeating: "---|", count: columns) + "\n"
        let render = MarkdownRender(), start = head + (0..<(rows - last)).map(line).joined(), end = (rows - last..<rows).map(line).joined()
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 736, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        let answer = drawn == .chat ? AnswerContext(chat: .shared, message: ChatMessage(role: .assistant, text: ""), live: true, undoing: []) : nil
        func view(_ text: String) -> AnyView {
            AnyView(ScrollView { MarkdownText(text: text, style: drawn == .island ? .island : .chat, live: true).environment(\.answer, answer) }
                .frame(width: drawn == .island ? 380 : 736, height: 900).transaction { $0.animation = nil })
        }
        let host = NSHostingView(rootView: view(start))
        if drawn != nil { window.contentView = host; window.orderFront(nil) }
        defer { window.orderOut(nil); window.contentView = nil }
        var text = start, times: [Double] = []
        func step() {
            if drawn != nil { host.rootView = view(text); host.layoutSubtreeIfNeeded(); return }
            let blocks = render.blocks(for: text, style: .chat, live: true)
            if case .table(let table) = blocks.last?.content { _ = table.widths(in: 736, sortable: true, growing: true) }
        }
        step(); step()
        var place = end.startIndex
        // Some forty updates say enough about laying out; the last ones of a table are the dear ones.
        if drawn != nil { place = end.index(end.endIndex, offsetBy: -480, limitedBy: end.startIndex) ?? end.startIndex; text += end[..<place]; step() }
        while place < end.endIndex {
            let next = end.index(place, offsetBy: 12, limitedBy: end.endIndex) ?? end.endIndex
            text += end[place..<next]
            place = next
            let begun = now()
            step()
            times.append(now() - begun)
        }
        return (times.reduce(0, +) / Double(max(1, times.count)), times.max() ?? 0)
    }

    static func speed(_ check: Check) {
        // Opening a conversation with many large tables: which are versions of one another is worked out once, and each cell read once.
        let chat = ChatModel.shared, library = ArtifactLibrary.shared
        let list = { (index: Int) in "| Monat | Verbrauch | Kosten |\n|---|---:|---:|\n" + (0..<200).map { "| Monat \($0) in \(index) | \(180 + $0) kWh | \($0 + index),10 € |\n" }.joined() }
        chat.showSample([Conversation(id: "large", title: "Large", updated: Date(), messages: (0..<10).map { ChatMessage(role: .assistant, text: list($0)) })], current: "large", answering: false)
        defer { chat.showSample([], current: nil, answering: false) }
        func took(_ act: () -> Void) -> Double { let start = AnswerStreamBench.threadTime(); act(); return (AnswerStreamBench.threadTime() - start) * 1000 }
        let first = took { library.refresh(chat.current, in: chat) }, again = took { library.refresh(chat.current, in: chat) }
        check(library.entries["large"]?.count == 10 && first < 400 && again < first / 5, "ten tables of 200 rows are told apart once (\(Int(first)) ms, then \(Int(again)) ms; debug build)")

        for drawn in [nil, Place.chat, .island] {
            for (rows, columns, last) in [(40, 4, 10), (400, 4, 10), (2_000, 4, 10), (12, 60, 2), (30, 60, 3), (400, 60, 1)] {
                let cost = cost(rows: rows, columns: columns, last: last, drawn: drawn)
                check(cost.mean < 8 && cost.most < 16, "one more word in a table of \(rows) rows and \(columns) columns\(drawn.map { ", laid out (\($0))" } ?? ""): \(String(format: "%.1f", cost.mean)) ms, at most \(String(format: "%.1f", cost.most)) ms (debug build)")
            }
        }
    }

    /// A long table stands in the panel while the person types and Pippa writes the next answer: it is read once, and again
    /// only when its answer changed.
    static func reading(_ check: Check) async {
        Snapshots.reset()
        let chat = ChatModel.shared, library = ArtifactLibrary.shared
        let rows = (0..<5_000).map { "| Posten \($0) | \($0 % 900 + 1),50 € | \($0 % 40) kg |" }.joined(separator: "\n")
        let big = ChatMessage(role: .assistant, text: "Das sind die Posten der Rechnung vom Umzug.\n\n| Posten | Betrag | Gewicht |\n|---|---:|---:|\n\(rows)"), next = ChatMessage(role: .assistant, text: "Neu")
        chat.showSample([Conversation(id: "big", title: "Big", updated: Date(), messages: [ChatMessage(role: .user, text: "Frage"), big, ChatMessage(role: .user, text: "Neu"), next])],
                        current: "big", answering: true, writing: true)
        let stage = SidePanelChecks.Stage(), version = ArtifactLibrary.Version(message: big.id, block: 1)
        var read = 0
        defer { stage.close(); RenderedTable.readForCheck = nil; Snapshots.reset() }
        library.open(version, in: chat)
        library.table(version).column = 1
        _ = await stage.holds { stage.columns.panel > 0 }
        RenderedTable.readForCheck = { read += 1 }
        func time(_ change: (Int) -> Void) async -> (read: Int, each: Double) {
            read = 0
            let begun = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            for step in 0..<100 {
                change(step)
                try? await Task.sleep(for: .milliseconds(3))
                stage.window.contentView?.layoutSubtreeIfNeeded()
            }
            return (read, Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - begun) / 1e8)
        }
        let words = await time { step in chat.update(next.id, in: "big") { $0.text += " Wort\(step)" } }
        let keys = await time { _ in chat.draft += "a" }
        check(words.read == 0, "100 words of the next answer beside a table of 5,000 rows read no number again (\(words.read) times, \(String(format: "%.1f", words.each)) ms each)")
        check(keys.read == 0, "nor do 100 keystrokes (\(keys.read) times, \(String(format: "%.1f", keys.each)) ms each)")
        read = 0
        chat.draft = ""
        chat.update(big.id, in: "big") { $0.text += "\n| Noch einer | 1,50 € | 2 kg |" }
        _ = await stage.holds { read > 0 }
        check(read > 0 && read <= 8, "an answer that changed is read again, once for each place it stands in (\(read))")
    }
}
