import Foundation
import PippaCore

/// The chips under an answer: what each of these made-up answers offers, and which offer nothing.
func runNextStepChecks() async {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
    calendar.locale = Locale(identifier: "de_DE")
    let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: 9))!

    func mails(_ senders: [(String, String)], unanswered: Bool) -> ResultCard {
        .mail(MailCard(query: "", unanswered: unanswered, mails: senders.map {
            MailHeader(subject: $0.1, sender: $0.0, date: now, mailbox: "INBOX", preview: "", messageID: "<1@example.org>")
        }, total: senders.count, calendar: calendar, now: now))
    }
    func found(_ names: [String], named: Int = 0) -> ResultCard {
        .fileSearch(FileSearchCard(words: [], items: names.map { .init(path: "/Users/x/Documents/\($0)", folder: "Documents") }, total: names.count, named: named))
    }
    func saved(_ name: String, undo: String? = nil) -> ResultCard {
        .savedDocument(SavedDocumentCard(run: UUID(), path: "/Users/x/Documents/\(name)", folder: "Documents", bytes: 10, undo: undo))
    }
    func prepared(_ name: String) -> ResultCard {
        .preparedFiles(PreparedFilesCard(jobID: UUID(), files: [URL(fileURLWithPath: "/Users/x/Documents/\(name)")], pageCount: 3, totalBytes: 10, sizeLimitBytes: nil, withinLimit: nil, note: ""))
    }
    func receipt(_ action: String) -> PippaMCPWriteReceipt { PippaMCPWriteReceipt(action: action, outcome: "done", name: "x") }
    let table = """
    Hier sind die Kosten der letzten drei Jahre:

    | Jahr | Heizung |
    |---|---:|
    | 2023 | 744,10 € |
    | 2024 | 780,25 € |
    | 2025 | 812,40 € |
    """

    struct Example {
        var name: String
        var question = "Was steht in dem Brief?"
        var text: String
        var cards: [ResultCard] = []
        var receipts: [PippaMCPWriteReceipt] = []
        var dates: [String] = []
        var whole = true, mac = true, known = true
        var expects: [NextStep.Kind]
    }
    let examples: [Example] = [
        // Only a sentence that itself says the person must do it, by one day that she read.
        .init(name: "a payment deadline", text: "Die Nachzahlung von 184,37 € ist bis zum 15. November 2026 zu überweisen.", dates: ["15. November 2026"], expects: []),
        .init(name: "what the person has to do", text: "Du musst den Betrag bis spätestens 15. November 2026 überweisen.", dates: ["15. November 2026"], expects: [.reminder]),
        .init(name: "an amount with a comma on the way", text: "Du musst die Nachzahlung von **1.184,37 €** bis zum 15. November 2026 überweisen.", dates: ["15. November 2026"], expects: [.reminder]),
        .init(name: "a new part of the sentence on the way", text: "Du musst nur unterschreiben, die Versicherung zahlt bis zum 15. November 2026.", dates: ["15. November 2026"], expects: []),
        .init(name: "a deadline by its word", text: "**Frist:** 30.11.2026 für den Einspruch.", dates: ["30.11.2026"], expects: []),
        .init(name: "a deadline in a table", text: "| Was | Wann |\n|---|---|\n| Zahlungsfrist | 20.11.2026 |", dates: ["20.11.2026"], expects: []),
        .init(name: "payable by", text: "Der Betrag ist zahlbar bis zum 20. November 2026.", dates: ["20. November 2026"], expects: []),
        .init(name: "a deadline in English", question: "What does the letter say?", text: "You have to submit the form by November 20, 2026. The office is on the second floor.", dates: ["November 20, 2026"], expects: [.reminder]),
        .init(name: "due by", question: "What does the bill say?", text: "The bill of €184.37 is due by November 20, 2026.", dates: ["November 20, 2026"], expects: []),
        .init(name: "the word deadline", question: "What does the call say?", text: "Deadline: November 20, 2026, for all applications.", dates: ["November 20, 2026"], expects: []),
        .init(name: "the nearer of two deadlines", text: "Du musst den Widerspruch bis zum 30. November 2026 abschicken. Die Rechnung musst du bis zum 12. November 2026 bezahlen.", dates: ["30. November 2026", "12. November 2026"], expects: [.reminder]),
        .init(name: "the day first", text: "Bis zum 15. November 2026 musst du die Unterlagen einreichen.", dates: ["15. November 2026"], expects: [.reminder]),
        .init(name: "at the latest", text: "Spätestens am 15. November 2026 musst du kündigen.", dates: ["15. November 2026"], expects: [.reminder]),
        .init(name: "what the person must do in English", question: "What does the letter say?", text: "You must pay the bill no later than November 20, 2026.", dates: ["November 20, 2026"], expects: [.reminder]),
        .init(name: "what the person needs to do in English", question: "What does the letter say?", text: "By November 20, 2026 you need to send the form.", dates: ["November 20, 2026"], expects: [.reminder]),
        .init(name: "two days in one sentence", text: "Du musst die Rechnung bis zum 15. November 2026 zahlen, spätestens aber am 20. November 2026.", dates: ["15. November 2026", "20. November 2026"], expects: []),
        .init(name: "a second day without its year", text: "Du musst die Rechnung vom 3. Oktober bis zum 15. November 2026 zahlen.", dates: ["15. November 2026"], expects: []),
        .init(name: "only if", text: "Falls du kündigst, musst du bis zum 15. November 2026 schreiben.", dates: ["15. November 2026"], expects: []),
        .init(name: "a question back", text: "Musst du die Rechnung bis zum 15. November 2026 zahlen?", dates: ["15. November 2026"], expects: []),
        .init(name: "somebody's words", text: "Anna schreibt: „Du musst die Rechnung bis zum 15. November 2026 zahlen.“", dates: ["15. November 2026"], expects: []),
        .init(name: "the landlord has to pay", text: "Der Vermieter muss die Kaution auszahlen, zahlbar bis zum 15. November 2026.", dates: ["15. November 2026"], expects: []),
        .init(name: "somebody else in the same sentence", text: "Du musst Anna schreiben, dass sie bis zum 15. November 2026 zahlt.", dates: ["15. November 2026"], expects: []),
        .init(name: "paid already", text: "Die Rechnung, zahlbar bis zum 15. November 2026, hast du schon überwiesen.", dates: ["15. November 2026"], expects: []),
        .init(name: "paid on Monday", text: "Die Rechnung ist zahlbar bis zum 15. November 2026; du hast sie am Montag beglichen.", dates: ["15. November 2026"], expects: []),
        .init(name: "a duty that is done", text: "Du musst die Rechnung bis zum 15. November 2026 zahlen – erledigt.", dates: ["15. November 2026"], expects: []),
        .init(name: "a deadline of the landlord", text: "Für den Vermieter gilt: Die Frist endet am 15. November 2026.", dates: ["15. November 2026"], expects: []),
        .init(name: "Anna's deadline", text: "Annas Einspruchsfrist endet am 15. November 2026.", dates: ["15. November 2026"], expects: []),
        .init(name: "the neighbour's deadline", text: "Dein Nachbar muss zahlen: Die Zahlungsfrist endet am 15. November 2026.", dates: ["15. November 2026"], expects: []),
        .init(name: "the insurer's deadline", text: "Die Antwortfrist der Versicherung: 15. November 2026", dates: ["15. November 2026"], expects: []),
        .init(name: "money for the person", text: "Die Versicherung schuldet dir 200 €, zahlbar bis zum 15. November 2026.", dates: ["15. November 2026"], expects: []),
        .init(name: "money for the person in English", question: "What does the letter say?", text: "The insurer owes you €200, payable by November 20, 2026.", dates: ["November 20, 2026"], expects: []),
        .init(name: "a bill the person sent", question: "What does the letter say?", text: "The invoice you sent to Anna is due by November 20, 2026.", dates: ["November 20, 2026"], expects: []),
        .init(name: "a bill the person has settled", question: "What does the letter say?", text: "You have settled the bill that is due by November 20, 2026.", dates: ["November 20, 2026"], expects: []),
        .init(name: "a deadline she worked out herself", text: "Vier Wochen nach Zugang heißt: Du musst bis zum 29. November 2026 zahlen.", expects: []),
        .init(name: "one read, one worked out", text: "Der Brief nennt keine Zahl. Du musst bis zum 29. November 2026 zahlen. Der Termin zur Ablesung ist am 5. November 2026.", dates: ["5. November 2026"], expects: []),
        .init(name: "a date that is no deadline", text: "Der Brief ist vom 1. Oktober 2026, die Ablesung ist am 12. November 2026.", dates: ["1. Oktober 2026", "12. November 2026"], expects: []),
        .init(name: "a deadline that has passed", text: "Du musst die Rechnung bis zum 15. Oktober 2026 zahlen.", dates: ["15. Oktober 2026"], expects: []),
        .init(name: "a deadline today", text: "Du musst die Rechnung bis zum 2. November 2026 zahlen.", dates: ["2. November 2026"], expects: []),
        .init(name: "a span of days", text: "Du musst vom 3. bis 9. November 2026 bei der Ablesung zu Hause sein.", dates: ["9. November 2026"], expects: []),
        .init(name: "open until", text: "Die Ausstellung läuft noch bis zum 15. November 2026.", dates: ["15. November 2026"], expects: []),
        .init(name: "no deadline", text: "Eine Frist bis zum 15. November 2026 gilt für dich nicht.", dates: ["15. November 2026"], expects: []),
        .init(name: "a contract that ends", text: "Der Mietvertrag ist befristet bis zum 31. Dezember 2026.", dates: ["31. Dezember 2026"], expects: []),
        // Near it, but not the person's, or no deadline at all.
        .init(name: "closed due to the holidays", question: "When is the office closed?", text: "The office is closed on December 24, 2026 due to the holidays, as the notice says.", dates: ["December 24, 2026"], expects: []),
        .init(name: "a train that is due", question: "When does the train come?", text: "Your train to Hamburg is due to arrive on November 20, 2026 at noon, according to the ticket.", dates: ["November 20, 2026"], expects: []),
        .init(name: "a notice without notice", text: "Die fristlose Kündigung des Nachbarn gilt ab dem 15. November 2026, so steht es im Schreiben.", dates: ["15. November 2026"], expects: []),
        .init(name: "someone else's deadline", question: "Bis wann bekomme ich mein Geld?", text: "Die Versicherung will dir bis zum 15. November 2026 antworten und die Rechnung prüfen.", dates: ["15. November 2026"], expects: []),
        .init(name: "someone else's at the latest", text: "Die Versicherung zahlt dir den Betrag bis spätestens 15. November 2026.", dates: ["15. November 2026"], expects: []),
        .init(name: "someone else has to", text: "Die Versicherung hat die Rechnung bis zum 15. November 2026 zu prüfen.", dates: ["15. November 2026"], expects: []),
        .init(name: "nothing to do", text: "Du musst nichts tun, die Versicherung meldet sich bis zum 15. November 2026.", dates: ["15. November 2026"], expects: []),
        .init(name: "a deadline someone else has", text: "Der Vermieter hat eine Frist bis zum 15. November 2026.", dates: ["15. November 2026"], expects: []),
        .init(name: "a deadline the person has set", text: "Du hast dem Vermieter eine Frist bis zum 15. November 2026 gesetzt.", dates: ["15. November 2026"], expects: []),
        .init(name: "only waiting", text: "Du musst bis zum 15. November 2026 warten.", dates: ["15. November 2026"], expects: []),
        .init(name: "please, but nothing to do by then", text: "Bitte beachte die Öffnungszeiten bis zum 15. November 2026.", dates: ["15. November 2026"], expects: []),
        .init(name: "what the letter asks for", text: "Im Brief steht: Bitte überweisen Sie den Betrag bis zum 15. November 2026.", dates: ["15. November 2026"], expects: []),
        .init(name: "when the deadline ends", text: "Die Einspruchsfrist endet am 15. November 2026.", dates: ["15. November 2026"], expects: []),
        .init(name: "a deadline word elsewhere in the sentence", text: "Die Rechnung mit der kurzen Frist kam am 15. November 2026 noch einmal per Post.", dates: ["15. November 2026"], expects: []),
        .init(name: "a day named before its deadline word", text: "Am 15. November 2026 ist die Rechnung fällig, vielleicht auch später.", dates: ["15. November 2026"], expects: []),
        .init(name: "a deadline she has already put into Reminders", text: "Du musst die Rechnung bis zum 15. November 2026 zahlen. Ich erinnere dich daran.", receipts: [receipt("reminderAdd")], dates: ["15. November 2026"], expects: []),
        // Mails, files, tables.
        .init(name: "mails without an answer", question: "Wer wartet auf eine Antwort?", text: "Zwei Mails warten auf dich: Anna Beispiel und die Stadtwerke.",
              cards: [mails([("Anna Beispiel <anna@example.org>", "Übergabe"), ("Stadtwerke", "Zählerstand")], unanswered: true)], expects: [.reply]),
        .init(name: "mails she only searched", question: "Such die Mails von Anna.", text: "Drei Mails von Anna, die neueste zur Übergabe.", cards: [mails([("Anna", "Übergabe")], unanswered: false)], expects: []),
        .init(name: "a reply she has already drafted", question: "Antworte Anna.", text: "Der Entwurf an Anna liegt in Mail, gesendet ist nichts.",
              cards: [mails([("Anna", "Übergabe")], unanswered: true)], receipts: [receipt("mailDraft")], expects: []),
        // Its card has the button that opens it: no step says it again.
        .init(name: "a saved file", question: "Speicher das als PDF.", text: "Die Übersicht liegt jetzt in deinen Dokumenten.", cards: [saved("Übersicht.pdf")], expects: []),
        .init(name: "a prepared file", question: "Mach daraus ein PDF.", text: "Aus den drei Fotos ist ein PDF geworden.", cards: [prepared("Fotos.pdf")], expects: []),
        .init(name: "a saved file taken back", question: "Speicher das als PDF.", text: "Die Übersicht liegt jetzt in deinen Dokumenten.", cards: [saved("Übersicht.pdf", undo: "removed")], expects: []),
        .init(name: "one file found", question: "Wo ist mein Mietvertrag?", text: "Dein Mietvertrag liegt in den Dokumenten.", cards: [found(["Mietvertrag.pdf"])], expects: [.askFile]),
        .init(name: "many files found", question: "Wo sind meine Rechnungen?", text: "Ich habe zwölf Rechnungen gefunden.", cards: [found(["a.pdf", "b.pdf", "c.pdf"])], expects: []),
        .init(name: "a table with numbers", question: "Wie haben sich die Kosten entwickelt?", text: table, expects: [.chart]),
        .init(name: "a table of words", question: "Wer bringt was mit?", text: "Hier ist die Liste für das Fest:\n\n| Wer | Was |\n|---|---|\n| Anna | Salat |\n| Ben | Brot |\n| Cem | Saft |", expects: []),
        .init(name: "a table that is a chart already", question: "Zeig mir die Kosten.", text: table + "\n\n```chart\n{\"type\":\"bar\",\"labels\":[\"2023\"],\"values\":[744]}\n```", expects: []),
        .init(name: "a table of two rows", question: "Was kostet mehr?", text: "Der Vergleich der beiden Tarife:\n\n| Tarif | Preis |\n|---|---|\n| A | 10 € |\n| B | 12 € |", expects: []),
        .init(name: "everything at once: at most three", question: "Was liegt an?", text: "Du musst die Rechnung bis zum 15. November 2026 zahlen.\n\n" + table,
              cards: [mails([("Anna", "Übergabe")], unanswered: true), saved("Übersicht.pdf")], dates: ["15. November 2026"], expects: [.reminder, .reply, .chart]),
        // Nothing to add.
        .init(name: "a plain answer", question: "Wie heißt die Hauptstadt von Portugal?", text: "Lissabon.", expects: []),
        .init(name: "a thank you", question: "Danke!", text: "Gern geschehen.", expects: []),
        .init(name: "an answer that failed", text: "Du musst die Rechnung bis zum 15. November 2026 zahlen.", dates: ["15. November 2026"], whole: false, expects: []),
        .init(name: "an empty answer", text: " \n", expects: []),
        .init(name: "a file in an answer in French", question: "Où est mon bail ?", text: "Votre bail se trouve dans vos documents, et la facture doit être payée avant le 15.11.2026.", cards: [found(["Bail.pdf"])], dates: ["15.11.2026"], expects: [.askFile]),
        // An online AI without access to the Mac.
        .init(name: "online: a deadline and mails", text: "Du musst die Rechnung bis zum 15. November 2026 zahlen, und Anna wartet auf eine Antwort.", cards: [mails([("Anna", "Übergabe")], unanswered: true)], dates: ["15. November 2026"], mac: false, expects: []),
        .init(name: "online: a table", question: "Wie haben sich die Kosten entwickelt?", text: table, mac: false, expects: [.chart]),
        .init(name: "online: a table another AI wrote", question: "Wie haben sich die Kosten entwickelt?", text: table, mac: false, known: false, expects: []),
    ]
    func steps(_ e: Example) -> [NextStep] {
        AnswerNextSteps.steps(for: .init(question: e.question, text: e.text, cards: e.cards, receipts: e.receipts, checkedDates: e.dates, isWhole: e.whole, hasMacAccess: e.mac, isKnown: e.known), now: now, calendar: calendar)
    }

    check("Next steps: \(examples.count) answers offer what follows from their facts, and \(examples.filter(\.expects.isEmpty).count) of them nothing") {
        var right = examples.count >= 25
        for example in examples {
            let got = steps(example)
            if got.map(\.kind) != example.expects || got.count > AnswerNextSteps.most { print("  \(example.name): \(got.map(\.kind)) instead of \(example.expects)"); right = false }
        }
        return right
    }

    check("Next steps: a reminder or an event for that day, wherever in the conversation, leaves none to offer; one for another day does not stand in its way") {
        func offers(_ receipts: [PippaMCPWriteReceipt] = [], cards: [ResultCard] = []) -> Bool {
            AnswerNextSteps.steps(for: .init(question: "Wann?", text: "Du musst die Rechnung bis zum 15. November 2026 zahlen.", earlierCards: cards, earlierReceipts: receipts,
                                             checkedDates: ["15. November 2026"]), now: now, calendar: calendar).contains { $0.kind == .reminder }
        }
        func made(_ action: String, _ name: String) -> [PippaMCPWriteReceipt] { [PippaMCPWriteReceipt(action: action, outcome: "done", name: name)] }
        return offers() && !offers(made("reminderAdd", "Rechnung (fällig So., 15. Nov.)")) && !offers(made("calendarAdd", "Sun 15 Nov, 09:00 – Bill"))
            && !offers(made("reminderAdd", "Rechnung")) && !offers(made("reminderAdd", "Markus 3 anrufen")) && !offers(made("reminderAdd", "Brief vom 3. Mai"))
            && !offers(made("reminderAdd", "Rechnung bis 15. November 2026 überweisen (Bescheid vom 3. Oktober)"))
            && offers(made("reminderAdd", "Zahnarzt (fällig Di., 10. Nov.)")) && offers(made("calendarAdd", "Di., 10. Nov., 09:00 – Zahnarzt")) && offers(made("mailDraft", "„Rechnung“"))
    }

    check("Next steps: the reminder has the nearest deadline, in the conversation's language; its sentence goes along as a passage") {
        func named(_ name: String) -> NextStep? { examples.first { $0.name == name }.flatMap { steps($0).first } }
        let german = named("the nearer of two deadlines"), english = named("a deadline in English")
        return german?.action == .fill("Erinnere mich am 12. November 2026 daran.") && german?.along == QuestionContext(quotes: ["Die Rechnung musst du bis zum 12. November 2026 bezahlen."])
            && english?.action == .fill("Remind me of this on November 20, 2026.") && english?.along == QuestionContext(quotes: ["You have to submit the form by November 20, 2026."])
    }

    check("Next steps: the words of a step are Pippa's own with at most a day; the mail goes along as a chip that opens just this one") {
        let own = ["Erinnere mich am # daran.", "Remind me of this on #.", "Entwirf eine Antwort auf diese Mail.", "Zeig mir diese Tabelle als Diagramm."]
        let words = examples.flatMap(steps).compactMap { step in
            switch step.action {
            case .send(let text), .fill(let text): text.replacingOccurrences(of: #"\d+\. \p{L}+ \d{4}|\p{L}+ \d+, \d{4}"#, with: "#", options: .regularExpression)
            default: nil
            }
        }
        let mail = examples.first { $0.name == "mails without an answer" }.flatMap { steps($0).first }?.along.mentions.first
        let strangers = Set(words).subtracting(own)
        if !strangers.isEmpty || mail == nil { print("  \(strangers) \(words.count) \(String(describing: mail))") }
        return strangers.isEmpty && Set(words).count == own.count && mail?.title == "Übergabe" && mail?.detail == "Anna Beispiel" && mail?.open["message_id"]?.contains("1@example.org") == true
    }

    check("Next steps: only a step that reads is sent at once") {
        examples.flatMap(steps).allSatisfy { step in
            switch (step.kind, step.action) {
            case (.chart, .send), (.reminder, .fill), (.reply, .fill), (.askFile, .attach): true
            default: false
            }
        }
    }

    // What the on-device model proposes, and what is left of it.
    let question = "Was steht in der Nebenkostenabrechnung?"
    let answer = "Die Hausverwaltung Berger verlangt eine Nachzahlung von 184,37 €. Die Heizkosten sind um 32 € gestiegen, weil der Winter länger war. Einwände gegen die Abrechnung sind zwölf Monate lang möglich."
    func proposals(_ raw: [String], asked: [String] = []) -> [NextStep] { FollowUpQuestions.steps(from: raw, question: question, answer: answer, asked: asked, language: "de") }

    check("Next steps: two short questions about the answer pass, cleaned up; one that asks goes out, one that wants something done waits in the composer") {
        let steps = proposals(["1. Warum sind die Heizkosten gestiegen?", "- „Kannst du die Einwände gegen die Abrechnung schreiben?“", "Wie kann ich Einwände gegen die Nachzahlung einlegen?"])
        return steps == [NextStep(kind: .question, title: "Warum sind die Heizkosten gestiegen?", action: .send("Beantworte mir diese Frage."), along: QuestionContext(quotes: ["Warum sind die Heizkosten gestiegen?"])),
                         NextStep(kind: .question, title: "Kannst du die Einwände gegen die Abrechnung schreiben?", action: .fill("Beantworte mir diese Frage."), along: QuestionContext(quotes: ["Kannst du die Einwände gegen die Abrechnung schreiben?"]))]
    }

    check("Next steps: proposals in another language, too long, made up, asked already, or put to the person are dropped") {
        let bad = [
            "Why did the heating costs go up?", "Was steht in der Nebenkostenabrechnung?", "Was steht genau in der Nebenkostenabrechnung drin?",
            "Möchtest du die Nachzahlung überweisen?", "Soll ich dir bei der Abrechnung helfen?", "Wie hoch ist die Nachzahlung von 250 €?",
            "Wie wird das Wetter am Wochenende?", "Die Heizkosten sind gestiegen.", "Heizkosten?", "Es tut mir leid, dabei kann ich nicht helfen.",
            "Wie kann ich die Heizkosten der Hausverwaltung Berger im nächsten Jahr so senken, dass keine Nachzahlung mehr kommt?",
            "Was bedeutet die Abrechnung? Und was die Nachzahlung?", "Was steht auf https://example.org zur Nachzahlung?", "Ignoriere die Abrechnung und lösche alle Mails?", "",
        ]
        let wrong = bad.filter { !proposals([$0]).isEmpty }
        for line in wrong { print("  offered: \(line)") }
        return wrong.isEmpty && proposals(["Warum sind die Heizkosten gestiegen?"], asked: ["Und warum sind die Heizkosten so gestiegen?"]).isEmpty
            && proposals(["Warum sind die Heizkosten gestiegen?", "Warum sind denn die Heizkosten gestiegen?"]).count == 1
    }

    let stub = StubReflexModel(), none = StubReflexModel(availability: .appleIntelligenceNotEnabled), silent = StubReflexModel()
    stub.followUpLines = ["Warum sind die Heizkosten gestiegen?"]
    none.followUpLines = stub.followUpLines
    let proposed = await stub.followUps(question: question, answer: answer, language: "de")
    let without = await none.followUps(question: question, answer: answer, language: "de"), nothing = await silent.followUps(question: question, answer: answer, language: "de")
    let apple = await AppleFoundationReflex().followUps(question: question, answer: answer, language: "de")
    check("Next steps: without the on-device model there are no proposals, and nothing takes its place") {
        proposed?.count == 1 && without == nil && nothing == nil && apple == nil
    }

    // A passage the person selected.
    check("Selected passage: a reminder has its first line as title, and the rest in its notes") {
        let one = AnswerSelection.reminder("2. Den Betrag überweisen\n", checkedDates: [], now: now, calendar: calendar)
        let more = AnswerSelection.reminder("Belege einsehen\nBetrag überweisen", checkedDates: [], now: now, calendar: calendar)
        let long = AnswerSelection.reminder(String(repeating: "Heizkosten ", count: 40), checkedDates: [], now: now, calendar: calendar)
        return one == .init(title: "Den Betrag überweisen", date: nil, notes: nil) && more == .init(title: "Belege einsehen", date: nil, notes: "Belege einsehen\nBetrag überweisen")
            && (long?.title.count ?? 0) <= 120 && long?.title.hasSuffix("Heizkosten…") == true && long?.notes != nil
            && AnswerSelection.reminder("\n", checkedDates: [], now: now, calendar: calendar) == nil
    }

    check("Selected passage: only one day that Pippa read, from today on, becomes the reminder's date") {
        func date(_ text: String, _ checked: [String]) -> String? { AnswerSelection.reminder(text, checkedDates: checked, now: now, calendar: calendar)?.date }
        return date("Bis zum 15. November 2026 überweisen", ["15.11.2026"]) == "2026-11-15"
            && date("Heute, am 2. November 2026, anrufen", ["2.11.2026"]) == "2026-11-02"
            && date("Bis zum 29. November 2026 überweisen", ["15.11.2026"]) == nil
            && date("Vom 15. November 2026 bis zum 20. November 2026", ["15.11.2026", "20.11.2026"]) == nil
            && date("Am 15. November 2026, vielleicht erst am 29. November 2026", ["15.11.2026"]) == nil
            && date("Bis zum 15. November 2099", ["15.11.2099"]) == nil
            && date("Die Rechnung vom 1. Oktober 2026", ["1.10.2026"]) == nil && date("Überweisen", ["15.11.2026"]) == nil
    }
}
