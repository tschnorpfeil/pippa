import AppKit
import PippaCore
import SwiftUI

/// The list over the question field while "@" or "/" is being typed.
@MainActor
final class ComposerMenu: ObservableObject {
    static let shared = ComposerMenu()
    @Published private(set) var trigger: ComposerTrigger?
    @Published private(set) var sections: [PickSection] = []
    @Published var chosen: String?
    /// Under the list: why something is not offered here.
    @Published private(set) var note: String?
    @Published private(set) var loading = false
    /// Where the person goes on typing after choosing, for the field (`Composer`).
    @Published private(set) var cursor: Int?
    let sources: MentionSources
    private let chat: ChatModel
    private let skills: [PippaSkill]
    /// Escape: this "@" stays a sign. Another one opens the list again.
    private var dismissed: Int?
    private var updating: Task<Void, Never>?
    /// Collected once per opening, not for every key.
    private var files: [RecentFile]?
    /// Snapshots: the list stays, wherever the picture's field has its cursor.
    private var isSample = false

    init(chat: ChatModel = .shared, sources: MentionSources = MentionSources(), skills: [PippaSkill] = PippaSkill.bundled) {
        self.chat = chat; self.sources = sources; self.skills = skills
        sources.changed = { [weak self] in self?.refresh() }
    }

    var isOpen: Bool { trigger != nil && (!sections.isEmpty || loading) }
    private var limited: Bool { SettingsModel.shared.isRestrictedOnline }

    /// After every change of the question. `cursor`: where it is typed, in UTF-16.
    func update(_ text: String, cursor: Int?) {
        guard !isSample else { return }
        let found = chat.isAnsweringHere ? nil : ComposerTrigger.find(in: text, cursor: cursor)
        if found?.range.lowerBound != dismissed { dismissed = nil }
        guard let found, dismissed == nil else { close(); return }
        guard found != trigger else { return }
        if found.kind == .mention, trigger?.kind != .mention, !limited { sources.load() }
        trigger = found
        refresh()
    }

    func dismiss() {
        dismissed = trigger?.range.lowerBound
        close()
    }

    func close() {
        guard !isSample else { return }
        updating?.cancel()
        guard trigger != nil else { return }
        trigger = nil; files = nil; sections = []; chosen = nil; note = nil; loading = false
    }

    func step(_ by: Int) { chosen = sections.step(from: chosen, by) }

    func run(_ row: PickRow? = nil) {
        guard let row = row ?? sections.rows.first(where: { $0.id == chosen }) else { return }
        row.run()
    }

    private func refresh() {
        guard let trigger else { return }
        updating?.cancel()
        updating = Task {
            let found = trigger.kind == .skill ? skillSections(trigger.query) : await mentionSections(trigger.query)
            guard !Task.isCancelled, self.trigger == trigger else { return }
            let kept = found.rows.contains { $0.id == chosen } ? chosen : nil
            sections = found
            // A source that arrives late does not move the choice.
            chosen = kept ?? found.rows.first?.id
            loading = trigger.kind == .mention && sources.states.values.contains { if case .loading = $0 { true } else { false } }
            note = trigger.kind == .mention && limited ? T("With this online AI only files go along, after your check. Everything else stays on this Mac.", table: "Composer") : nil
        }
    }

    /// The question without the sign, and the keyboard back in it.
    private func accept(_ change: (String) -> String = { $0 }) {
        guard let trigger else { return }
        let (text, cursor) = trigger.accepted(in: chat.draft)
        close()
        chat.draft = change(text)
        self.cursor = chat.draft == text ? cursor : chat.draft.utf16.count
        chat.composerFocus += 1
    }

    func tookCursor() { cursor = nil }

    // MARK: @

    private func mentionSections(_ text: String) async -> [PickSection] {
        let query = SearchQuery(text), typed = !query.isEmpty, limited = limited
        var ranked: [(score: Double, section: PickSection)] = []
        func add(_ title: String, _ rows: [(score: Double, row: PickRow)], order: Double, limit: Int) {
            let best = typed ? rows.sorted { $0.score > $1.score } : rows
            if let first = best.first { ranked.append((typed ? first.score : -order, PickSection(title: title, rows: best.prefix(limit).map(\.row)))) }
        }
        let known = files ?? RecentFile.all(in: chat.conversations)
        files = known
        let recent = known.compactMap { file -> (Double, URL, String)? in
            let url = URL(fileURLWithPath: file.path)
            guard typed else { return (0, url, file.folder) }
            return SearchEntry(id: file.path, title: file.name, recent: file.used).score(query).map { ($0, url, file.folder) }
        }
        async let found = typed ? sources.files(text) : []
        async let people = typed && !limited ? sources.people(text.trimmingCharacters(in: .whitespaces)) : []
        var files = recent
        for file in await found where !files.contains(where: { $0.1.path == file.url.path }) {
            files.append((SearchEntry(id: "", title: file.url.lastPathComponent, recent: file.used).score(query) ?? 0, file.url,
                          file.url.deletingLastPathComponent().lastPathComponent))
        }
        add(T("Files", table: "Composer"), files.map { score, url, folder in
            (score, PickRow(id: "file|" + url.path, icon: .file(url.lastPathComponent), title: url.lastPathComponent, detail: folder) { [self] in
                accept(); chat.attach([url])
            })
        }, order: 0, limit: 4)
        guard !limited else { return ranked.map(\.section) }
        add(MentionSources.Source.people.section, await people.map { (SearchEntry(id: "", title: $0.title, more: $0.detail).score(query) ?? 0.1, row($0)) }, order: 1, limit: 4)
        var locked: [PickRow] = []
        for (index, source) in MentionSources.Source.allCases.enumerated() {
            switch sources.states[source] {
            case .ready(let mentions) where source != .people:
                add(source.section, mentions.compactMap { mention in
                    typed ? SearchEntry(id: mention.id, title: mention.title, more: mention.detail).score(query).map { ($0, row(mention)) } : (0, row(mention))
                }, order: Double(index + 1), limit: typed ? 4 : 3)
            case .locked(let denied):
                locked.append(gate(source, detail: denied ? T("Switched off. Choose it to open System Settings.", table: "Composer")
                                   : T("Not allowed yet. Choose it and macOS asks you.", table: "Composer")))
            // Safari without a window has no tabs to offer.
            case .closed where source == .mail: locked.append(gate(source, detail: T("Mail isn’t open. Choose it to open Mail.", table: "Composer")))
            case .failed: locked.append(gate(source, detail: T("Couldn’t be read. Choose it to try again.", table: "Composer")))
            default: break
            }
        }
        var sections = ranked.sorted { $0.score > $1.score }.map(\.section)
        // While something is found, what is missing would only be in the way.
        if !locked.isEmpty, !typed || sections.isEmpty { sections.append(PickSection(title: T("Not Available Yet", table: "Composer"), rows: locked)) }
        return sections
    }

    private func row(_ mention: Mention) -> PickRow {
        PickRow(id: mention.id, icon: .symbol(mention.kind.symbol), title: mention.title, detail: mention.detail) { [self] in accept(); chat.pick(mention) }
    }

    private func gate(_ source: MentionSources.Source, detail: String) -> PickRow {
        PickRow(id: "allow|" + source.rawValue, icon: .symbol("lock"), title: source.title, detail: detail, locked: true) { [sources] in sources.allow(source) }
    }

    // MARK: /

    private func skillSections(_ text: String) -> [PickSection] {
        let query = SearchQuery(text), limited = limited
        func matching(_ rows: [(words: String, row: PickRow)]) -> [PickRow] {
            guard !query.isEmpty else { return rows.map(\.row) }
            return rows.compactMap { item in SearchEntry(id: item.row.id, title: item.row.title, more: item.words).score(query).map { ($0, item.row) } }
                .sorted { $0.0 > $1.0 }.map(\.1)
        }
        let web = SettingsModel.shared.inferenceSettings.capabilities[online: SettingsModel.shared.inferenceSettings.usesOnlineAI].web
        let known = skills.filter { $0.title != nil && !(limited && $0.uses.contains(.mac)) }.map { skill -> (String, PickRow) in
            if skill.uses.contains(.web), !web {
                return (skill.needs ?? "", PickRow(id: "skill|" + skill.name, icon: .symbol("lock"), title: skill.title ?? skill.name,
                                                   detail: T("The web search is switched off in Settings.", table: "Composer"), locked: true) { [self] in
                    accept(); SettingsWindow.shared.show(.ai)
                })
            }
            return (skill.needs ?? "", PickRow(id: "skill|" + skill.name, icon: .symbol(Self.symbol(skill)), title: skill.title ?? skill.name, detail: skill.needs ?? "") { [self] in
                accept { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? skill.prompt : $0 }
                // Only the AI with Pippa's tools has her skills; a limited online AI gets the words alone.
                if !limited { withAnimation(Theme.arrive) { chat.along.skill = SkillUse(name: skill.name, title: skill.title ?? skill.name) } }
            })
        }
        func everyday(_ id: String, _ symbol: String, _ title: String, _ needs: String, _ prompt: String) -> (String, PickRow) {
            (needs, PickRow(id: "do|" + id, icon: .symbol(symbol), title: title, detail: needs) { [self] in accept { prompt + $0 } })
        }
        var actions: [(String, PickRow)] = []
        if !limited {
            actions = [
                everyday("week", "calendar", T("My week ahead", table: "App"), T("Reads Calendar and Reminders", table: "Composer"), T("What’s on my calendar and reminders this week?", table: "App")),
                everyday("answer", "envelope", T("Emails to answer", table: "App"), T("Reads Mail", table: "Composer"), T("Which emails still need a reply from me?", table: "App")),
                everyday("remind", "checklist", T("Set a Reminder", table: "Composer"), T("Adds it to Reminders, with Undo", table: "Composer"), T("Remind me to", table: "Composer") + " "),
                everyday("event", "calendar.badge.plus", T("Add an Appointment", table: "Composer"), T("Adds it to Calendar, with Undo", table: "Composer"), T("Add to my calendar:", table: "Composer") + " "),
                everyday("mail", "square.and.pencil", T("Write an Email", table: "Composer"), T("Saves a draft in Mail, nothing is sent", table: "Composer"), T("Write an email to", table: "Composer") + " "),
            ]
        }
        actions.append((T("Needs photos or PDFs, works without AI", table: "Composer"),
                        PickRow(id: "do|pdf", icon: .symbol("doc.richtext"), title: T("Photos into 1 PDF…", table: "App"),
                                detail: T("Needs photos or PDFs, works without AI", table: "Composer")) { [self] in accept(); AppCommands.addFiles(to: chat) }))
        return [PickSection(title: T("What Pippa Can Do", table: "Composer"), rows: matching(known)),
                PickSection(title: T("Every Day", table: "Composer"), rows: matching(actions))].filter { !$0.rows.isEmpty }
    }

    private static func symbol(_ skill: PippaSkill) -> String {
        if skill.uses.contains(.web) { return "globe" }
        if skill.places.contains(.tabelle), skill.places.count == 1 { return "tablecells" }
        if skill.uses.contains(.mac) { return "envelope" }
        return skill.writesDraft ? "text.badge.checkmark" : "doc.text.magnifyingglass"
    }

    func closeForSnapshot() { isSample = false; dismissed = nil; close() }

    /// Snapshots: as if `text` had just been typed.
    func showForSnapshot(_ text: String) async {
        closeForSnapshot()
        chat.draft = text
        update(text, cursor: nil)
        isSample = true
        await updating?.value
    }
}
