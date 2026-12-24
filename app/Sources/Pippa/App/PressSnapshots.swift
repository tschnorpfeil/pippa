import AppKit
import PiRPC
import PippaCore
import SwiftUI

/// `Pippa --snapshot-press <folder>`: the app pictures for the README and the website, with made-up conversations in
/// the app's language (`-AppleLanguages "(de)"` for German). Real views, sample data; nothing is read or saved.
@MainActor
enum PressSnapshots {
    private static let german = Bundle.main.preferredLocalizations.first?.hasPrefix("de") == true
        || Locale.preferredLanguages.first?.hasPrefix("de") == true
    private static func say(_ english: String, _ german: String) -> String { self.german ? german : english }

    static func run(into folder: URL) async -> Int32 {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        Theme.drawsGlass = Snapshots.live
        let settings = SettingsModel.shared.inferenceSettings
        defer { SettingsModel.shared.showForSnapshot(settings) }
        SettingsModel.shared.showForSnapshot(InferenceSettings())
        ProactivityCoordinator.shared.configureForSnapshot(enabled: false)
        SidePanelModel.shared.showForSnapshot(nil)
        let chat = ChatModel.shared, setup = SetupModel.shared, island = Island.shared, approvals = Approvals.shared
        setup.showForSnapshot(.ready(adoptedFrom: nil))

        chat.showSample([inbox] + earlier, current: "inbox", answering: false)
        for dark in [false, true] {
            await Snapshots.render(ChatView(chat: chat, setup: setup), size: NSSize(width: 1180, height: 940),
                                   dark: dark, to: folder.appendingPathComponent("window-\(dark ? "dark" : "light").png"))
        }

        approvals.present("snapshot")
        func status(_ questions: Int = 0) -> IslandStatus {
            IslandStatus.current(chat: chat, setup: setup, questions: questions, flash: nil, targeted: false)
        }
        chat.showSample([letter(done: false)], current: "letter", answering: true)
        island.showForSnapshot(status())
        await IslandSnapshots.render(notch: true, open: true, tool: false, status: island.status, to: folder.appendingPathComponent("island-working.png"))

        chat.showSample([letter(done: true)], current: "letter", answering: false)
        island.showForSnapshot(status(), fresh: chat.conversations.first?.messages.last?.id)
        await IslandSnapshots.render(notch: true, open: true, tool: false, status: island.status, to: folder.appendingPathComponent("island-answer.png"))

        let question = Task { await approvals.ask(send) }
        for _ in 0..<5 { await Task.yield() }
        island.showForSnapshot(status(approvals.questions.count))
        await IslandSnapshots.render(notch: true, open: true, tool: false, status: island.status, to: folder.appendingPathComponent("island-send.png"))
        approvals.cancelAll()
        _ = await question.value
        approvals.dismiss("snapshot")
        print(folder.path)
        return 0
    }

    private static var inbox: Conversation {
        func item(_ subject: String, _ sender: String, _ account: String, _ days: Int, _ preview: String) -> [String: String] {
            let date = Calendar.current.date(byAdding: .day, value: -days, to: Date()) ?? Date()
            let day = date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(Locale(identifier: german ? "de_DE" : "en_US")))
            return ["subject": subject, "sender": sender, "dateLabel": day, "preview": preview, "account": account,
                    "note": say("No reply for \(days) days", "Seit \(days) Tagen ohne Antwort")]
        }
        let items = [
            item(say("Heating service on Tuesday?", "Heizungswartung am Dienstag?"), "Clara Berger", say("Home", "Privat"), 6,
                 say("Would Tuesday at 10 work for you? The technician needs about an hour.", "Passt Ihnen Dienstag um 10 Uhr? Der Techniker braucht etwa eine Stunde.")),
            item(say("Photos from the summer party", "Fotos vom Sommerfest"), "Jonas Weber", say("Home", "Privat"), 4,
                 say("Can you send me the ones with the kids on the slide?", "Schickst du mir die mit den Kindern auf der Rutsche?")),
            item(say("Quote for the new shelves", "Angebot für die Regale"), say("Lind Carpentry", "Tischlerei Lind"), say("Work", "Arbeit"), 2,
                 say("The oak is in stock until Friday. Shall I put it aside?", "Die Eiche ist bis Freitag auf Lager. Soll ich sie zurücklegen?")),
        ]
        let json: [String: Any] = ["query": "", "unread": false, "unanswered": true, "total": 3, "items": items,
                                   "footer": say("Mail on this Mac · last 14 days", "Mail auf diesem Mac · letzte 14 Tage")]
        let card = (try? JSONSerialization.data(withJSONObject: json)).flatMap { try? JSONDecoder().decode(MailCard.self, from: $0) }
        var waiting = ChatMessage(role: .assistant, text: say(
            "Three people are waiting. **Clara Berger** has waited longest: she wants to know if Tuesday at 10 works.",
            "Drei warten noch. Am längsten **Clara Berger**: Sie will wissen, ob Dienstag um 10 Uhr passt."))
        waiting.cards = [card.map(ResultCard.mail)].compactMap { $0 }
        waiting.steps = [Snapshots.step("1", "mail_search")]
        waiting.duration = 14
        var done = ChatMessage(role: .assistant, text: say(
            "The reply to Clara Berger is a draft in Mail, and the appointment is in your calendar.",
            "Die Antwort an Clara Berger liegt als Entwurf in Mail, der Termin steht im Kalender."))
        let created = CreatedItem(integration: .calendar, identifier: "snapshot", modified: nil)
        done.receipts = [PippaMCPWriteReceipt(action: "calendarAdd", outcome: "done",
                                              name: say("Tue 10:00 – Heating service", "Di., 10:00 – Heizungswartung"), created: created)]
        done.run = RunSummary(run: UUID(), changes: 2, checked: 2, undoable: 2)
        done.duration = 11
        return Conversation(id: "inbox", title: say("Emails to answer", "Offene Mails"), updated: Date(), messages: [
            ChatMessage(role: .user, text: say("Which emails still need an answer from me?", "Welche Mails warten noch auf eine Antwort von mir?")), waiting,
            ChatMessage(role: .user, text: say("Tell her Tuesday works, and put it in my calendar.", "Sag ihr, Dienstag passt, und trag es ein.")), done,
        ])
    }

    /// Earlier conversations for the sidebar.
    private static var earlier: [Conversation] {
        [("a", say("Invoice for the bike helmet", "Rechnung vom Fahrradhelm"), 3.0), ("b", say("Lease as one PDF", "Mietvertrag als ein PDF"), 27),
         ("c", say("Tidy up Downloads", "Downloads aufräumen"), 29), ("d", say("What is on this week?", "Was steht diese Woche an?"), 96),
         ("e", say("Letter from the property manager", "Brief der Hausverwaltung"), 120)].map { id, title, hours in
            Conversation(id: id, title: title, updated: Date().addingTimeInterval(-3600 * hours), messages: [ChatMessage(role: .user, text: title)])
        }
    }

    private static func letter(done: Bool) -> Conversation {
        let file = say("Letter-Berger.pdf", "Brief-Berger.pdf")
        var answer = ChatMessage(role: .assistant, text: done ? say(
            "You owe **€186.40** for heating, due **January 29, 2027**. The letter says so on page 1:\n\n> Please transfer the balance of €186.40 by January 29, 2027.",
            "Du sollst **186,40 €** Heizkosten nachzahlen, bis zum **29. Januar 2027**. So steht es auf Seite 1:\n\n> Bitte überweisen Sie den Betrag von 186,40 € bis zum 29. Januar 2027.") : "")
        let now = Date()
        let search = StepLabel.text(tool: "search_files", arguments: #"{"query":"Berger"}"#)
        let read = StepLabel.text(tool: "read", arguments: "{\"path\":\"/Users/me/Downloads/\(file)\"}")
        answer.steps = [ChatStep(id: "1", label: search, done: true, started: now.addingTimeInterval(-9), ended: now.addingTimeInterval(-8)),
                        ChatStep(id: "2", label: read, done: done, started: now.addingTimeInterval(-7), ended: done ? now : nil)]
        return Conversation(id: "letter", title: say("Letter from the property manager", "Brief der Hausverwaltung"), updated: now, messages: [
            ChatMessage(role: .user, text: say("What does the letter from Berger want?", "Was will der Brief von Berger?")), answer,
        ])
    }

    /// The card `mail_send` shows, built by the server's own code.
    private static var send: PiUIRequest {
        let card = PippaMCPWriteTools.sendCard(MailOutgoing(
            sender: say("Alex Example <alex@example.org>", "Alex Beispiel <alex@example.org>"),
            subject: say("Re: Heating service on Tuesday?", "Re: Heizungswartung am Dienstag?"),
            body: say("Hello Ms. Berger,\n\nTuesday at 10 works. I’ll be home.\n\nBest regards\nAlex", "Hallo Frau Berger,\n\nDienstag um 10 Uhr passt. Ich bin zu Hause.\n\nViele Grüße\nAlex"),
            to: ["clara.berger@example.org"]))
        return PiUIRequest(id: "press-send", method: "confirm", title: card.title, message: card.message,
                           options: [card.declineLabel, card.confirmLabel].compactMap { $0 })
    }
}
