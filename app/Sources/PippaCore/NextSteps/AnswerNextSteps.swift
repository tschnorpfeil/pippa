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
        /// What the answers before it in the conversation showed and did.
        public var earlierCards: [ResultCard]
        public var earlierReceipts: [PippaMCPWriteReceipt]
        /// Dates in the text that something Pippa read shows (`DateEvidence`). One she worked out herself is not here,
        /// so it never becomes a reminder.
        public var checkedDates: [String]
        /// The answer failed or was stopped: nothing follows from half of it.
        public var isWhole: Bool
        /// The AI reaches this Mac's apps. An online AI without that gets only steps it can do.
        public var hasMacAccess: Bool
        /// The AI that would answer next has this answer. One that has not cannot do anything with "this table".
        public var isKnown: Bool

        public init(question: String, text: String, cards: [ResultCard] = [], receipts: [PippaMCPWriteReceipt] = [],
                    earlierCards: [ResultCard] = [], earlierReceipts: [PippaMCPWriteReceipt] = [],
                    checkedDates: [String] = [], isWhole: Bool = true, hasMacAccess: Bool = true, isKnown: Bool = true) {
            self.question = question; self.text = text; self.cards = cards; self.receipts = receipts
            self.earlierCards = earlierCards; self.earlierReceipts = earlierReceipts
            self.checkedDates = checkedDates; self.isWhole = isWhole; self.hasMacAccess = hasMacAccess; self.isKnown = isKnown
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
        if speaks, answer.isKnown { steps.append(chart(answer, language: language)) }
        return Array(steps.compactMap { $0 }.prefix(most))
    }

    // MARK: A deadline

    /// The day stands right behind these: "Frist: 30.11.2026", "die Frist endet am …", "zahlbar bis zum …", "due by …". "Eine Frist
    /// bis zum …" may be anybody's.
    private static let deadlines = [
        #"^(\p{L}*frist|deadline):?( (der|am|on|bis( spätestens)?( zum)?))?"#,
        #"(die|deine|the|your) (\p{L}*frist|deadline) (ist|endet|läuft|is|ends)( (der|am|on|bis( spätestens)?( zum)?))?"#,
        #"zahlbar (bis( spätestens)?( zum)?|spätestens am)"#, #"(due|payable) (by|no later than)"#,
    ]
    /// Only "until": whose deadline it is, the words around it say.
    private static let until = #"(bis( spätestens)?( zum)?|spätestens (bis zum|am)|by|no later than)"#
    /// The same part of the sentence. The comma of "184,37 €" does not end it.
    private static let within = #"([^,;:.]|[,;:.](?! ))*"#
    /// The person has to do something, in the same part of the sentence.
    private static let yours = #"(du musst|you must|you have to|you need to|bitte (überweis|zahl|bezahl|begleich|reich|send|schick|antwort|meld|kündig|unterschreib)\p{L}*|please (pay|transfer|submit|send|return|reply|respond|register|apply|sign|cancel)) "# + within
    /// "… ist bis zum … zu zahlen".
    private static let toDo = #"^ (zu (zahlen|bezahlen|überweisen|begleichen|entrichten)|einzureichen|abzugeben|zurückzugeben|zurückzuschicken)(?!\p{L})"#
    /// Said about a deadline, these mean there is none, or none any more.
    private static let undone = [
        "de": ["kein", "keine", "keinen", "keiner", "nicht", "ohne", "verstrichen", "abgelaufen", "vorbei", "entfällt", "erledigt", "bezahlt", "war", "wurde", "nichts", "warten", "gedulden"],
        "en": ["no longer", "not", "without", "expired", "passed", "over", "was", "already", "paid", "nothing", "wait"],
    ]

    /// Whether the conversation has a reminder or an event for that day already, or one that may be for it: a list read from
    /// Reminders, a reminder without a day.
    private static func isTaken(_ day: DayDate, by answer: Answer, _ calendar: Calendar) -> Bool {
        (answer.earlierCards + answer.cards).contains { card in
            switch card {
            case .reminders: true
            case .calendar(let shown): shown.days.flatMap(\.entries).contains { entry in
                let start = calendar.dateComponents([.year, .month, .day], from: entry.start)
                return (start.year, start.month, start.day) == (day.year, day.month, day.day)
            }
            default: false
            }
        } || (answer.earlierReceipts + answer.receipts).contains { receipt in
            guard ["reminderAdd", "reminderUpdate", "calendarAdd", "calendarUpdate"].contains(receipt.action), !["failed", "cancelled"].contains(receipt.outcome),
                  !["removed", "gone"].contains(receipt.undo) else { return false }
            // Its line names the day without the year: "Mo., 15. Nov., 09:00 – Zahnarzt", "Rechnung (fällig Mo., 15. Nov.)". A day in
            // the title of a reminder is not its own.
            let line = receipt.action.hasPrefix("reminder") ? receipt.name.lastIndex(of: "(").map { String(receipt.name[$0...]) } ?? "" : receipt.name
            let named = days(in: line)
            return named.isEmpty || named.contains { $0 == (day.day, day.month) }
        }
    }

    private static let months: [String: Int] = {
        let names = [["jan", "januar", "january"], ["feb", "februar", "february"], ["mär", "märz", "mar", "march"], ["apr", "april"], ["mai", "may"], ["jun", "juni", "june"], ["jul", "juli", "july"],
                     ["aug", "august"], ["sep", "sept", "september"], ["okt", "oktober", "oct", "october"], ["nov", "november"], ["dez", "dezember", "dec", "december"]]
        return Dictionary(uniqueKeysWithValues: names.enumerated().flatMap { index, names in names.map { ($0, index + 1) } })
    }()

    /// Days and months named in a line, in German or English.
    private static func days(in line: String) -> [(day: Int, month: Int)] {
        let words = line.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return words.indices.flatMap { index -> [(day: Int, month: Int)] in
            guard let month = months[words[index]] else { return [] }
            return [index - 1, index + 1].filter(words.indices.contains).compactMap { Int(words[$0]).flatMap { (1...31).contains($0) ? ($0, month) : nil } }
        }
    }

    private static func reminder(_ answer: Answer, language: String?, now: Date, calendar: Calendar) -> NextStep? {
        let checked = Set(answer.checkedDates.flatMap { DateEvidence.dates(in: $0).map(\.value) })
        guard !checked.isEmpty else { return nil }
        let today = calendar.dateComponents([.year, .month, .day], from: now)
        var found: (date: DayDate, sentence: String)?
        for sentence in sentences(answer.text) {
            for match in DateEvidence.dates(in: sentence) where checked.contains(match.value) {
                guard (match.value.year, match.value.month, match.value.day) > (today.year ?? 0, today.month ?? 0, today.day ?? 0),
                      found.map({ match.value < $0.date }) ?? true,
                      isDeadline(sentence, date: match.range, language: language ?? "de"), !isTaken(match.value, by: answer, calendar) else { continue }
                found = (match.value, sentence)
            }
        }
        guard let found else { return nil }
        let say = found.sentence.count > 160 ? String(found.sentence.prefix(159)) + "…" : found.sentence
        return NextStep(kind: .reminder, title: L("Reminder for %@", table: "Core", day(found.date, "dMMMM", language: nil, calendar)),
                        action: .fill(L("Remind me on %@: %@", table: "Core", language: language, day(found.date, "dMMMMyyyy", language: language, calendar), say)))
    }

    /// Whether the person has to have done something by that day. In doubt not.
    private static func isDeadline(_ sentence: String, date: Range<String.Index>, language: String) -> Bool {
        let words = sentence.lowercased().split { !$0.isLetter }.map(String.init)
        let flat = " " + words.joined(separator: " ") + " "
        guard !(undone[language] ?? []).contains(where: { flat.contains(" \($0) ") }) else { return false }
        func plain(_ part: Substring) -> String { part.lowercased().filter { !"*_(".contains($0) }.split(separator: " ").joined(separator: " ") }
        let before = plain(sentence[..<date.lowerBound]), after = " " + plain(sentence[date.upperBound...])
        // "vom 3. bis 9. November" is a span of days.
        let span = #"\b(vom|von|zwischen|from|between)\s+(dem |the )?(\d{1,2}(\.|st|nd|rd|th)?(\s*\p{L}+)?|\p{L}+\s+\d{1,2}(st|nd|rd|th)?)(,?\s*\d{4})?\s+(bis|to|until|und|and|through)( zum| the)?$|\d\.?\s*[–-]$"#
        func ends(_ pattern: String) -> Bool { before.range(of: (pattern.hasPrefix("^") ? "" : #"(^|[^\p{L}])"#) + pattern + "$", options: .regularExpression) != nil }
        if ends(span) { return false }
        if deadlines.contains(where: ends) { return true }
        return ends(yours + "(?<= )" + until) || ends("(ist|sind) " + within + "(?<= )" + until) && after.range(of: toDo, options: .regularExpression) != nil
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
            // Something to name the bars by, and a column that is all numbers of one kind.
            let columns = header.indices.map { column in rows.map { column < $0.count ? InlineText.plain($0[column]).trimmingCharacters(in: .whitespaces) : "" } }
            let numbers = columns.dropFirst().filter { cells in
                !cells.contains(where: ColumnReader.isBlank) && Set(cells).count > 1 && ColumnReader(cells, decimalComma: NumberConvention.decimalComma(in: blocks)).isNumeric
            }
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
