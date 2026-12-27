import Foundation

/// What a native tool returned, as a card under the answer: built in code from Pippa's own result, never from the
/// model's text. Stored with the answer (`ActionReceipt.cards`); missing in older histories. A closed list: every card
/// has a row limit and a source line (footer), and a card that cannot be read is dropped while the answer text stays.
public enum ResultCard: Codable, Sendable, Equatable {
    case calendar(CalendarCard)
    case mail(MailCard)
    case mailDraft(MailDraftCard)
    case photos(PhotoCard)
    case reminders(ReminderCard)
    case web(WebSourcesCard)
    case preparedFiles(PreparedFilesCard)
    case fileChange(FileChangeCard)
    case savedDocument(SavedDocumentCard)
    case fileSearch(FileSearchCard)

    /// A card that offers Undo for the one file it shows.
    public var offersUndo: Bool {
        switch self {
        case .fileChange, .savedDocument: true
        default: false
        }
    }

    /// Indices of `receipts` already represented one-to-one by a card on the same message.
    /// Only successful `mailDraft` receipts can be covered by `.mailDraft` cards, at most one receipt per card.
    public static func coveredReceiptIndices(receipts: [PippaMCPWriteReceipt], cards: [ResultCard]) -> Set<Int> {
        var remaining = cards.compactMap { card -> MailDraftCard? in
            if case .mailDraft(let draft) = card { return draft }
            return nil
        }
        guard !remaining.isEmpty else { return [] }
        var covered = Set<Int>()
        for (index, receipt) in receipts.enumerated() where receipt.action == "mailDraft" && receipt.outcome == "done" {
            if let exact = remaining.firstIndex(where: { PippaMCPWriteTools.quoted($0.subject) == receipt.name }) {
                remaining.remove(at: exact)
                covered.insert(index)
            }
        }
        guard !remaining.isEmpty else { return covered }
        for (index, receipt) in receipts.enumerated()
        where !covered.contains(index) && receipt.action == "mailDraft" && receipt.outcome == "done" && !remaining.isEmpty {
            remaining.removeFirst()
            covered.insert(index)
        }
        return covered
    }
}

/// An unsent Mail draft created by `mail_draft`: recipient, subject, full draft body, status, and optional draft id.
/// Built from Pippa's own tool inputs and Mail's insert result, never from model text.
public struct MailDraftCard: Codable, Sendable, Equatable {
    public enum Status: String, Codable, Sendable, Equatable {
        case saved
        case opened
        case needsPaste
    }

    /// Display name if available, otherwise the email address; `nil` when Mail keeps thread recipients or none was given.
    public var recipient: String?
    /// Normalized email address when distinct from `recipient`.
    public var recipientAddress: String?
    public var subject: String
    /// The actual draft body text, preserving newlines and paragraphs.
    public var body: String
    public var status: Status
    public var isReply: Bool
    public var draftID: String?
    public var footer: String

    public init(recipient: String?, recipientAddress: String? = nil, subject: String, body: String,
                status: Status, isReply: Bool, draftID: String? = nil,
                footer: String = L("Mail on this Mac · not sent", table: "MCP")) {
        self.recipient = recipient.map { MailCard.line($0, 120) }.flatMap { $0.isEmpty ? nil : $0 }
        let normalizedAddress = recipientAddress.map { MailCard.line($0, 120) }.flatMap { $0.isEmpty ? nil : $0 }
        if let recipient = self.recipient, let normalizedAddress,
           normalizedAddress.caseInsensitiveCompare(recipient) != .orderedSame {
            self.recipientAddress = normalizedAddress
        } else {
            self.recipientAddress = nil
        }
        self.subject = MailCard.line(subject, 200)
        self.body = body
        self.status = status
        self.isReply = isReply
        self.draftID = draftID
        self.footer = footer
    }

    public init(draft: MailDraft, result: MailInsertResult, draftID: String?) {
        let name = draft.keepMailRecipients ? nil : draft.toName.map { MailCard.line($0, 120) }.flatMap { $0.isEmpty ? nil : $0 }
        let address = draft.keepMailRecipients ? nil : draft.to.map { MailCard.line($0, 120) }.flatMap { $0.isEmpty ? nil : $0 }
        let mappedStatus: Status = switch result {
        case .reply: .saved
        case .newMessage: .opened
        case .replyNeedsPaste: .needsPaste
        }
        self.init(
            recipient: name ?? address,
            recipientAddress: name != nil ? address : nil,
            subject: draft.replySubject,
            body: draft.body,
            status: mappedStatus,
            isReply: draft.isReply,
            draftID: draftID
        )
    }
}

/// Mails a search found: sender, subject, date, the start of the text; a click opens the mail in Mail.
public struct MailCard: Codable, Sendable, Equatable {
    public struct Item: Codable, Sendable, Equatable {
        public var subject: String
        /// The sender's name (or the address when there is no name).
        public var sender: String
        public var date: Date?
        public var dateLabel: String?
        /// One line, at most 160 characters.
        public var preview: String
        /// Message-ID without angle brackets, to open the mail; `nil` when Mail gave none.
        public var messageID: String?
        /// The account whose inbox holds it; `nil` in cards from the combined inbox search and in older histories.
        public var account: String?
        /// The folder a search through every folder found it in; `nil` for the inbox, other searches and older histories.
        public var folder: String?
        /// "Seit 4 Tagen ohne Antwort", from the mail's date; only in an `unanswered` card.
        public var note: String?
        /// A click may open it by Message-ID. `mail_search` leaves the id out when another account holds a copy.
        public var opensByMessageID: Bool { messageID != nil }
    }
    /// Empty: the newest mails, no search word.
    public var query: String
    public var unread: Bool
    /// Mails the person has not answered; `nil` in other cards and older histories.
    public var unanswered: Bool?
    public var items: [Item]
    public var total: Int
    /// "Mail auf diesem Mac · 3 von 7"
    public var footer: String
    /// Accounts that could not be read, so the card never looks like every inbox was checked. `nil`: all answered (or an older card).
    public var notice: String?
    /// Rows a card shows. A header-only `mail_search` page has more; its card then says how many it shows, never a range.
    public static let maxItems = 20

    /// `first`, `last`: positions among all `total` matches this page covers (a later page starts after 1; mails that left
    /// the inbox in between still count toward the range). `notRead`: accounts that did not answer, with their reason.
    public init(query: String, unread: Bool = false, unanswered: Bool = false, mails: [MailHeader], total: Int, calendar: Calendar, now: Date = Date(), first: Int = 1, last: Int? = nil,
                notRead: [String] = [], showsFolder: Bool = false) {
        self.query = query
        self.unread = unread
        self.unanswered = unanswered ? true : nil
        self.total = total
        let day = DateFormatter(), time = DateFormatter()
        for f in [day, time] { f.calendar = calendar; f.timeZone = calendar.timeZone; f.locale = calendar.locale ?? .autoupdatingCurrent }
        day.setLocalizedDateFormatFromTemplate("EEEdMMM"); time.timeStyle = .short; time.dateStyle = .none
        items = mails.prefix(Self.maxItems).map { m in
            let label = m.date.map { calendar.isDateInToday($0) ? time.string(from: $0) : day.string(from: $0) }
            let one = m.preview.split(whereSeparator: \.isNewline).joined(separator: " ")
                .split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
            return Item(subject: Self.line(m.subject, 120), sender: Self.line(MailCard.name(of: m.sender), 80), date: m.date, dateLabel: label,
                        preview: one.count > 160 ? String(one.prefix(159)) + "…" : one,
                        messageID: m.messageID.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "<> ")) }.flatMap { $0.isEmpty ? nil : $0 },
                        account: m.account.map { Self.line($0, 60) },
                        folder: showsFolder && m.mailbox.uppercased() != "INBOX" ? Self.line(m.mailbox, 60) : nil,
                        note: unanswered ? m.date.flatMap { Self.waiting(since: $0, now: now, calendar: calendar) } : nil)
        }
        if mails.count > Self.maxItems {
            footer = L("Mail on this Mac · %lld of %lld", table: "MCP", items.count, total)
        } else if first > 1, !items.isEmpty {
            footer = L("Mail on this Mac · %lld–%lld of %lld", table: "MCP", first, last ?? (first + items.count - 1), total)
        } else {
            footer = total > items.count ? L("Mail on this Mac · %lld of %lld", table: "MCP", items.count, total) : L("Mail on this Mac", table: "MCP")
        }
        notice = notRead.isEmpty ? nil : L("Not read: %@", table: "MCP", notRead.map { Self.line($0, 60) }.joined(separator: ", "))
    }

    private static func waiting(since date: Date, now: Date, calendar: Calendar) -> String? {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        return days < 1 ? nil : days == 1 ? L("No reply since yesterday", table: "MCP") : L("No reply for %lld days", table: "MCP", days)
    }

    /// An answer that names some of the mails gets a card with just those: the rest of the search is noise under it. The
    /// answer only selects; every row stays Pippa's own search result. An answer that names none keeps its cards.
    public static func focused(_ cards: [ResultCard], on answer: String) -> [ResultCard] {
        let lines = answer.split(whereSeparator: \.isNewline).map { words(String($0)) }
        var named: MailCard?
        for case .mail(let card) in cards {
            var seen = Set(named?.items.map(threadKey) ?? [])
            // Rows are newest first: of one thread the newest stands for it.
            let items = card.items.filter { item in lines.contains { names(item, in: $0) } && seen.insert(threadKey(item)).inserted }
            guard !items.isEmpty else { continue }
            if named == nil { named = card; named?.items = items } else { named?.items += items }
        }
        guard var named else { return cards }
        named.footer = named.total > named.items.count ? L("Mail on this Mac · %lld of %lld", table: "MCP", named.items.count, named.total) : L("Mail on this Mac", table: "MCP")
        var placed = false
        return cards.compactMap { card in
            guard case .mail = card else { return card }
            defer { placed = true }
            return placed ? nil : .mail(named)
        }
    }

    private static func threadKey(_ item: Item) -> String { MailThreadMatch.core(item.subject).lowercased() }
    private static func words(_ text: String) -> [String] { text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) }

    /// A line names a mail by its whole subject, or by its sender and at least half of the subject's longer words
    /// (models shorten subjects: "VIA NOVA – Auswahl" for "VIA NOVA, hier: Auswahl Pressepartner").
    private static func names(_ item: Item, in line: [String]) -> Bool {
        let subject = words(threadKey(item)), sender = words(item.sender).filter { $0.count >= 3 }
        guard !subject.isEmpty else { return false }
        // One word alone is no name for a mail: "the Weihnachtsgruß is not in it" must not bring that mail in.
        if subject.count >= 2, subject.joined().count >= 8, (" " + line.joined(separator: " ") + " ").contains(" " + subject.joined(separator: " ") + " ") { return true }
        let present = Set(line)
        guard let name = sender.last, present.contains(name) else { return false }
        let long = subject.filter { $0.count >= 4 }, wanted = long.isEmpty ? subject : long
        return wanted.filter(present.contains).count * 2 >= wanted.count
    }

    /// "Hausverwaltung Berger <info@berger-hv.de>" → "Hausverwaltung Berger".
    static func name(of sender: String) -> String {
        guard let open = sender.firstIndex(of: "<") else { return sender }
        let name = sender[..<open].trimmingCharacters(in: CharacterSet(charactersIn: " \""))
        return name.isEmpty ? String(sender[sender.index(after: open)...]).trimmingCharacters(in: CharacterSet(charactersIn: "> ")) : name
    }

    static func line(_ text: String, _ limit: Int) -> String {
        let one = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return one.count > limit ? String(one.prefix(limit - 1)) + "…" : one
    }
}

/// Open reminders: title, due date (overdue marked), list; a click brings Reminders forward. Read only: ticking off
/// stays in Reminders.
public struct ReminderCard: Codable, Sendable, Equatable {
    public struct Item: Codable, Sendable, Equatable {
        public var title: String
        public var list: String
        /// "Heute, 14:00", "Morgen", "Mo., 12. Okt."; `nil` without a due date.
        public var dueLabel: String?
        public var overdue: Bool
    }
    /// "Erinnerungen · heute fällig"
    public var title: String
    public var items: [Item]
    public var total: Int
    /// The list name per row only when the reminders come from several lists.
    public var showsList: Bool
    /// "Erinnerungen auf diesem Mac · 12 von 40"
    public var footer: String
    public static let maxItems = 40

    /// `days`: as asked (`nil`: all open ones, 1: due today).
    public init(days: Int?, reminders: [ReminderItem], total: Int, now: Date, calendar: Calendar) {
        title = switch days {
        case nil: L("Reminders · open", table: "MCP")
        case 1?: L("Reminders · due today", table: "MCP")
        case let days?: L("Reminders · due in the next %lld days", table: "MCP", days)
        }
        self.total = total
        let relative = DateFormatter(), day = DateFormatter(), dayTime = DateFormatter()
        for f in [relative, day, dayTime] { f.calendar = calendar; f.timeZone = calendar.timeZone; f.locale = calendar.locale ?? .autoupdatingCurrent }
        relative.dateStyle = .medium; relative.doesRelativeDateFormatting = true
        day.setLocalizedDateFormatFromTemplate("EEEdMMM"); dayTime.setLocalizedDateFormatFromTemplate("EEEdMMMjmm")
        let near = { (d: Date) in calendar.isDateInToday(d) || calendar.isDateInTomorrow(d) || calendar.isDateInYesterday(d) }
        items = reminders.prefix(Self.maxItems).map { r in
            let label = r.due.map { due -> String in
                if near(due) {
                    relative.timeStyle = r.dueHasTime ? .short : .none
                    return relative.string(from: due)
                }
                return (r.dueHasTime ? dayTime : day).string(from: due)
            }
            let overdue = r.due.map { $0 < (r.dueHasTime ? now : calendar.startOfDay(for: now)) } ?? false
            return Item(title: MailCard.line(r.title, 120), list: MailCard.line(r.list, 40), dueLabel: label, overdue: overdue)
        }
        showsList = Set(items.map(\.list)).count > 1
        footer = total > items.count ? L("Reminders on this Mac · %lld of %lld", table: "MCP", items.count, total)
            : L("Reminders on this Mac", table: "MCP")
    }
}

/// Where an online answer comes from: pages Pi read and links its searches returned, each to open in the browser.
/// Built from the web tools' own arguments and results (PiTurnReceipt), never from the model's text.
public struct WebSourcesCard: Codable, Sendable, Equatable {
    public struct Item: Codable, Sendable, Equatable {
        public var url: URL
        /// "wetter.com" (without "www.")
        public var host: String
        /// "/koeln/morgen", shortened; `nil` for the start page.
        public var path: String?
        /// Pi read this page; otherwise a search returned it.
        public var read: Bool
    }
    /// What was searched for, as it went out.
    public var queries: [String]
    public var items: [Item]
    /// "Aus dem Netz · nachgesehen um 13:26"
    public var footer: String
    public static let maxItems = 8

    /// `pagesRead`: addresses `fetch_content` was called with; `searchResults`: what `web_search` returned. Pages read
    /// come first; a search link Pi also read appears once, as read. `nil` when there is no address to show.
    public init?(queries: [String], pagesRead: [String], searchResults: [String], now: Date, calendar: Calendar) {
        var seen = Set<String>()
        var items: [Item] = []
        let candidates = pagesRead.compactMap { Self.webURL($0) }.map { ($0, true) } + searchResults.flatMap { Self.links(in: $0) }.map { ($0, false) }
        for (url, read) in candidates where items.count < Self.maxItems {
            let key = Self.key(url)
            guard seen.insert(key).inserted else { continue }
            let host = (url.host ?? "").lowercased()
            let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            items.append(Item(url: url, host: host.hasPrefix("www.") ? String(host.dropFirst(4)) : host,
                              path: path.isEmpty ? nil : MailCard.line("/" + path, 60), read: read))
        }
        guard !items.isEmpty else { return nil }
        self.items = items
        self.queries = queries.map { MailCard.line($0, 80) }.filter { !$0.isEmpty }
        let time = DateFormatter()
        time.calendar = calendar; time.timeZone = calendar.timeZone; time.locale = calendar.locale ?? .autoupdatingCurrent
        time.timeStyle = .short; time.dateStyle = .none
        footer = L("From the web · looked up at %@", table: "MCP", time.string(from: now))
    }

    /// The same page with or without "www.", trailing slash or fragment.
    static func key(_ url: URL) -> String {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        parts?.fragment = nil
        parts?.scheme = "https"
        if let host = parts?.host?.lowercased() { parts?.host = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host }
        let text = parts?.string ?? url.absoluteString
        return text.hasSuffix("/") ? String(text.dropLast()) : text
    }

    /// Only http(s) with a host; anything else (file, javascript, mailto) is no source to open.
    static func webURL(_ text: String) -> URL? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http", url.host?.isEmpty == false else { return nil }
        return url
    }

    /// The links in a search result, in order: plain or in Markdown `[title](url)`, trailing punctuation removed.
    static func links(in text: String) -> [URL] {
        guard let pattern = try? NSRegularExpression(pattern: #"https?://[^\s<>()\[\]"'`]+"#) else { return [] }
        return pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            Range(match.range, in: text).flatMap { webURL(String(text[$0]).trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?*"))) }
        }
    }
}
