import Foundation

/// One thing that could follow an answer, offered as a chip under it (and by Pippa Island).
public struct NextStep: Equatable, Sendable, Identifiable {
    public enum Kind: String, Sendable { case reminder, reply, openFile, askFile, chart, question }

    /// What a click does. Only a step that reads is sent at once; one that changes something goes into the composer,
    /// where the person reads it before they send it.
    public enum Action: Equatable, Sendable {
        case send(String)
        case fill(String)
        case open(String)
        case attach(String)
    }

    public var kind: Kind
    public var title: String
    public var action: Action
    public var id: String { "\(kind.rawValue) \(title)" }

    public init(kind: Kind, title: String, action: Action) {
        self.kind = kind; self.title = title; self.action = action
    }

    /// An SF Symbol.
    public var symbol: String {
        switch kind {
        case .reminder: "bell"
        case .reply: "arrowshape.turn.up.left"
        case .openFile: "arrow.up.forward.square"
        case .askFile: "doc.text.magnifyingglass"
        case .chart: "chart.bar"
        case .question: "text.bubble"
        }
    }
}

/// What the answer itself makes a sensible next step: a deadline she read, a mail that waits, a file, a table. All of
/// it comes from cards, receipts and checked dates, never from what the model says could be done.
public enum AnswerNextSteps {
    public static let most = 3

    public struct Answer: Sendable {
        public var question: String
        public var text: String
        public var cards: [ResultCard]
        public var receipts: [PippaMCPWriteReceipt]
        /// Dates in the text that something Pippa read shows (`DateEvidence`). One she worked out herself is not here,
        /// so it never becomes a reminder.
        public var checkedDates: [String]
        /// The answer failed or was stopped: nothing follows from half of it.
        public var isWhole: Bool
        /// The AI reaches this Mac's apps. An online AI without that gets only steps it can do.
        public var hasMacAccess: Bool

        public init(question: String, text: String, cards: [ResultCard] = [], receipts: [PippaMCPWriteReceipt] = [],
                    checkedDates: [String] = [], isWhole: Bool = true, hasMacAccess: Bool = true) {
            self.question = question; self.text = text; self.cards = cards; self.receipts = receipts
            self.checkedDates = checkedDates; self.isWhole = isWhole; self.hasMacAccess = hasMacAccess
        }
    }

    public static func steps(for answer: Answer, now: Date = Date(), calendar: Calendar = .current) -> [NextStep] {
        guard answer.isWhole, !answer.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        // What a chip sends is written like the conversation. Pippa speaks German and English.
        let language = TextLanguage.code(of: answer.question + "\n" + answer.text)
        let speaks = language == "de" || language == "en"
        var steps: [NextStep?] = []
        if answer.hasMacAccess, speaks {
            steps.append(reminder(answer, language: language, now: now, calendar: calendar))
            steps.append(reply(answer, language: language))
        }
        steps.append(file(answer))
        if speaks { steps.append(chart(answer, language: language)) }
        return Array(steps.compactMap { $0 }.prefix(most))
    }

    // MARK: A deadline

    /// Words that make a date a deadline, wherever they stand in its sentence.
    private static func namesDeadline(_ words: [String], _ flat: String) -> Bool {
        words.contains { word in
            word.hasPrefix("frist") || word.hasSuffix("frist") || word.hasPrefix("fällig") || word.hasPrefix("stichtag") || word.hasPrefix("deadline")
                || ["spätestens", "zahlbar", "due", "payable"].contains(word)
        } || flat.contains(" no later than ") || flat.contains(" at the latest ")
    }
    /// After "bis" or "by", something the person has to do: without it "open until 15 November" is no deadline.
    private static let duties = [
        "zahl", "überweis", "begleich", "nachzahlung", "rechnung", "einreich", "einzureichen", "abgeben", "abzugeben", "kündig", "widerspr", "widerspruch",
        "einspruch", "einwände", "antwort", "melde", "zurückgeb", "zurückschick", "zurücksend", "bewerb", "anmeld", "unterschr", "musst", "müssen", "muss",
        "pay", "transfer", "submit", "hand in", "reply", "respond", "answer", "cancel", "return", "object", "appeal", "register", "apply", "sign", "file", "must", "have to", "need to",
    ]
    private static let until = ["bis", "bis zum", "bis spätestens", "bis spätestens zum", "bis einschließlich", "bis einschließlich zum", "by", "until", "before", "vor dem", "on or before"]
    /// Said about a deadline, these mean there is none, or none any more.
    private static let undone = [
        "de": ["kein", "keine", "keinen", "keiner", "nicht", "ohne", "verstrichen", "abgelaufen", "vorbei", "entfällt", "erledigt", "bezahlt", "war", "wurde"],
        "en": ["no longer", "not", "without", "expired", "passed", "over", "was", "already", "paid", "nothing"],
    ]

    private static func reminder(_ answer: Answer, language: String?, now: Date, calendar: Calendar) -> NextStep? {
        // One she has just made, or one that is already in the list she read.
        guard !answer.receipts.contains(where: { ["reminderAdd", "reminderUpdate", "calendarAdd"].contains($0.action) }),
              !answer.cards.contains(where: { if case .reminders = $0 { true } else { false } }) else { return nil }
        let checked = Set(answer.checkedDates.flatMap { DateEvidence.dates(in: $0).map(\.value) })
        guard !checked.isEmpty else { return nil }
        let today = calendar.dateComponents([.year, .month, .day], from: now)
        var found: (date: DayDate, sentence: String)?
        for sentence in sentences(answer.text) {
            for match in DateEvidence.dates(in: sentence) where checked.contains(match.value) {
                guard (match.value.year, match.value.month, match.value.day) > (today.year ?? 0, today.month ?? 0, today.day ?? 0),
                      found.map({ match.value < $0.date }) ?? true,
                      isDeadline(sentence, date: match.range, language: language ?? "de") else { continue }
                found = (match.value, sentence)
            }
        }
        guard let found else { return nil }
        let say = found.sentence.count > 160 ? String(found.sentence.prefix(159)) + "…" : found.sentence
        return NextStep(kind: .reminder, title: L("Reminder for %@", table: "Core", day(found.date, "dMMMM", language: nil, calendar)),
                        action: .fill(L("Remind me on %@: %@", table: "Core", language: language, day(found.date, "dMMMMyyyy", language: language, calendar), say)))
    }

    private static func isDeadline(_ sentence: String, date: Range<String.Index>, language: String) -> Bool {
        let words = sentence.lowercased().split { !$0.isLetter }.map(String.init)
        let flat = " " + words.joined(separator: " ") + " "
        guard !(undone[language] ?? []).contains(where: { flat.contains(" \($0) ") }) else { return false }
        let before = sentence[..<date.lowerBound].lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " *_(,"))
        // "vom 3. bis 9. November" is a span of days.
        let span = #"\b(vom|von|zwischen|from|between)\s+(dem |the )?(\d{1,2}(\.|st|nd|rd|th)?(\s*\p{L}+)?|\p{L}+\s+\d{1,2}(st|nd|rd|th)?)(,?\s*\d{4})?\s+(bis|to|until|und|and|through)( zum| the)?$|\d\.?\s*[–-]$"#
        if before.range(of: span, options: .regularExpression) != nil { return false }
        if namesDeadline(words, flat) { return true }
        return until.contains { before == $0 || before.hasSuffix(" " + $0) } && duties.contains { duty in words.contains { $0.hasPrefix(duty) } || flat.contains(" \(duty) ") }
    }

    // MARK: A mail, a file, a table

    private static func reply(_ answer: Answer, language: String?) -> NextStep? {
        guard !answer.receipts.contains(where: { ["mailDraft", "mailSend"].contains($0.action) }),
              !answer.cards.contains(where: { if case .mailDraft = $0 { true } else { false } }) else { return nil }
        for case .mail(let card) in answer.cards where card.unanswered == true {
            guard let mail = card.items.first, !mail.sender.isEmpty else { continue }
            let subject = mail.subject.isEmpty ? "" : L(" (“%@”)", table: "Core", language: language, mail.subject)
            return NextStep(kind: .reply, title: L("Reply to %@", table: "Core", short(mail.sender)),
                            action: .fill(L("Draft a reply to the mail from %@%@.", table: "Core", language: language, mail.sender, subject)))
        }
        return nil
    }

    private static func file(_ answer: Answer) -> NextStep? {
        for card in answer.cards {
            switch card {
            case .savedDocument(let saved) where saved.undo == nil: return open(saved.path)
            case .preparedFiles(let prepared): if prepared.files.count == 1, let file = prepared.files.first { return open(file.path) }
            // Several files nobody chose between: the card lists them.
            case .fileSearch(let found) where found.items.count == 1 || found.named == 1:
                guard answer.hasMacAccess, let path = found.items.first?.path else { continue }
                return NextStep(kind: .askFile, title: L("Ask about %@", table: "Core", short((path as NSString).lastPathComponent)), action: .attach(path))
            default: continue
            }
        }
        return nil
    }

    private static func open(_ path: String) -> NextStep {
        NextStep(kind: .openFile, title: L("Open %@", table: "Core", short((path as NSString).lastPathComponent)), action: .open(path))
    }

    private static func chart(_ answer: Answer, language: String?) -> NextStep? {
        let blocks = MarkdownBlock.parse(answer.text)
        guard !blocks.contains(where: { if case .artifact = $0 { true } else { false } }) else { return nil }
        for case .table(let header, let rows) in blocks where (3...30).contains(rows.count) && header.count >= 2 {
            // Something to name the bars by, and a column that is all numbers.
            let columns = header.indices.map { column in rows.map { column < $0.count ? InlineText.plain($0[column]).trimmingCharacters(in: .whitespaces) : "" } }
            let numbers = columns.dropFirst().filter { cells in cells.allSatisfy { ColumnReader.isNumber($0) } && Set(cells).count > 1 }
            guard !numbers.isEmpty, columns[0].allSatisfy({ !$0.isEmpty }), Set(columns[0]).count == rows.count else { continue }
            return NextStep(kind: .chart, title: L("Show as a chart", table: "Core"),
                            action: .send(L("Show me this table as a chart.", table: "Core", language: language)))
        }
        return nil
    }

    // MARK: Words

    /// The answer's sentences as a person reads them. A date's own full stops end nothing ("15. November"), one after a
    /// year does.
    static func sentences(_ text: String) -> [String] {
        var found: [String] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let plain = InlineText.plain(line.trimmingCharacters(in: CharacterSet(charactersIn: " \t#>|"))).replacingOccurrences(of: "|", with: " ")
                .replacingOccurrences(of: #"^\s*([-*•]|\d+[.)])\s+"#, with: "", options: .regularExpression)
            var sentence = "", before: Character = " "
            let characters = Array(plain)
            for (index, character) in characters.enumerated() {
                sentence.append(character)
                let year = index >= 4 && characters[(index - 4)..<index].allSatisfy(\.isNumber)
                if ".!?".contains(character), !before.isNumber || year, index + 1 < characters.count, characters[index + 1] == " ",
                   sentence.split(separator: " ").last.map({ $0.count > 3 }) ?? false {
                    found.append(sentence); sentence = ""
                }
                before = character
            }
            found.append(sentence)
        }
        return found.map { $0.split(separator: " ").joined(separator: " ") }.filter { !$0.isEmpty }
    }

    private static func short(_ name: String) -> String {
        name.count > 28 ? name.prefix(16) + "…" + name.suffix(10) : name
    }

    /// `language` `nil`: as the app is shown.
    private static func day(_ date: DayDate, _ template: String, language: String?, _ calendar: Calendar) -> String {
        let format = DateFormatter()
        format.calendar = calendar
        format.locale = Locale(identifier: language ?? Bundle.module.preferredLocalizations.first ?? "en")
        format.timeZone = calendar.timeZone
        format.setLocalizedDateFormatFromTemplate(template)
        return calendar.date(from: DateComponents(year: date.year, month: date.month, day: date.day, hour: 12)).map(format.string(from:)) ?? date.iso
    }
}
