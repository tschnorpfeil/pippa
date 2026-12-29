import AppKit
import PippaCore
import SwiftUI

/// ⌘K: one list for conversations, actions, routines, settings and recent files. The small lists are searched here, the
/// conversations in `ConversationIndex`; both answer the same words the same way (`SearchQuery`).
@MainActor
final class PaletteModel: ObservableObject {
    static let shared = PaletteModel()
    @Published private(set) var isOpen = false
    @Published var query = "" { didSet { if query != oldValue, isOpen { search() } } }
    @Published private(set) var sections: [PickSection] = []
    @Published var chosen: String?
    /// The words `sections` answer: "Nothing found" only once they were really looked for.
    @Published private(set) var answered = ""
    /// The routine editor belongs to the window (`ChatView`).
    var openRoutine: (RoutineEditorSeed) -> Void = { _ in }
    private let chat: ChatModel
    private var searching: Task<Void, Never>?
    /// Collected once per opening, not for every key: it goes through all conversations.
    private var files: [RecentFile]?

    init(chat: ChatModel = .shared) { self.chat = chat }

    func toggle() { isOpen ? close() : open() }

    func open(_ words: String = "") {
        files = nil
        query = words
        isOpen = true
        sections = words.isEmpty ? recent() : sections
        chosen = sections.rows.first?.id
        answered = ""
        if words.isEmpty { Task { await ConversationIndex.shared.sync(chat.conversations) } } else { search() }
    }

    /// `focus`: back to the question field, unless what was chosen took the keyboard elsewhere.
    func close(focus: Bool = true) {
        guard isOpen else { return }
        searching?.cancel()
        isOpen = false
        files = nil
        if focus { chat.composerFocus += 1 }
    }

    func step(_ by: Int) { chosen = sections.step(from: chosen, by) }

    /// Return in the field, `other` with ⌘. What was typed in the last moment counts: a list still on its way is waited for.
    func submit(other: Bool) {
        guard answered != query, let searching else { return nothingFound ? ask() : run(other: other) }
        Task { await searching.value; if isOpen { nothingFound ? ask() : run(other: other) } }
    }

    var nothingFound: Bool { sections.isEmpty && !answered.isEmpty }

    /// The chosen row, or the one clicked; `other`: its second action.
    func run(_ row: PickRow? = nil, other: Bool = false) {
        guard let row = row ?? sections.rows.first(where: { $0.id == chosen }) else { return }
        close(focus: false)
        if other, let second = row.other { second.run() } else { row.run() }
    }

    // MARK: Lists

    private func search() {
        searching?.cancel()
        let words = query
        searching = Task {
            let found = await results(for: words)
            guard !Task.isCancelled, words == query, isOpen else { return }
            sections = found
            chosen = found.rows.first?.id
            answered = words
        }
    }

    /// Every list with something in it, the one with the best match first.
    func results(for words: String) async -> [PickSection] {
        let query = SearchQuery(words)
        guard !query.isEmpty else { return recent() }
        var ranked: [(score: Double, section: PickSection)] = []
        func add(_ title: String, _ found: [(score: Double, row: PickRow)], limit: Int) {
            let best = found.sorted { $0.score > $1.score }.prefix(limit)
            if let first = best.first { ranked.append((first.score, PickSection(title: title, rows: best.map(\.row)))) }
        }
        add(T("Actions", table: "Composer"), AppCommands.all(chat).filter { $0.enabled() && $0.id != "palette" }.compactMap { command in
            SearchEntry(id: command.id, title: command.title, names: command.words).score(query).map { ($0, row(command)) }
        }, limit: 5)
        add(T("Routines", table: "Composer"), ProactivityCoordinator.shared.routines.compactMap { routine in
            SearchEntry(id: routine.id.uuidString, title: routine.title, more: routine.instruction).score(query).map { ($0, row(routine)) }
        }, limit: 4)
        add(T("Settings", table: "Composer"), SettingsTab.allCases.compactMap { tab in
            SearchEntry(id: tab.rawValue, title: tab.title, more: tab.searchWords).score(query).map { ($0, row(tab)) }
        }, limit: 4)
        // Finder's name of a folder is a look at the disk: only for the rows that show.
        add(T("Files", table: "Composer"), recentFiles().compactMap { file in
            SearchEntry(id: file.path, title: file.name, recent: file.used).score(query).map { (score: $0, file: file) }
        }.sorted { $0.score > $1.score }.prefix(5).map { ($0.score, row($0.file)) }, limit: 5)
        let found = await ConversationIndex.shared.matches(words, in: chat.conversations, limit: 6)
        var rows = found.matches.compactMap { match in
            chat.conversations.first { $0.id == match.id }.map { (match.score, row($0, match, words)) }
        }
        if found.total > rows.count, let last = rows.last {
            // Never above a match: right below the last one shown.
            rows.append((last.0 - 0.0001, PickRow(id: "more", icon: .symbol("list.bullet"), title: T("Show all %lld in the list", table: "Composer", found.total)) {
                SidebarModel.shared.search = words
                SidebarModel.shared.reveal()
            }))
        }
        add(T("Conversations", table: "Composer"), rows, limit: 7)
        return ranked.sorted { $0.score > $1.score }.map(\.section)
    }

    private func recentFiles() -> [RecentFile] {
        let found = files ?? RecentFile.all(in: chat.conversations)
        files = found
        return found
    }

    /// Before anything is typed: what the person was at last, and the actions worth knowing.
    func recent() -> [PickSection] {
        let conversations = chat.conversations.filter { $0.id != chat.currentID }.prefix(5).map { row($0, nil, "") }
        let files = recentFiles().prefix(4).map(row)
        let known = ["new", "files", "search", "details", "undelete"]
        let actions = AppCommands.all(chat).filter { known.contains($0.id) && $0.enabled() }.map(row)
        return [PickSection(title: T("Recent Conversations", table: "Composer"), rows: Array(conversations)),
                PickSection(title: T("Recent Files", table: "Composer"), rows: files),
                PickSection(title: T("Actions", table: "Composer"), rows: actions)].filter { !$0.rows.isEmpty }
    }

    /// Nothing found: the words become a question in a conversation of their own.
    func ask() {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        close()
        guard !words.isEmpty else { return }
        ProactivityCoordinator.shared.dismissDesk()
        chat.newConversation()
        chat.draft = words
        if SetupModel.shared.canAnswer { chat.send() }
    }

    // MARK: Rows

    private func row(_ command: AppCommand) -> PickRow {
        PickRow(id: "action|" + command.id, icon: .symbol(command.symbol), title: command.title, keys: command.shortcut, run: command.perform)
    }

    private func row(_ conversation: Conversation, _ match: ConversationMatch?, _ words: String) -> PickRow {
        let id = conversation.id, chat = chat
        return PickRow(id: "conversation|" + id, icon: .symbol(conversation.symbol),
                       title: conversation.title.isEmpty ? T("New conversation", table: "App") : conversation.title, passage: match?.passage,
                       detail: RecentFile.when(conversation.updated)) { chat.open(id, at: match?.message, words: words); chat.composerFocus += 1 }
    }

    private func row(_ file: RecentFile) -> PickRow {
        let url = URL(fileURLWithPath: file.path), chat = chat
        return PickRow(id: "file|" + file.path, icon: .file(file.name), title: file.name, detail: RecentFile.folder(of: file.path),
                       other: (T("Ask about it", table: "Composer"), { chat.attach([url]); chat.composerFocus += 1 })) { NSWorkspace.shared.open(url) }
    }

    private func row(_ routine: ProactiveRoutine) -> PickRow {
        PickRow(id: "routine|" + routine.id.uuidString, icon: .symbol("repeat"), title: routine.title,
                detail: routine.enabled ? "" : T("Paused", table: "Composer"),
                other: (T("Run now", table: "Composer"), { ProactivityCoordinator.shared.runRoutineNow(routine.id) })) { [self] in openRoutine(.edit(routine)) }
    }

    private func row(_ tab: SettingsTab) -> PickRow {
        PickRow(id: "settings|" + tab.rawValue, icon: .symbol(tab.symbol), title: tab.title, detail: T("Settings", table: "Composer")) { SettingsWindow.shared.show(tab) }
    }

    /// Snapshots and checks: the list as it is after typing `words`.
    func showForSnapshot(_ words: String) async {
        files = nil
        query = words
        isOpen = true
        sections = await results(for: words)
        chosen = sections.rows.first?.id
        answered = words
    }
}

private extension SettingsTab {
    /// What is on the page, in the words people use for it.
    var searchWords: String {
        switch self {
        case .general: T("settings island shortcut hotkey dock login start page my day", table: "Composer", everyLanguage: true)
        case .ai: T("settings model online provider key sign in chatgpt claude gemini local server lm studio ollama download web search sharing remember facts memory", table: "Composer", everyLanguage: true)
        case .permissions: T("settings allow access privacy mail calendar reminders photos contacts microphone files", table: "Composer", everyLanguage: true)
        case .forYou: T("settings for you routines notices quiet hours morning overview night focus folder", table: "Composer", everyLanguage: true)
        case .vault: T("settings vault private details iban card number pdf password", table: "Composer", everyLanguage: true)
        case .updates: T("settings version new release", table: "Composer", everyLanguage: true)
        }
    }
}

/// A file a conversation had or read, the latest first. Known by its path only: whether it is still there shows on opening.
struct RecentFile: Equatable {
    var path: String
    var used: Date
    var name: String { (path as NSString).lastPathComponent }
    /// As Finder shows it: "Dokumente" on a German Mac.
    static func folder(of path: String) -> String { FileManager.default.displayName(atPath: (path as NSString).deletingLastPathComponent) }

    static func all(in conversations: [Conversation], limit: Int = 150) -> [RecentFile] {
        var seen = Set<String>(), files: [RecentFile] = []
        for conversation in conversations {
            for message in conversation.messages.reversed() {
                let paths = message.files + (message.sources ?? []).filter { $0.kind == .file }.map(\.location)
                    + message.cards.compactMap { if case .savedDocument(let card) = $0 { card.path } else { nil } }
                for path in paths where path.hasPrefix("/") && seen.insert(path).inserted {
                    files.append(RecentFile(path: path, used: conversation.updated))
                    if files.count == limit { return files }
                }
            }
        }
        return files
    }

    /// "Today", "Yesterday" or a short date, in the app's language.
    @MainActor static func when(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return T("Today", table: "App") }
        if calendar.isDateInYesterday(date) { return T("Yesterday", table: "App") }
        let locale = Locale(identifier: Bundle.module.preferredLocalizations.first ?? "en")
        let sameYear = calendar.isDate(date, equalTo: Date(), toGranularity: .year)
        return date.formatted(sameYear ? .dateTime.day().month(.abbreviated).locale(locale) : .dateTime.day().month(.abbreviated).year().locale(locale))
    }
}
