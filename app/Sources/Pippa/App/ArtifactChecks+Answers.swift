import AppKit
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

        // MARK: Ask Again

        sent = []
        show(answer)
        chat.tick(0, done: true, in: answer.id)
        chat.retry()
        check(sent.isEmpty && chat.current?.messages.count == 2 && now.text.contains("- [x] eins"), "Ask Again asks first when the person changed something in the answer")
        check(chat.retryQuestion?.loses == [T("your ticks", table: "Artifacts")], "and says what goes")
        chat.confirmRetry()
        check(sent.count == 1 && sent.first?.text == "Frage" && chat.retryQuestion == nil && chat.current?.messages.contains { $0.id == answer.id } == false, "with their yes it asks again")
        var handed = answer
        handed.receipts = [PippaMCPWriteReceipt(action: "reminderAdd", outcome: "done", name: "eins")]
        sent = []
        show(handed)
        chat.edit(DraftEdit(block: 1, source: draft, to: "", subject: "Hallo", body: "Kurz"), in: answer.id)
        chat.retry()
        check(sent.isEmpty && chat.retryQuestion?.loses.count == 2, "it also says that corrections and the Undo of reminders go \(chat.retryQuestion?.loses ?? [])")
        chat.retryQuestion = nil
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
        show([first, third])
        if let plan { library.choose(plan.versions[0], in: plan) }
        let fourth = ChatMessage(role: .assistant, text: svg("Plan"))
        show([first, third, fourth])
        check(plan.map { library.shown($0).message } == fourth.id && plan?.versions.count == 3, "a newer version shows, also after an older one was chosen")
    }

    // MARK: Speed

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
            let blocks = render.blocks(for: text, highlights: [], style: .chat, live: true)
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
        for drawn in [nil, Place.chat, .island] {
            for (rows, columns, last) in [(40, 4, 10), (400, 4, 10), (2_000, 4, 10), (12, 60, 2), (30, 60, 3), (400, 60, 1)] {
                let cost = cost(rows: rows, columns: columns, last: last, drawn: drawn)
                check(cost.mean < 8 && cost.most < 16, "one more word in a table of \(rows) rows and \(columns) columns\(drawn.map { ", laid out (\($0))" } ?? ""): \(String(format: "%.1f", cost.mean)) ms, at most \(String(format: "%.1f", cost.most)) ms (debug build)")
            }
        }
    }
}
