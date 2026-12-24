import Foundation
import PippaCore

/// One conversation a search found, with the words where they are.
struct ConversationMatch: Identifiable, Equatable {
    var id: String
    /// The message to open; `nil` when only the title has the words.
    var message: Int?
    var passage: SearchPassage?
    var score: Double
}

/// Keeps the search index (`ConversationSearch`) at what the window shows and asks it, away from the main thread. The
/// sidebar and ⌘K share one.
@MainActor
final class ConversationIndex {
    static let shared = ConversationIndex()
    private let search = ConversationSearch()
    /// What the index has of each conversation: enough to notice a change without reading the texts.
    private struct Known: Equatable { var title: String, messages: Int, last: Int, updated: Date }
    private var known: [String: Known] = [:]
    private var syncing: Task<Void, Never>?

    /// The best `limit` conversations, best first, and how many there are.
    func matches(_ text: String, in conversations: [Conversation], limit: Int) async -> (matches: [ConversationMatch], total: Int) {
        let query = SearchQuery(text)
        guard !query.isEmpty else { return ([], 0) }
        await sync(conversations)
        let found = await search.hits(for: query, limit: limit)
        guard !Task.isCancelled else { return ([], 0) }
        let wanted = Set(found.hits.map(\.id))
        let here = Dictionary(conversations.lazy.filter { wanted.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return (await Self.passages(found.hits, text, here), found.total)
    }

    /// Sends what is new or changed; the first time everything, in portions a search can go in between.
    func sync(_ conversations: [Conversation]) async {
        var changed: [Conversation] = [], ids = Set<String>()
        ids.reserveCapacity(conversations.count)
        for conversation in conversations {
            ids.insert(conversation.id)
            let now = Known(title: conversation.title, messages: conversation.messages.count,
                            last: conversation.messages.last?.text.utf8.count ?? 0, updated: conversation.updated)
            if known[conversation.id] != now { known[conversation.id] = now; changed.append(conversation) }
        }
        let gone = known.keys.filter { !ids.contains($0) }
        for id in gone { known[id] = nil }
        if !changed.isEmpty || !gone.isEmpty {
            let search = search, earlier = syncing
            syncing = Task.detached(priority: .userInitiated) { [changed] in
                await earlier?.value
                await search.remove(gone)
                for start in stride(from: 0, to: changed.count, by: 100) {
                    await search.update(changed[start..<min(start + 100, changed.count)].map(Self.searchable))
                }
            }
        }
        await syncing?.value
    }

    /// A message with the names of its files, so "Rechnung-Oktober.pdf" is found as well.
    nonisolated static func text(_ message: ChatMessage) -> String {
        let files = message.files.map { ($0 as NSString).lastPathComponent }
            + (message.sources ?? []).filter { $0.kind == .file }.map(\.name)
        return files.isEmpty ? message.text : message.text + "\n" + files.joined(separator: " · ")
    }

    nonisolated private static func searchable(_ conversation: Conversation) -> SearchableConversation {
        SearchableConversation(id: conversation.id, title: conversation.title, updated: conversation.updated,
                               messages: conversation.messages.map(text))
    }

    nonisolated private static func passages(_ hits: [ConversationHit], _ query: String, _ conversations: [String: Conversation]) async -> [ConversationMatch] {
        hits.map { hit in
            let message = hit.message.flatMap { index in
                conversations[hit.id].flatMap { $0.messages.indices.contains(index) ? $0.messages[index] : nil }
            }
            return ConversationMatch(id: hit.id, message: hit.message, passage: message.flatMap { SearchPassage.find(query, in: text($0)) },
                                     score: hit.score)
        }
    }
}
