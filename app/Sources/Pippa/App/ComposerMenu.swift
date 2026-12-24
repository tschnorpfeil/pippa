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
    /// What the list shown answers. Until it is what is typed, Return waits.
    private var answered: ComposerTrigger?
    /// The text `trigger` was found in.
    private var text = ""
    /// The person chose the line about what macOS has not allowed: the sources one by one.
    private var choosing = false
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
        // The same words again: Return selects them all, and the cursor at their start says nothing about the "@".
        if trigger != nil, text == self.text, !chat.isAnsweringHere { return }
        self.text = text
        let found = chat.isAnsweringHere ? nil : ComposerTrigger.find(in: text, cursor: cursor)
        if found?.range.lowerBound != dismissed { dismissed = nil }
        guard let found, dismissed == nil else { close(); return }
        guard found != trigger else { return }
        if found.kind == .mention, trigger?.kind != .mention, !limited { sources.load() }
        trigger = found
        choosing = false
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
        trigger = nil; answered = nil; choosing = false; files = nil; sections = []; chosen = nil; note = nil; loading = false
    }

    func step(_ by: Int) { chosen = sections.step(from: chosen, by) }

    func run(_ row: PickRow? = nil) {
        guard let row = row ?? sections.rows.first(where: { $0.id == chosen }) else { return }
        row.run()
    }

    /// Return, whichever key and whichever way it came (`ReturnKey`). While the list or what belongs in it is still on its
    /// way, Return waits, but not so long that it would surprise: then the words simply stay.
    func submit(otherwise send: @escaping () -> Void) {
        switch ReturnKey.meaning(asked: trigger, answered: answered, hasList: isOpen) {
        case .choose where chosen != nil || !loading: run()
        case .send: send()
        case .choose, .wait:
            let asked = trigger
            Task {
                let end = ContinuousClock.now + .seconds(2)
                while trigger == asked, answered != asked || loading && chosen == nil, .now < end { try? await Task.sleep(for: .milliseconds(20)) }
                guard trigger == asked, answered == asked else { return }
                if isOpen { run() } else { send() }
            }
        }
    }

    private func refresh() {
        guard let trigger else { return }
        updating?.cancel()
        updating = Task {
            let found = trigger.kind == .skill ? skillSections(trigger.query) : await mentionSections(trigger.query)
            guard !Task.isCancelled, self.trigger == trigger else { return }
            // A source that arrives late does not move the choice.
            let kept = answered == trigger && found.rows.contains { $0.id == chosen } ? chosen : nil
            sections = found
            // What macOS has not allowed is never chosen by itself: Return would make it ask.
            chosen = kept ?? found.rows.first { trigger.kind == .skill || !$0.locked }?.id
            answered = trigger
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
        let query = SearchQuery(text), typed = !query.isEmpty, limited = limited, missing = limited ? [] : missing
        if choosing { return [PickSection(title: T("Not Available Yet", table: "Composer"), rows: missing.map(gate))].filter { !$0.rows.isEmpty } }
        var ranked: [(score: Double, section: PickSection)] = []
        func add(_ title: String, _ rows: [(score: Double, row: PickRow)], order: Double, limit: Int) {
            let best = typed ? rows.sorted { $0.score > $1.score } : rows
            if let first = best.first { ranked.append((typed ? first.score : -order, PickSection(title: title, rows: best.prefix(limit).map(\.row)))) }
        }
        let known = files ?? RecentFile.all(in: chat.conversations)
        files = known
        let recent = known.compactMap { file -> (score: Double, url: URL)? in
            let url = URL(fileURLWithPath: file.path)
            guard typed else { return (0, url) }
            return SearchEntry(id: file.path, title: file.name, recent: file.used).score(query).map { ($0, url) }
        }
        async let found = typed ? sources.files(text) : []
        async let people = typed && !limited ? sources.people(text.trimmingCharacters(in: .whitespaces)) : []
        var files = recent
        for file in await found where !files.contains(where: { $0.url.path == file.url.path }) {
            files.append((SearchEntry(id: "", title: file.url.lastPathComponent, recent: file.used).score(query) ?? 0, file.url))
        }
        // Finder's name of a folder is a look at the disk: only for the rows that show.
        add(T("Files", table: "Composer"), (typed ? files.sorted { $0.score > $1.score } : files).prefix(4).map { score, url in
            (score, PickRow(id: "file|" + url.path, icon: .file(url.lastPathComponent), title: url.lastPathComponent, detail: RecentFile.folder(of: url.path)) { [self] in
                accept(); chat.attach([url])
            })
        }, order: 0, limit: 4)
        guard !limited else { return ranked.map(\.section) }
        add(MentionSources.Source.people.section, await people.map { (SearchEntry(id: "", title: $0.title, more: $0.detail).score(query) ?? 0.1, row($0)) }, order: 1, limit: 4)
        for (index, source) in MentionSources.Source.allCases.enumerated() {
            switch sources.states[source] {
            case .ready(let mentions) where source != .people:
                add(source.section, mentions.compactMap { mention in
                    typed ? SearchEntry(id: mention.id, title: mention.title, more: mention.detail).score(query).map { ($0, row(mention)) } : (0, row(mention))
                }, order: Double(index + 1), limit: typed ? 4 : 3)
            default: break
            }
        }
        var sections = ranked.sorted { $0.score > $1.score }.map(\.section)
        // Last, and never alone under typed words: where nothing matches the list closes.
        if !missing.isEmpty, !typed || !sections.isEmpty { sections.append(PickSection(title: "", rows: [line(missing)])) }
        return sections
    }

    private func row(_ mention: Mention) -> PickRow {
        PickRow(id: mention.id, icon: .symbol(mention.kind.symbol), title: mention.title, detail: mention.detail) { [self] in accept(); chat.pick(mention) }
    }

    /// What cannot be searched, and why. Safari without a window has no tabs to offer.
    private var missing: [(source: MentionSources.Source, why: String, locked: Bool)] {
        MentionSources.Source.allCases.compactMap { source in
            switch sources.states[source] {
            case .locked(denied: true): (source, T("Switched off. Choose it to open System Settings.", table: "Composer"), true)
            case .locked: (source, T("Not allowed yet. Choose it and macOS asks you.", table: "Composer"), true)
            case .closed where source == .mail: (source, T("Mail isn’t open. Choose it to open Mail.", table: "Composer"), false)
            case .failed: (source, T("Couldn’t be read. Choose it to try again.", table: "Composer"), false)
            default: nil
            }
        }
    }

    /// All of them in one line, which leads to the choice.
    private func line(_ missing: [(source: MentionSources.Source, why: String, locked: Bool)]) -> PickRow {
        let names = missing.map(\.source.title), many = names.count > 3
        let first = names.prefix(many ? 2 : max(1, names.count - 1)).joined(separator: ", ")
        let all = names.count == 1 ? first : T("%@ and %@", table: "Composer", first, many ? T("%lld more", table: "Composer", names.count - 2) : names[names.count - 1])
        let title = switch (missing.allSatisfy(\.locked), names.count == 1) {
        case (true, true): T("%@ is not allowed yet", table: "Composer", all)
        case (true, false): T("%@ are not allowed yet", table: "Composer", all)
        case (false, true): T("%@ is not available yet", table: "Composer", all)
        case (false, false): T("%@ are not available yet", table: "Composer", all)
        }
        return PickRow(id: "allow", icon: .symbol("lock"), title: title, locked: true, quiet: true) { [self] in choosing = true; refresh() }
    }

    private func gate(_ missing: (source: MentionSources.Source, why: String, locked: Bool)) -> PickRow {
        PickRow(id: "allow|" + missing.source.rawValue, icon: .symbol("lock"), title: missing.source.title, detail: missing.why, locked: true) { [self] in
            choosing = false
            sources.allow(missing.source)
            refresh()
        }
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
                accept {
                    guard $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return $0 }
                    // Pippa's words, also when the person takes the skill off again.
                    chat.onOwnWords?(skill.prompt)
                    return skill.prompt
                }
                // Only the AI with Pippa's tools has her skills; a limited online AI gets the words alone.
                if !limited { withAnimation(Theme.arrive) { chat.along.skill = SkillUse(name: skill.name, title: skill.title ?? skill.name) } }
            })
        }
        return [PickSection(title: T("What Pippa Can Do", table: "Composer"), rows: matching(known))].filter { !$0.rows.isEmpty }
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
