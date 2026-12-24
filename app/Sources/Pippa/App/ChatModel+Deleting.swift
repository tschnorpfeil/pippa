import AppKit
import PippaCore

/// Deleting conversations, one or several, and Undo: everything they had comes back, on disk (`ConversationStore`) and
/// here (the draft, what waited to be sent, a parked review, notes for Pi, results in the panel). Only a page open in
/// Pippa's browser closes for good. Each deletion has its own Undo and its own ten minutes, also across a restart.
extension ChatModel {
    struct Deletion: Identifiable {
        struct Kept {
            var conversation: Conversation
            var draft: SavedDraft?
            var isDraft = false
            var undone: [String]?
            var reviews: [ShareDraft] = []
            var artifacts: [PanelArtifact] = []
            var unseen = false
        }
        /// What ⌘Z belongs to: one for each deletion, so undoing one leaves the other's in place.
        final class Step {}
        let step = Step()
        var id = UUID()
        var kept: [Kept] = []
        /// The conversation that was open, to open it again.
        var current: String?
        /// Their Pi sessions are moved once no Pi holds them.
        var moving: Task<Void, Never>?
        var expiry: Task<Void, Never>?
    }

    /// How long Undo works; then the conversations go to the Trash.
    static let undoDeletionFor: TimeInterval = 600

    /// The conversation Pippa is answering in stays.
    func canDelete(_ id: String) -> Bool { !(isAnswering && answeringID == id) }

    func delete(_ id: String) { delete([id]) }

    func delete(_ ids: Set<String>) {
        var ids = ids.filter { id in canDelete(id) && conversations.contains { $0.id == id } }
        guard !ids.isEmpty else { return }
        deletionProblem = nil
        // A deleted conversation never sends what waited in it (the words go back into its draft), and no PDF writes into it.
        for id in ids where queuedSends[id] != nil { cancelQueued(in: id) }
        if let making = pdfConversationID, ids.contains(making) { stopPDF() }
        var deletion = Deletion()
        let batch = deletion.id
        if !showsSample {
            // First on disk: what cannot be moved away is not deleted, or it would be back after a restart.
            let left = store.hold(ids.sorted(), as: batch)
            if !left.isEmpty {
                ids.subtract(left)
                deletionProblem = left.count == 1 ? T("The conversation couldn’t be deleted. Check that this Mac has free space, then try again.", table: "Composer")
                    : T("%lld conversations couldn’t be deleted. Check that this Mac has free space, then try again.", table: "Composer", left.count)
            }
            guard !ids.isEmpty else { return }
        }
        let wasOpen = currentID.flatMap { ids.contains($0) ? $0 : nil }
        if let done = lastCompletedPDF?.conversationID, ids.contains(done) { forgetCompletedPDF() }
        if let wasOpen {
            if VoiceInputModel.shared.isActive { VoiceInputModel.shared.stopForImmediateAction() }
            if !composer.isEmpty || problem != nil { drafts[wasOpen] = SavedDraft(input: composer, problem: problem) }
            currentID = nil; composer = ShareComposer(); frontApp = nil; problem = nil
        }
        deletion.current = wasOpen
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
        if !showsSample {
            let list = ids.sorted()
            deletion.moving = Task {
                for id in list { await PiSession.shared.release(id) }
                store.holdSessions(list, as: batch)
            }
        }
        offerUndo(deletion, for: Self.undoDeletionFor)
    }

    private func offerUndo(_ deletion: Deletion, for seconds: TimeInterval) {
        var deletion = deletion
        let batch = deletion.id
        deletion.expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.finishDeletion(batch) }
        }
        deletions.append(deletion)
        // ⌘Z in the window, in turn with what was typed since. A step of its own: the window would make one of all that
        // is registered between two events, and at launch that is every deletion offered again.
        guard let undo = undoManager() else { return }
        let byEvent = undo.groupsByEvent
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        undo.registerUndo(withTarget: deletion.step) { [weak self] _ in
            MainActor.assumeIsolated { self?.undoDeletion(batch) }
        }
        undo.setActionName(T("Delete", table: "App"))
        undo.endUndoGrouping()
        undo.groupsByEvent = byEvent
    }

    /// Brings back the last deletion, or the one named.
    func undoDeletion(_ id: UUID? = nil) {
        guard let index = id.map({ id in deletions.firstIndex { $0.id == id } }) ?? deletions.indices.last else { return }
        let deletion = deletions.remove(at: index)
        deletion.expiry?.cancel()
        undoManager()?.removeAllActions(withTarget: deletion.step)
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

    /// At launch: what was deleted shortly before Pippa quit or crashed can still come back, for the rest of its time.
    func offerEarlierDeletions() async {
        let store = store, limit = Self.undoDeletionFor
        let earlier = await Task.detached { store.heldEarlier(limit: limit) }.value
        let since = deletions
        deletions = []
        for held in earlier { offerUndo(Deletion(id: held.batch, kept: held.conversations.map { .init(conversation: $0) }), for: limit - held.age) }
        deletions += since
    }

    private func finishDeletion(_ id: UUID) {
        guard let index = deletions.firstIndex(where: { $0.id == id }) else { return }
        let deletion = deletions.remove(at: index)
        undoManager()?.removeAllActions(withTarget: deletion.step)
        guard !showsSample else { return }
        Task {
            await deletion.moving?.value
            store.discard(id)
        }
    }
}
