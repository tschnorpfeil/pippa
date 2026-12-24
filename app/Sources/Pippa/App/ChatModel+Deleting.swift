import AppKit
import PippaCore

/// Deleting conversations, one or several, and Undo: everything they had comes back, on disk (`ConversationStore`) and
/// here (the draft, what waited to be sent, a parked review, notes for Pi, results in the panel). Only a page open in
/// Pippa's browser closes for good.
extension ChatModel {
    struct Deletion: Identifiable {
        struct Kept {
            var conversation: Conversation
            var draft: SavedDraft?
            var isDraft: Bool
            var undone: [String]?
            var reviews: [ShareDraft]
            var artifacts: [PanelArtifact]
            var unseen: Bool
        }
        let id = UUID()
        var kept: [Kept]
        /// The conversation that was open, to open it again.
        var current: String?
        /// Their Pi sessions are moved once no Pi holds them.
        var moving: Task<Void, Never>?
        var expiry: Task<Void, Never>?
    }

    /// How long Undo works; then the conversations go to the Trash.
    static let undoDeletionFor: Duration = .seconds(600)

    /// The conversation Pippa is answering in stays.
    func canDelete(_ id: String) -> Bool { !(isAnswering && answeringID == id) }

    func delete(_ id: String) { delete([id]) }

    func delete(_ ids: Set<String>) {
        let ids = ids.filter { id in canDelete(id) && conversations.contains { $0.id == id } }
        guard !ids.isEmpty else { return }
        let wasOpen = currentID.flatMap { ids.contains($0) ? $0 : nil }
        // A deleted conversation never sends what waited in it (the words go back into its draft), and no PDF writes into it.
        for id in ids where queuedSends[id] != nil { cancelQueued(in: id) }
        if let making = pdfConversationID, ids.contains(making) { stopPDF() }
        if let done = lastCompletedPDF?.conversationID, ids.contains(done) { forgetCompletedPDF() }
        if let wasOpen {
            if VoiceInputModel.shared.isActive { VoiceInputModel.shared.stopForImmediateAction() }
            if !composer.isEmpty || problem != nil { drafts[wasOpen] = SavedDraft(input: composer, problem: problem) }
            currentID = nil; composer = ShareComposer(); frontApp = nil; problem = nil
        }
        var deletion = Deletion(kept: [], current: wasOpen)
        for conversation in conversations where ids.contains(conversation.id) {
            let id = conversation.id
            cancelTitleRefinement(for: id)
            deletion.kept.append(.init(conversation: conversation, draft: drafts.removeValue(forKey: id), isDraft: draftRows.remove(id) != nil,
                                       undone: undoneNotes.removeValue(forKey: id), reviews: desk.take(id),
                                       artifacts: ArtifactRegistry.shared.items.filter { $0.conversation == id }, unseen: unseenIDs.contains(id)))
            markSeen(id)
            WKBrowserSession.shared.forgetConversation(id)
            ArtifactRegistry.shared.forgetConversation(id)
        }
        conversations.removeAll { ids.contains($0.id) }
        let list = ids.sorted(), batch = deletion.id
        if !showsSample {
            store.hold(list, as: batch)
            deletion.moving = Task {
                for id in list { await PiSession.shared.release(id) }
                store.holdSessions(list, as: batch)
            }
        }
        deletion.expiry = Task { [weak self] in
            try? await Task.sleep(for: Self.undoDeletionFor)
            if !Task.isCancelled { self?.finishDeletion(batch) }
        }
        deletions.append(deletion)
        // ⌘Z in the window, in turn with what was typed since.
        ChatWindow.shared.undoManager?.registerUndo(withTarget: self) { chat in
            MainActor.assumeIsolated { chat.undoDeletion(batch) }
        }
        ChatWindow.shared.undoManager?.setActionName(T("Delete", table: "App"))
    }

    /// Brings back the last deletion, or the one named.
    func undoDeletion(_ id: UUID? = nil) {
        guard let index = id.map({ id in deletions.firstIndex { $0.id == id } }) ?? deletions.indices.last else { return }
        let deletion = deletions.remove(at: index)
        deletion.expiry?.cancel()
        ChatWindow.shared.undoManager?.removeAllActions(withTarget: self)
        let back = deletion.kept.map(\.conversation).filter { kept in !conversations.contains { $0.id == kept.id } }
        for kept in deletion.kept {
            let id = kept.conversation.id
            if let draft = kept.draft { drafts[id] = draft }
            if kept.isDraft { draftRows.insert(id) }
            undoneNotes[id] = kept.undone
            desk.put(back: kept.reviews)
            kept.artifacts.forEach(ArtifactRegistry.shared.register)
        }
        conversations = (conversations + back).sorted { $0.updated > $1.updated }
        markUnseen(deletion.kept.filter(\.unseen).map(\.conversation.id))
        // Back to it, unless the person writes something elsewhere by now.
        if let open = deletion.current, currentID == nil, composer.isEmpty { select(open) }
        guard !showsSample else { return }
        restoring = Task { [earlier = restoring] in
            await earlier?.value
            await deletion.moving?.value
            if await store.restore(deletion.id) { return }
            // The file could not be moved back: what the window holds is written anew.
            for conversation in back { save(conversation.id) }
        }
    }

    private func finishDeletion(_ id: UUID) {
        guard let index = deletions.firstIndex(where: { $0.id == id }) else { return }
        let deletion = deletions.remove(at: index)
        guard !showsSample else { return }
        Task {
            await deletion.moving?.value
            store.discard(id)
        }
    }
}
