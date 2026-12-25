import AppKit
import PiRPC
import PippaCore
import SwiftUI

/// Questions, answers, their steps, cards and receipts, and the questions Pippa asks in between.
extension SnapshotArea {
    static let answers = SnapshotArea("answers") {
        let chat = ChatModel.shared
        return [
            .chat("conversation") { chat.showSample(Snapshots.sampleConversations(), current: "c1", answering: false) },
            .chat("answering") { chat.showSample(Snapshots.sampleConversations(answering: true), current: "c1", answering: true) },
            // The question is out, the AI on this Mac still loads: nothing from Pi yet.
            .chat("starting") { chat.showSample(Snapshots.sampleConversations(answering: true, starting: true), current: "c1", answering: true, starting: true) },
            .chat("steps", expandsWork: true) { chat.showSample(Snapshots.sampleConversations(answering: true), current: "c1", answering: true) },
            // An online AI with Mac access went through the inbox with a script: one step for all its calls.
            .chat("steps-script", expandsWork: true) { chat.showSample(Snapshots.sampleScript() + Snapshots.sampleConversations(), current: "script", answering: false) },
            // Words of the answer coming in: her handwriting instead of the mark.
            .chat("writing") { chat.showSample(Snapshots.sampleConversations(answering: true, writing: true), current: "c1", answering: true, writing: true) },
            // Every kind of text an answer has, as one selectable text around its table and code.
            .chat("answer-text", height: 1180) { chat.showSample(Snapshots.sampleLongAnswer() + Snapshots.sampleConversations(), current: "long", answering: false) },
            .chat("answer-text-narrow", width: 640, height: 1180) { chat.showSample(Snapshots.sampleLongAnswer() + Snapshots.sampleConversations(), current: "long", answering: false) },
            // In the middle of a word in bold, with room for the next lines.
            .chat("answer-arriving") { chat.showSample(Snapshots.sampleLongAnswer(upTo: "zahlbar innerhalb von **vier Wo") + Snapshots.sampleConversations(), current: "long", answering: true, writing: true) },
            // A passage is selected: what can be done with it stands beside it.
            .chat("selection") { chat.showSample(Snapshots.sampleLongAnswer() + Snapshots.sampleConversations(), current: "long", answering: false); Snapshots.select("Den Betrag bis zum 15. November überweisen") },
            .chat("selection-narrow", width: 640) { chat.showSample(Snapshots.sampleLongAnswer() + Snapshots.sampleConversations(), current: "long", answering: false); Snapshots.select("Einwände gegen die Abrechnung müssen innerhalb von zwölf Monaten") },
            // An earlier question is edited: what sending replaces steps back, and the notice says so.
            .chat("edit") { Snapshots.edit() },
            .chat("edit-narrow", width: 640) { Snapshots.edit() },
            // An answer is read aloud: Stop stays in sight.
            .chat("read-aloud") { Snapshots.readAloud() },
            .chat("read-aloud-narrow", width: 640) { Snapshots.readAloud() },
            // What could come next: from the facts of the answer, on one line; in the smallest window fewer.
            .chat("next-steps") { chat.showSample(Snapshots.sampleNextSteps() + Snapshots.sampleConversations(), current: "next", answering: false) },
            .chat("next-steps-narrow", width: 640) { chat.showSample(Snapshots.sampleNextSteps() + Snapshots.sampleConversations(), current: "next", answering: false) },
            .chat("next-steps-wide", width: 1800, height: 900) { chat.showSample(Snapshots.sampleNextSteps() + Snapshots.sampleConversations(), current: "next", answering: false) },
            // She reads one thing after the other: the row says which, and what she has found so far.
            .chat("work-sources") { chat.showSample(Snapshots.sampleWork(done: false) + Snapshots.sampleConversations(), current: "work", answering: true) },
            .chat("work-steps", expandsWork: true) { chat.showSample(Snapshots.sampleWork(done: false) + Snapshots.sampleConversations(), current: "work", answering: true) },
            .chat("work-done", expandsWork: true) { chat.showSample(Snapshots.sampleWork(done: true) + Snapshots.sampleConversations(), current: "work", answering: false) },
            .chat("approval") {
                chat.showSample(Snapshots.sampleConversations(answering: true), current: "c1", answering: true)
                Snapshots.askSampleQuestion()
            },
            .chat("approval-narrow", width: 640) {
                chat.showSample(Snapshots.sampleConversations(answering: true), current: "c1", answering: true)
                Snapshots.askSampleQuestion()
            },
            // Scrolled up: the way back to the end lies beside the column, in a narrow window in a row above the field.
            .chat("to-end", width: 1400, modes: [.light]) { Snapshots.scrolledUp() },
            .chat("to-end-narrow", width: 640, modes: [.dark]) { Snapshots.scrolledUp() },
            // A shell command that changes files: the sentence says what it does, the command waits behind a click.
            .chat("approval-command") {
                chat.showSample(Snapshots.sampleConversations(answering: true), current: "c1", answering: true)
                Snapshots.askSampleCommand()
            },
            .chat("approval-command-narrow", width: 640) {
                chat.showSample(Snapshots.sampleConversations(answering: true), current: "c1", answering: true)
                Snapshots.askSampleCommand()
            },
            // A question where the panel would cover the conversation: it steps aside.
            .chat("question-panel", width: 640, panel: .browser) {
                chat.showSample(Snapshots.sampleConversations(answering: true), current: "c1", answering: true)
                Snapshots.askSampleQuestion()
            },
            .chat("question-panel-wide", panel: .browser) {
                chat.showSample(Snapshots.sampleConversations(answering: true), current: "c1", answering: true)
                Snapshots.askSampleQuestion()
            },
            // One-card select question with direct options + inline free-text, plus a persisted answered question above.
            .chat("ask-select") {
                chat.showSample(Snapshots.sampleAnsweredQuestion() + Snapshots.sampleConversations(), current: "ask", answering: true)
                Snapshots.askSampleSelect()
            },
            // A locked PDF: the secure card; the password never reaches the AI or the conversation.
            .chat("password") {
                chat.showSample(Snapshots.sampleConversations(answering: true), current: "c1", answering: true)
                Snapshots.askSamplePassword()
            },
            // mail_draft: expandable unsent Mail draft card (saved + needs-paste states).
            .chat("mail-draft-card", height: 920) { chat.showSample(Snapshots.sampleMailDraft() + Snapshots.sampleConversations(), current: "draft", answering: false) },
            // A draft that is only text in the answer.
            .chat("mail-draft-text") { chat.showSample(Snapshots.sampleDraftText(), current: "text", answering: false) },
            // mail_send: the card with the draft as Mail has it (a long text scrolls inside the card), then its receipt.
            .chat("mail-send-card", height: 900) {
                chat.showSample(Snapshots.sampleConversations(answering: true), current: "c1", answering: true)
                Snapshots.askSampleMailSend()
            },
            .chat("mail-send-receipt") { chat.showSample(Snapshots.sampleMailSend() + Snapshots.sampleConversations(), current: "send", answering: false) },
            .chat("error") { chat.showSample(Snapshots.sampleConversations(failed: true), current: "c1", answering: false) },
            // The online AI said "too many requests": Pi waits and tries again, the row counts down.
            .chat("rate-limit-wait") { chat.showSample(Snapshots.sampleConversations(answering: true, starting: true), current: "c1", answering: true, waiting: 42) },
            // Still at its limit after every try: Continue counts down its minute.
            .chat("rate-limit-continue") { chat.showSample(Snapshots.sampleConversations(limited: true), current: "c1", answering: false) },
            .chat("cards", height: 1480) { chat.showSample(Snapshots.sampleCards() + Snapshots.sampleConversations(), current: "cards", answering: false) },
            // The same cards beside the panel, in the smallest window that holds both.
            .chat("cards-narrow", width: 740, height: 1900, panel: .details) { chat.showSample(Snapshots.sampleCards() + Snapshots.sampleConversations(), current: "cards", answering: false) },
            .chat("cards-photos") { chat.showSample(Snapshots.samplePhotos() + Snapshots.sampleConversations(), current: "photos", answering: false) },
            // An answer from the web: the pill with the sites stacked, closed and open.
            .chat("web-sources") { chat.showSample(Snapshots.sampleWeb() + Snapshots.sampleConversations(), current: "web", answering: false) },
            .chat("web-sources-open-narrow", width: 640, expandsWork: true) { chat.showSample(Snapshots.sampleWeb() + Snapshots.sampleConversations(), current: "web", answering: false) },
            .chat("web-sources-open", expandsWork: true) { chat.showSample(Snapshots.sampleWeb() + Snapshots.sampleConversations(), current: "web", answering: false) },
            // One receipt per answer from the run journal: all checked with Undo, unclear after a crash, and after Undo.
            .chat("run-receipt", height: 900) { chat.showSample(Snapshots.sampleRuns() + Snapshots.sampleConversations(), current: "runs", answering: false) },
            // Each change behind them, what needs the person first.
            .chat("run-receipt-open", height: 1300, expandsWork: true, panel: .details) { chat.showSample(Snapshots.sampleRuns() + Snapshots.sampleConversations(), current: "runs", answering: false) },
            .chat("run-receipt-open-narrow", width: 640, height: 1300, expandsWork: true) { chat.showSample(Snapshots.sampleRuns() + Snapshots.sampleConversations(), current: "runs", answering: false) },
            // The sites beside "Looked up on 6 sites": stacked at rest, fanned out under the pointer.
            SnapshotScene("site-stack", size: NSSize(width: 220, height: 50), chrome: false, fits: true) {
                let hosts = ["wetter.com", "dwd.de", "kvb.koeln", "stadt-koeln.de"]
                HStack(spacing: Space.xl) { SiteStack(hosts: hosts, fanned: false); SiteStack(hosts: hosts, fanned: true) }.padding(Space.l)
            },
            SnapshotScene("starting-info", size: NSSize(width: 312, height: 160), chrome: false, fits: true) { StartingExplanation() },
        ]
    }
}

@MainActor
extension Snapshots {
    /// A deadline from the letter, two mails that wait and a table: three steps.
    static func sampleNextSteps() -> [Conversation] {
        let soon = Calendar.current.date(byAdding: .day, value: 18, to: Date()) ?? Date()
        let day = DateFormatter()
        day.locale = Locale(identifier: "de_DE"); day.dateFormat = "d. MMMM yyyy"
        var answer = ChatMessage(role: .assistant, text: """
        Du musst die Nachzahlung von **184,37 €** bis zum \(day.string(from: soon)) überweisen. So haben sich die Kosten entwickelt:

        | Jahr | Heizung | Wasser |
        |---|---:|---:|
        | 2023 | 744,10 € | 298,40 € |
        | 2024 | 780,25 € | 300,90 € |
        | 2025 | 812,40 € | 301,15 € |

        Zwei Mails dazu warten noch auf deine Antwort, die ältere von der Hausverwaltung.
        """)
        answer.checkedDates = [day.string(from: soon)]
        answer.cards = [.mail(MailCard(query: "", unanswered: true, mails: [
            MailHeader(subject: "Rückfrage zur Abrechnung", sender: "Hausverwaltung Berger", date: Date().addingTimeInterval(-4 * 86_400), mailbox: "INBOX", preview: "Bitte bestätigen Sie den Zählerstand.", messageID: "<1@example.org>"),
            MailHeader(subject: "Zählerstand Wasser", sender: "Stadtwerke Kundenservice", date: Date().addingTimeInterval(-86_400), mailbox: "INBOX", preview: "Wir haben Ihre Meldung erhalten.", messageID: "<2@example.org>"),
        ], total: 2, calendar: .current))]
        answer.sources = [ChatSource(kind: .file, name: "Nebenkostenabrechnung 2025.pdf", location: "/Nebenkostenabrechnung 2025.pdf")]
        answer.steps = [step("n1", "read_document", ["path": "/Nebenkostenabrechnung 2025.pdf"]), step("n2", "mail_search")]
        answer.duration = 14
        return [Conversation(id: "next", title: "Nebenkosten 2025", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Was muss ich wegen der Nebenkosten noch tun?"), answer,
        ])]
    }
}

extension Snapshots {
    /// Pi asks to search the web while the answer runs. The question goes to Pippa's own list (never the alert): a
    /// presenter is registered first, and no view's `reveal` may bring the real chat window up meanwhile.
    static func askSampleQuestion() {
        let approvals = Approvals.shared
        for _ in 0..<20 where approvals.hasPresenter { approvals.dismiss("chat") }
        approvals.present("snapshot")
        let request = PiUIRequest(id: "snapshot-web", method: "confirm", title: "Darf Pippa im Internet suchen?",
                                  message: "Pippa möchte bei DuckDuckGo suchen nach:\n\n„aktuelle Kosten MSCI World ETF Sparplan“", lasting: .conversation)
        Task {
            _ = await approvals.ask(request)
            approvals.dismiss("snapshot")
        }
    }
}

@MainActor
private extension Snapshots {
    static func sampleWork(done: Bool) -> [Conversation] {
        var answer = ChatMessage(role: .assistant, text: done ? "Alle drei Angebote enthalten den Transport; nur Umzug Meier nennt einen festen Preis." : "")
        answer.steps = [step("w1", "search_files", ["query": "Angebot Umzug"], seconds: 1), step("w2", "mail_search", ["query": "Umzug"], seconds: 3),
                        step("w3", "mail_read", seconds: 1), step("w4", "mail_read", seconds: 2), step("w5", "mail_read", seconds: 1),
                        step("w6", "read_document", ["path": "/Angebot Umzugsunternehmen Meier und Söhne, Köln-Ehrenfeld.pdf"], seconds: 4)]
        if !done { answer.steps[5].done = false; answer.steps[5].ended = nil }
        answer.sources = [ChatSource(kind: .mail, name: "Angebot Umzug Meier", location: ""), ChatSource(kind: .mail, name: "Ihr Umzug am 1. Dezember", location: ""),
                          ChatSource(kind: .mail, name: "Re: Angebot", location: ""), ChatSource(kind: .file, name: "Angebot Schmidt.pdf", location: "/Angebot Schmidt.pdf"),
                          ChatSource(kind: .web, name: "umzug.example", location: "https://umzug.example"), ChatSource(kind: .file, name: "Mietvertrag.pdf", location: "/Mietvertrag.pdf")]
        if done { answer.duration = 24 }
        return [Conversation(id: "work", title: "Umzug vergleichen", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Vergleich die Angebote für den Umzug."), answer,
        ])]
    }

    static func sampleLongAnswer(upTo end: String? = nil) -> [Conversation] {
        let text = """
        ## Was in der Abrechnung steht

        Die Hausverwaltung Berger nennt eine Nachzahlung von **184,37 €**, zahlbar innerhalb von **vier Wochen**. Mehr dazu steht auf der \
        [Seite der Verbraucherzentrale](https://www.verbraucherzentrale.example/nebenkosten) und in `Mietvertrag.pdf`.

        - **Heizung:** 812,40 €, etwas mehr als im Vorjahr, weil der Winter länger war und die Heizung im März noch voll lief
          - davon Grundkosten: 243,72 €
        - **Wasser:** 301,15 €, praktisch unverändert

        ### Was du tun kannst

        1. Die Belege bei der Hausverwaltung *einsehen*
        2. Den Betrag bis zum 15. November überweisen

        > Einwände gegen die Abrechnung müssen innerhalb von zwölf Monaten nach ihrem Zugang schriftlich bei der Hausverwaltung eingehen.

        | Jahr | Vorauszahlung | Ergebnis |
        |---|---:|---:|
        | 2024 | 1.920,00 € | 90,55 € |
        | 2025 | 2.040,00 € | 184,37 € |

        ```
        2224,37 - 2040,00 = 184,37
        ```

        ---
        Zum Schluss: Die Vorauszahlung könnte ab Januar um 15 € im Monat steigen.
        """
        var answer = ChatMessage(role: .assistant, text: end.flatMap { text.range(of: $0) }.map { String(text[..<$0.upperBound]) } ?? text)
        answer.steps = [step("a1", "read_document", ["path": "/Nebenkostenabrechnung 2025.pdf"], seconds: 3)]
        answer.sources = [ChatSource(kind: .file, name: "Nebenkostenabrechnung 2025.pdf", location: "/Nebenkostenabrechnung 2025.pdf", detail: "4 Seiten")]
        if end == nil { answer.duration = 12 }
        return [Conversation(id: "long", title: "Nebenkosten 2025", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Was steht in der Nebenkostenabrechnung, und was muss ich tun?"), answer,
        ])]
    }

    /// A voice without a sound.
    final class NoVoice: ReadingVoice {
        func read(_ parts: [String], language: String?, ended: @escaping @MainActor () -> Void) -> Bool { true }
        func stop() {}
    }

    static func readAloud() {
        let chat = ChatModel.shared
        chat.showSample(sampleLongAnswer() + sampleConversations(), current: "long", answering: false)
        ReadAloud.shared.voice = NoVoice()
        // The scene before leaves the screen first, and that ends its reading.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            if let answer = chat.current?.messages.last { chat.readAloud(answer) }
        }
    }

    /// The second of three questions is being edited; its answer had made a reminder.
    static func edit() {
        var reminder = ChatMessage(role: .assistant, text: "Erledigt: Ich erinnere dich am 10. November an die Überweisung.")
        reminder.receipts = [PippaMCPWriteReceipt(action: "reminderAdd", outcome: "done", name: "Nachzahlung überweisen (fällig Di, 10. Nov.)")]
        let question = ChatMessage(role: .user, text: "Erinnere mich daran, das zu überweisen.")
        ChatModel.shared.showSample([Conversation(id: "edit", title: "Nebenkosten 2025", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Wie hoch ist die Nachzahlung?"),
            ChatMessage(role: .assistant, text: "Die Nachzahlung beträgt **184,37 €**, zahlbar bis zum 15. November."),
            question, reminder,
            ChatMessage(role: .user, text: "Danke! Und wie war es im Vorjahr?"),
            ChatMessage(role: .assistant, text: "Im Vorjahr waren es 90,55 €, also etwa die Hälfte."),
        ])] + sampleConversations(), current: "edit", answering: false)
        ChatModel.shared.edit(question)
    }

    /// Selects `words` in the answer as soon as it is on screen.
    static func select(_ words: String) {
        func find(in view: NSView) -> [AnswerTextView] {
            if let text = view as? AnswerTextView { return text.string.contains(words) ? [text] : [] }
            return view.subviews.flatMap(find)
        }
        Task { @MainActor in
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(30))
                // The window of the scene before may still be there.
                guard let text = NSApp.windows.filter(\.isVisible).compactMap(\.contentView).flatMap(find).last else { continue }
                // The message field takes the keyboard when the window appears, and a selection goes with it.
                guard text.selectedRange().length == 0 else { continue }
                text.window?.makeFirstResponder(text)
                text.setSelectedRange((text.string as NSString).range(of: words))
            }
        }
    }

    /// A question waits below, and the page is further up.
    static func scrolledUp() {
        let chat = ChatModel.shared
        var all = sampleConversations(answering: true)
        let earlier = (1...6).flatMap { number in
            [ChatMessage(role: .user, text: "Frage \(number)"),
             ChatMessage(role: .assistant, text: (1...4).map { "Absatz \($0) der Antwort \(number). Der Bescheid nennt eine Frist und einen Betrag, beide stehen auf der zweiten Seite." }.joined(separator: "\n\n"))]
        }
        // An id of its own: a view of an earlier scene that still lives would take the place to go to.
        all[0] = Conversation(id: UUID().uuidString, title: all[0].title, updated: all[0].updated, messages: earlier + all[0].messages)
        chat.showSample(all, current: all[0].id, answering: true)
        askSampleQuestion()
        chat.passage = .init(conversation: all[0].id, message: earlier[7].id, position: 0.5)
    }

    static func askSampleCommand() {
        let approvals = Approvals.shared
        for _ in 0..<20 where approvals.hasPresenter { approvals.dismiss("chat") }
        approvals.present("snapshot")
        Task {
            _ = await approvals.ask(IslandSnapshots.commandQuestion)
            approvals.dismiss("snapshot")
        }
    }

    static func askSamplePassword() {
        let approvals = Approvals.shared
        for _ in 0..<20 where approvals.hasPresenter { approvals.dismiss("chat") }
        approvals.present("snapshot")
        Task {
            _ = await PippaMCPService.askPassword(.init(fileName: "Kontoauszug-November.pdf", isRetry: false))
            approvals.dismiss("snapshot")
        }
    }

    static func askSampleSelect() {
        let approvals = Approvals.shared
        for _ in 0..<20 where approvals.hasPresenter { approvals.dismiss("chat") }
        approvals.present("snapshot")
        let request = PiUIRequest(id: "snapshot-select", method: "select", title: "Welchen Kalender meinst du?",
                                  message: "", options: ["Privat", "Arbeit", "Familie", "Etwas anderes …"])
        Task {
            _ = await approvals.ask(request)
            approvals.dismiss("snapshot")
        }
    }

    static func sampleAnsweredQuestion() -> [Conversation] {
        var reply = ChatMessage(role: .assistant, text: "")
        reply.answeredQuestions = [
            AnsweredQuestion(id: "snapshot-answered", kind: .confirm, title: "Darf Pippa im Internet suchen?",
                             detail: "„aktuelle Kosten MSCI World ETF Sparplan“",
                             answer: "Erlauben", outcome: .allowed, answeredAt: Date()),
        ]
        return [Conversation(id: "ask", title: "Termin eintragen", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Trag bitte am Freitag um 15 Uhr Zahnarzt ein."), reply,
        ])]
    }

    /// The card `mail_send` shows before it sends, built by the server's own code from a made-up draft.
    static func askSampleMailSend() {
        let approvals = Approvals.shared
        for _ in 0..<20 where approvals.hasPresenter { approvals.dismiss("chat") }
        approvals.present("snapshot")
        let body = "Hallo Anna,\n\npasst dir Freitag um 10 Uhr für die Übergabe der Wohnung? Ich bringe beide Schlüssel und das Protokoll mit.\n\n"
            + (1...6).map { "Punkt \($0): Zählerstände ablesen, Fotos der Räume machen und die Nebenkostenabrechnung durchgehen." }.joined(separator: "\n")
            + "\n\nViele Grüße\nTobias"
        let mail = MailOutgoing(sender: "Beispiel <ich@example.org>", subject: "Wohnungsübergabe am Freitag", body: body,
                                to: ["anna@example.org"], cc: ["hausverwaltung@example.org"], attachments: ["Protokoll.pdf"])
        let card = PippaMCPWriteTools.sendCard(mail)
        let request = PiUIRequest(id: "snapshot-send", method: "confirm", title: card.title, message: card.message,
                                  options: [card.declineLabel, card.confirmLabel].compactMap { $0 })
        Task {
            _ = await approvals.ask(request)
            approvals.dismiss("snapshot")
        }
    }

    /// The receipt after `mail_send`: sent and found in Sent, no Undo; the draft before it.
    static func sampleMailSend() -> [Conversation] {
        var sent = ChatMessage(role: .assistant, text: "Die Mail an Anna ist raus, und sie liegt in „Gesendet“.")
        sent.receipts = [PippaMCPWriteReceipt(action: "mailSend", outcome: "done", name: "anna@example.org · “Wohnungsübergabe am Freitag”", reason: "verified")]
        sent.run = RunSummary(run: UUID(), changes: 1, checked: 1)
        sent.duration = 6
        return [Conversation(id: "send", title: "Mail an Anna", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Schick Anna den Entwurf von eben."), sent,
        ])]
    }

    /// One answer with a table and every kind of result card that comes from this Mac's apps.
    static func sampleCards() -> [Conversation] {
        let monday = Date(timeIntervalSinceReferenceDate: 815_904_000)
        func decode<T: Decodable>(_ json: String) -> T? { try? JSONDecoder().decode(T.self, from: Data(json.utf8)) }
        let calendar: CalendarCard? = decode("""
        {"title": "Diese Woche", "rangeLabel": "Mo., 3. – So., 9. Nov.", "showsCalendar": true,
         "footer": "Kalender auf diesem Mac · gelesen um 09:41",
         "days": [
          {"label": "Montag, 3. Nov.", "entries": [
            {"time": "08:30 – 09:15", "title": "Zahnarzt Dr. Weber", "calendar": "Privat", "color": "#E5484D", "inactive": false,
             "location": "Lindenstraße 12", "eventID": "e1", "start": \(monday.timeIntervalSinceReferenceDate)},
            {"time": "14:00 – 15:00", "title": "Abstimmung Umzug", "calendar": "Familie", "color": "#30A46C", "inactive": false,
             "note": "vorläufig", "eventID": "e2", "start": \(monday.timeIntervalSinceReferenceDate)}]},
          {"label": "Mittwoch, 5. Nov.", "entries": [
            {"time": "19:30 – 21:00", "title": "Elternabend 3b", "calendar": "Familie", "color": "#30A46C", "inactive": false,
             "location": "Grundschule am Park", "eventID": "e3", "start": \(monday.timeIntervalSinceReferenceDate)},
            {"time": "ganztägig", "title": "Werkstatt: Winterreifen", "calendar": "Privat", "color": "#E5484D", "inactive": true,
             "note": "abgesagt", "eventID": "e4", "start": \(monday.timeIntervalSinceReferenceDate)}]}]}
        """)
        let mail: MailCard? = decode("""
        {"query": "Nebenkosten", "unread": false, "total": 7, "footer": "Mail auf diesem Mac · 3 von 7",
         "notice": "Nicht gelesen: Reisen (Zeitüberschreitung)",
         "items": [
          {"subject": "Nebenkostenabrechnung 2025", "sender": "Hausverwaltung Berger", "account": "Privat", "dateLabel": "Fr., 31. Okt.",
           "preview": "Sehr geehrte Frau Schneider, anbei erhalten Sie die Abrechnung der Betriebskosten für das Jahr 2025 mit einer Nachzahlung von 184,37 €."},
          {"subject": "Re: Zählerstand Wasser", "sender": "Stadtwerke Kundenservice", "account": "Arbeit", "dateLabel": "Di., 21. Okt.",
           "preview": "Vielen Dank für Ihre Meldung. Der Zählerstand wurde übernommen."},
          {"subject": "Termin Ablesung Heizung", "sender": "Techem", "account": "Privat", "dateLabel": "09:12", "preview": ""}]}
        """)
        let reminders: ReminderCard? = decode("""
        {"title": "Erinnerungen · offen", "total": 3, "showsList": true, "footer": "Erinnerungen auf diesem Mac",
         "items": [
          {"title": "Nachzahlung überweisen", "list": "Haushalt", "dueLabel": "Gestern", "overdue": true},
          {"title": "Sparplan prüfen", "list": "Finanzen", "dueLabel": "Fr., 7. Nov.", "overdue": false},
          {"title": "Einspruch Finanzamt vorbereiten", "list": "Finanzen", "overdue": false}]}
        """)
        let prepared = PreparedFilesCard(jobID: UUID(), files: [fixture("Rechnung-Oktober.pdf")], pageCount: 12,
                                         totalBytes: 3_250_000, sizeLimitBytes: nil, withinLimit: nil, note: "")
        var answer = ChatMessage(role: .assistant, text: """
        Hier ist der Überblick über die Nebenkosten der letzten drei Jahre:

        | Jahr | Vorauszahlung | Abrechnung | Ergebnis |
        |---|---|---|---|
        | 2023 | 1.920,00 € | 1.874,12 € | −45,88 € |
        | 2024 | 1.920,00 € | 2.010,55 € | 90,55 € |
        | 2025 | 2.040,00 € | 2.224,37 € | 184,37 € |

        Dazu deine Termine, die passenden Mails und was noch offen ist.
        """)
        answer.cards = [calendar.map(ResultCard.calendar), mail.map(ResultCard.mail), reminders.map(ResultCard.reminders),
                        .preparedFiles(prepared)].compactMap { $0 }
        answer.steps = [step("c1", "calendar_read"), step("c2", "mail_search"), step("c3", "reminders_read"), step("c4", "prepare_files")]
        answer.duration = 24
        answer.sources = [ChatSource(kind: .mail, name: "Nebenkostenabrechnung 2025", location: "", detail: "Hausverwaltung Berger")]
        return [Conversation(id: "cards", title: "Nebenkosten und Termine", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Wie haben sich die Nebenkosten entwickelt, und was steht diese Woche an?"), answer,
        ])]
    }

    /// Photos a search found, without Photos' permission: each tile shows its date.
    static func samplePhotos() -> [Conversation] {
        let items = (1...7).map { #"{"id":"p\#($0)","dateLabel":"\#($0). Aug. 2026","label":"IMG_30\#($0)"}"# }.joined(separator: ",")
        let json = #"{"query":"Strand","items":[\#(items)],"total":7,"previews":false,"footer":"Fotos auf diesem Mac"}"#
        var answer = ChatMessage(role: .assistant, text: "Sieben Bilder vom Strand, alle aus dem August.")
        answer.cards = [try? JSONDecoder().decode(PhotoCard.self, from: Data(json.utf8))].compactMap { $0.map(ResultCard.photos) }
        return [Conversation(id: "photos", title: "Bilder vom Strand", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Zeig mir die Bilder vom Strand."), answer,
        ])]
    }

    /// A thesis read part by part (runtime/pippa-tools/digest.ts): the answer rests on Pippa's notes.
    static func sampleRuns() -> [Conversation] {
        let sample = CreatedItem(integration: .calendar, identifier: "snapshot", modified: nil)
        var tidy = ChatMessage(role: .assistant, text: "Erledigt: zwei Termine eingetragen und die Rechnung ins Archiv verschoben.")
        tidy.receipts = [PippaMCPWriteReceipt(action: "calendarAdd", outcome: "done", name: "Mo., 24. Nov., 09:00 – Zahnarzt", created: sample),
                         PippaMCPWriteReceipt(action: "calendarAdd", outcome: "done", name: "Di., 25. Nov., 18:00 – Elternabend", created: sample)]
        tidy.run = RunSummary(run: UUID(), changes: 3, checked: 3, undoable: 3)
        tidy.duration = 9
        var cut = ChatMessage(role: .assistant, text: "")
        cut.run = RunSummary(run: UUID(), changes: 2, checked: 1, unclear: 1)
        var undone = ChatMessage(role: .assistant, text: "Drei Erinnerungen für die Steuer sind angelegt.")
        undone.run = RunSummary(run: UUID(), changes: 3, checked: 3, undone: 2, left: 1)
        undone.duration = 5
        var sorted = ChatMessage(role: .assistant, text: "17 Rechnungen liegen jetzt im Ordner „Rechnungen“. Bei einer hat Mail nicht rechtzeitig geantwortet; sieh bitte in Mail nach.")
        sorted.run = RunSummary(run: UUID(), changes: 18, checked: 17, unclear: 1, undoable: 17, mailMoves: 18)
        sorted.duration = 31
        func made(_ summary: RunSummary?, _ changes: [RunChange]) { summary.map { PippaMCPService.sampleChanges[$0.run] = changes } }
        let dentist = "Mo., 24. Nov., 09:00 – Zahnarzt", parents = "Di., 25. Nov., 18:00 – Elternabend"
        made(tidy.run, [RunChange(name: dentist, standing: .done, place: .calendar), RunChange(name: parents, standing: .done, place: .calendar),
                        RunChange(name: "Rechnung Stadtwerke 2026.pdf", standing: .done, place: .file(path: "/Archiv/Rechnung Stadtwerke 2026.pdf"))])
        made(cut.run, [RunChange(name: "Mi., 3. Dez., 17:30 – Zahnarzt", standing: .unclear, place: .calendar), RunChange(name: "Fr., 5. Dez., 16:00 – Nikolausfeier", standing: .done, place: .calendar)])
        made(undone.run, [RunChange(name: "Steuerbescheid heraussuchen", standing: .left, place: .reminders), RunChange(name: "Belege sortieren", standing: .undone, place: .reminders),
                          RunChange(name: "Steuerberatung anrufen", standing: .undone, place: .reminders)])
        made(sorted.run, [RunChange(name: "Posteingang → Rechnungen", standing: .unclear, place: .mail(message: "snapshot@example.org")),
                          RunChange(name: "Posteingang → Rechnungen", standing: .done, place: .mail(message: nil), mails: 17)])
        return [Conversation(id: "runs", title: "Woche vorbereiten", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Trag die Termine aus dem Brief ein und leg die Rechnung ins Archiv."), tidy,
            ChatMessage(role: .user, text: "Und die Termine für Dezember?"), cut,
            ChatMessage(role: .user, text: "Erinnere mich an die Steuerunterlagen."), undone,
            ChatMessage(role: .user, text: "Sortier die Rechnungen aus dem Posteingang in „Rechnungen“."), sorted,
        ])]
    }

    static func sampleScript() -> [Conversation] {
        var answer = ChatMessage(role: .assistant, text: """
        In deinem Posteingang sind **240 Mails**. **31** davon sind Rechnungen, **4** warten auf deine Antwort.

        Ich habe dir eine Erinnerung gesetzt, die vier Antworten morgen zu schreiben.
        """)
        answer.steps = [step("s1", "mail_search", ["query": "Posteingang"], seconds: 2),
                        step("s2", "codemode", ["code": "…"], seconds: 9)]
        let sample = CreatedItem(integration: .reminders, identifier: "snapshot-script", modified: nil)
        answer.receipts = [PippaMCPWriteReceipt(action: "reminderAdd", outcome: "done", name: "Vier Mails beantworten · Fr., 20. Nov.", created: sample)]
        answer.duration = 14
        return [Conversation(id: "script", title: "Was liegt im Posteingang?", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Was liegt in meinem Posteingang, und was muss ich beantworten?"), answer,
        ])]
    }
}
