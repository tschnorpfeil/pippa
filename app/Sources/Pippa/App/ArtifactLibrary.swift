import AppKit
import Observation
import PippaCore
import SwiftUI

/// The answer a block belongs to, for what a person can do with it: tick, correct, enlarge. Without one (the island,
/// a routine's result) a block is only shown.
struct AnswerContext: Equatable {
    let chat: ChatModel
    var message: UUID
    /// Still being written.
    var live: Bool
    var drafts: [DraftEdit]
    var receipts: [PippaMCPWriteReceipt]
    /// Items of its checklists are on their way to Reminders.
    var isAddingReminders: Bool

    @MainActor init(chat: ChatModel, message: ChatMessage, live: Bool, undoing: Set<String>) {
        self.chat = chat
        self.message = message.id
        self.live = live
        drafts = message.drafts ?? []
        receipts = live ? [] : message.receipts
        isAddingReminders = undoing.contains(ChatModel.remindersKey(message.id))
    }

    static func == (a: AnswerContext, b: AnswerContext) -> Bool {
        a.chat === b.chat && a.message == b.message && a.live == b.live && a.drafts == b.drafts && a.receipts == b.receipts
            && a.isAddingReminders == b.isAddingReminders
    }

    /// What the person made of this draft, with its first wording; as it stands there while they changed nothing.
    func draft(_ block: Int, source: String) -> DraftEdit {
        drafts.first { $0.block == block && $0.written == source } ?? DraftEdit(block: block, source: source)
    }

    func version(_ block: Int) -> ArtifactLibrary.Version { .init(message: message, block: block) }
}

private struct AnswerContextKey: EnvironmentKey { static var defaultValue: AnswerContext? { nil } }

extension EnvironmentValues {
    var answer: AnswerContext? {
        get { self[AnswerContextKey.self] }
        set { self[AnswerContextKey.self] = newValue }
    }
}

/// Which artifacts a conversation has and which of them are versions of one another, for the panel. Kept beside the
/// conversation, from its finished answers: while an answer is written nothing here changes, so the window is not drawn
/// again for it. An artifact the person opens meanwhile is there at once.
@MainActor @Observable
final class ArtifactLibrary {
    static let shared = ArtifactLibrary(registry: .shared, panel: .shared)

    /// One artifact in one answer.
    struct Version: Hashable {
        var message: UUID
        var block: Int
        var id: String { "\(message.uuidString)/\(block)" }
    }

    struct Entry: Equatable, Identifiable {
        /// The first version's: it stays when a later answer adds one.
        var id: String { versions[0].id }
        var conversation: String
        var title: String
        var symbol: String
        var versions: [Version]
    }

    private(set) var entries: [String: [Entry]] = [:]
    /// The version chosen in the panel; the latest where nothing was chosen.
    private var chosen: [String: Version] = [:]
    @ObservationIgnored private var read: [UUID: (message: ChatMessage, items: [AnswerArtifact])] = [:]
    @ObservationIgnored private var tables: [String: TableState] = [:]
    @ObservationIgnored private let registry: ArtifactRegistry
    @ObservationIgnored private let panel: SidePanelModel

    init(registry: ArtifactRegistry, panel: SidePanelModel) { self.registry = registry; self.panel = panel }

    // MARK: Reading a conversation

    /// The artifacts as the conversation has them now. `opened`: an artifact in the answer that is still being written.
    func refresh(_ conversation: Conversation?, in chat: ChatModel, opened: Version? = nil) {
        guard let conversation else { return }
        let live = chat.isAnswering && chat.answeringID == conversation.id ? conversation.messages.last?.id : nil
        // Opened earlier in the answer that is still being written: it stays.
        let opened = opened ?? entries[conversation.id]?.compactMap(\.versions.last).first { $0.message == live }
        let answers = conversation.messages.filter { $0.role == .assistant && ($0.id != live || opened?.message == $0.id) }
        let items = answers.map { items(of: $0, live: $0.id == live) }
        // The person may have renamed a draft: which ones belong together is told by how they were made.
        let made = zip(answers, items).map { answer, items in
            items.map { item in
                guard let edit = answer.drafts?.first(where: { $0.block == item.block }) else { return item }
                return AnswerArtifact.all(in: [.artifact(Artifact(kind: .draft, source: edit.source, complete: true))])[0]
            }
        }
        let fresh = AnswerArtifact.versions(made).compactMap { places -> Entry? in
            let versions = places.map { Version(message: answers[$0.answer].id, block: items[$0.answer][$0.item].block) }
            // Of an unfinished answer only what was opened: the rest may still turn into something else.
            if answers[places.last!.answer].id == live, versions.last != opened { return nil }
            let latest = items[places.last!.answer][places.last!.item]
            return Entry(conversation: conversation.id, title: Self.title(latest), symbol: Self.symbol(latest.content), versions: versions)
        }
        let old = entries[conversation.id] ?? []
        guard fresh != old || fresh.contains(where: { registry.item($0.id) == nil }) else { return }
        entries[conversation.id] = fresh
        // Something newer is there: that is what the person waits for, also when they looked at an older one.
        for entry in fresh where (old.first { $0.id == entry.id }?.versions.count ?? .max) < entry.versions.count { chosen[entry.id] = nil }
        for entry in old where !fresh.contains(where: { $0.id == entry.id }) {
            // Opened while it was written, it turned out to be the next version of an earlier one: the panel follows.
            if panel.artifactID == entry.id, let now = fresh.first(where: { $0.versions.contains(entry.versions.last!) }) {
                register(now, chat: chat)
                panel.replace(entry.id, with: now.id)
            }
            registry.remove(entry.id)
        }
        for entry in fresh {
            let known = registry.item(entry.id)
            if known?.title != entry.title || known?.symbol != entry.symbol || known?.conversation != entry.conversation { register(entry, chat: chat) }
        }
    }

    private func register(_ entry: Entry, chat: ChatModel) {
        registry.register(PanelArtifact(id: entry.id, title: entry.title, symbol: entry.symbol, conversation: entry.conversation) { [id = entry.id, conversation = entry.conversation] in
            AnyView(ArtifactWorkspace(chat: chat, library: self, conversation: conversation, id: id))
        })
    }

    /// What is finished in an answer. Half a drawing, or the table a stopped answer broke off in, is no artifact, except while
    /// it is still being written.
    private func items(of message: ChatMessage, live: Bool = false) -> [AnswerArtifact] {
        if !live, let known = read[message.id], known.message.text == message.text, known.message.stopped == message.stopped, known.message.error == message.error { return known.items }
        // Most answers are words only.
        guard message.text.contains("|") || message.text.contains("```") else { return [] }
        let blocks = MarkdownBlock.parse(message.text), brokeOff = message.stopped == true || message.error != nil
        let items = AnswerArtifact.all(in: blocks).filter { item in
            switch item.content {
            case .picture(let artifact): live || (artifact.complete && (artifact.kind != .chart || ChartSpec(json: artifact.source) != nil))
            case .draft(let artifact): live || artifact.complete
            case .table: live || !brokeOff || item.block < blocks.count - 1
            }
        }
        if !live { read[message.id] = (message, items) }
        return items
    }

    // MARK: The panel

    /// Opens the panel, large, on this artifact of an answer.
    func open(_ version: Version, in chat: ChatModel) {
        guard let conversation = chat.conversations.first(where: { $0.messages.contains { $0.id == version.message } }) else { return }
        refresh(conversation, in: chat, opened: version)
        guard let entry = entries[conversation.id]?.first(where: { $0.versions.contains(version) }) else { return }
        choose(version, in: entry)
        panel.show(.artifact(entry.id), enlarged: true)
    }

    func entry(_ id: String, in conversation: String) -> Entry? { entries[conversation]?.first { $0.id == id } }

    /// The version to show: the chosen one, else the latest, also when a new one arrives.
    func shown(_ entry: Entry) -> Version { chosen[entry.id].flatMap { entry.versions.contains($0) ? $0 : nil } ?? entry.versions.last! }

    func choose(_ version: Version, in entry: Entry) { chosen[entry.id] = version == entry.versions.last ? nil : version }

    /// How a table was left, the same in the answer and in the panel.
    func table(_ version: Version) -> TableState {
        if let state = tables[version.id] { return state }
        let state = TableState()
        tables[version.id] = state
        return state
    }

    // MARK: Names

    /// What this artifact calls itself: a file made from it is named so.
    func title(_ version: Version, in chat: ChatModel) -> String {
        guard let message = chat.conversations.lazy.compactMap({ $0.messages.first { $0.id == version.message } }).first,
              let item = items(of: message).first(where: { $0.block == version.block }) else { return T("Table", table: "Artifacts") }
        return Self.title(item)
    }

    static func title(_ item: AnswerArtifact) -> String {
        guard item.title.isEmpty else { return item.title }
        switch item.content {
        case .table(let header, _):
            // Its first columns tell two tables apart.
            let columns = header.map(InlineText.plain).filter { !$0.isEmpty }.prefix(3).joined(separator: ", ")
            return columns.isEmpty ? T("Table", table: "Artifacts") : columns
        case .draft: return T("Draft", table: "Artifacts")
        case .picture(let artifact):
            return switch artifact.kind {
            case .chart: T("Chart", table: "Artifacts")
            case .html: T("Page", table: "Artifacts")
            default: T("Drawing", table: "Artifacts")
            }
        }
    }

    static func symbol(_ content: AnswerArtifact.Content) -> String {
        switch content {
        case .table: "tablecells"
        case .draft: "square.and.pencil"
        case .picture(let artifact): artifact.kind == .chart ? "chart.bar" : artifact.kind == .svg ? "scribble.variable" : "macwindow"
        }
    }
}

extension View {
    /// Keeps the panel's artifacts in step with the conversation on screen, and asks before an answer the person worked on goes.
    func worksWithAnswers(of chat: ChatModel) -> some View {
        confirmationDialog(T("Ask again?", table: "Artifacts"), isPresented: Binding(get: { chat.retryQuestion != nil }, set: { if !$0 { chat.retryQuestion = nil } }),
                           presenting: chat.retryQuestion) { _ in
            Button(T("Ask Again", table: "App"), role: .destructive) { chat.confirmRetry() }
            Button(T("Cancel", table: "App"), role: .cancel) {}
        } message: { question in
            let language = Locale(identifier: Bundle.module.preferredLocalizations.first ?? "en")
            Text(T("The new answer takes the place of this one. You lose %@.", table: "Artifacts", question.loses.formatted(.list(type: .and).locale(language))))
        }
        .onChange(of: chat.currentID, initial: true) { ArtifactLibrary.shared.refresh(chat.current, in: chat) }
            .onChange(of: chat.answeringID) { ArtifactLibrary.shared.refresh(chat.current, in: chat) }
            .onChange(of: chat.current?.messages.count) { if !chat.isAnsweringHere { ArtifactLibrary.shared.refresh(chat.current, in: chat) } }
    }
}
