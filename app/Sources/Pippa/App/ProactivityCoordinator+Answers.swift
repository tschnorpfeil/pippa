import AppKit
import PippaCore

/// What the person does with something Pippa prepared: open it, done, later, not again, and take it back.
extension ProactivityCoordinator {
    /// One answer, for as long as it can be taken back.
    struct Answer: Identifiable {
        let id = UUID()
        /// As it was before.
        let matter: ProactiveMatter
        /// What the store needs to undo it; `nil` when the store did not take the answer.
        let saved: Task<MatterUndo?, Never>
    }

    /// "Open in Chat": starts a clean conversation with the prepared question and files, marks the notice
    /// resolved via `PersonAction`, and optionally auto-sends if requested and Pippa is ready.
    func openInChat(_ matter: ProactiveMatter, autoSend: Bool = false, surface: PersonAction.Surface = .island) {
        openInChat(matter, promptOverride: matter.preparedPrompt, autoSend: autoSend, surface: surface)
    }

    /// Opens `matter` in Chat with a focused prompt (e.g. "Explain simply" or "Find deadlines" on a watched file).
    func openInChat(_ matter: ProactiveMatter, promptOverride: String, autoSend: Bool = true, surface: PersonAction.Surface = .panel) {
        Island.shared.close()
        dismissDesk()
        let chat = ChatModel.shared
        chat.newConversation()
        ChatWindow.shared.show()
        let files = matter.preparedFiles.map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        if files.isEmpty, let gone = matter.preparedFiles.first {
            // The question is about a file that was moved or deleted: say so instead of asking about nothing. It stays in For You.
            chat.problem = T("“%@” is no longer where Pippa found it.", table: "Today", URL(fileURLWithPath: gone).lastPathComponent)
            return
        }
        chat.attachments = files
        chat.frontApp = nil
        chat.suggest(promptOverride)
        apply(.resolve(surface: surface), to: matter)
        if autoSend && SetupModel.shared.canAnswer && !chat.isAnswering {
            chat.send()
        }
    }

    /// The prepared document itself, in its own app. The item stays in For You.
    func openFile(of id: UUID) {
        guard let path = openMatters.first(where: { $0.id == id })?.preparedFiles.first else { return }
        let url = URL(fileURLWithPath: path)
        if !openURL(url) { ChatModel.shared.problem = T("“%@” is no longer where Pippa found it.", table: "Today", url.lastPathComponent) }
    }

    /// Returns the owning routine for `matter`, if one exists in the loaded routine list.
    func ownerRoutine(for matter: ProactiveMatter) -> ProactiveRoutine? {
        resolveOwner(for: matter, in: routines)
    }

    @discardableResult
    func markDone(_ matter: ProactiveMatter, surface: PersonAction.Surface = .island) -> Answer {
        apply(.resolve(surface: surface), to: matter)
    }

    @discardableResult
    func dismissMatter(_ matter: ProactiveMatter, surface: PersonAction.Surface = .panel) -> Answer {
        apply(.dismiss(surface: surface), to: matter)
    }

    func snooze(_ matter: ProactiveMatter, hours: Int = 3, surface: PersonAction.Surface = .island) {
        snooze(matter, until: Date().addingTimeInterval(TimeInterval(max(1, hours)) * 3600), surface: surface)
    }

    @discardableResult
    func snooze(_ matter: ProactiveMatter, until date: Date, surface: PersonAction.Surface = .panel) -> Answer {
        apply(.snooze(until: date, surface: surface), to: matter)
    }

    func muteKind(_ kind: ProactiveMatterKind, dismissing matter: ProactiveMatter, surface: PersonAction.Surface = .island) {
        update { $0.mute(kind) }
        apply(.dismiss(surface: surface), to: matter)
    }

    /// Puts the matter back as it was, at once on the desk and then in the store. What happened to it since stays: a new
    /// version of the document, another answer.
    func takeBack(_ answer: Answer) {
        show(openMatters.filter { $0.id != answer.matter.id } + snoozedMatters.filter { $0.id != answer.matter.id } + [answer.matter])
        guard !isSnapshotMode else { return }
        trackTask { [weak self] in
            guard let self, let undo = await answer.saved.value, let store = await self.ensureMatterStore() else { return }
            if (try? await store.undo(undo)) == nil { DiagnosticsLog.shared.event("proaktiv-aktion-fehler", [:]) }
            await self.refreshPublishedState()
            self.scheduleNextRoutineTimer()
        }
    }

    /// "Try Again" after the store could not be read.
    func readAgain() { trackTask { [weak self] in await self?.refreshPublishedState() } }

    @discardableResult
    private func apply(_ action: PersonAction, to matter: ProactiveMatter) -> Answer {
        clearNudge(matter)
        var rest = (openMatters + snoozedMatters).filter { $0.id != matter.id }
        if case .snooze(let until) = action.intent, until > Date() {
            var updated = matter
            updated.state = .snoozed
            updated.snoozedUntil = until
            updated.updatedAt = action.actedAt
            rest.append(updated)
        }
        show(rest)
        guard !isSnapshotMode else { return Answer(matter: matter, saved: Task { nil }) }
        let saved = Task { [weak self] () -> MatterUndo? in
            guard let self, let store = await self.ensureMatterStore() else { return nil }
            do { return try await store.applyUndoable(action, to: matter.id) }
            catch { DiagnosticsLog.shared.event("proaktiv-aktion-fehler", [:]); return nil }
        }
        trackTask { [weak self] in
            _ = await saved.value
            await self?.refreshPublishedState()
            self?.scheduleNextRoutineTimer()
        }
        return Answer(matter: matter, saved: saved)
    }
}
