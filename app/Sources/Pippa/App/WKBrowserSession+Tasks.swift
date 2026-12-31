import Foundation
import PippaCore

/// The tab of one task in the background (`TaskEngine`): a tab like any other in the same pool, with the task's own turns and
/// yeses. The chat's never count here and the task's never there. It stays while the task runs or waits, and never opens the panel.
@MainActor
final class TaskTab: BrowserOperating {
    let key: String
    private let turns: PippaMCPTurns, approvals: PippaMCPBrowserApprovals
    private weak var session: WKBrowserSession?
    /// Stopped, or replaced by the task's next turn.
    fileprivate var isOver = false

    fileprivate init(key: String, turns: PippaMCPTurns, approvals: PippaMCPBrowserApprovals, session: WKBrowserSession) {
        self.key = key; self.turns = turns; self.approvals = approvals; self.session = session
    }

    private var turn: PippaMCPTurn? { isOver ? nil : turns.active.flatMap { $0.writes.snapshot.cancelled ? nil : $0 } }

    /// Where a page of this tab may go: where the person said yes to. Anywhere else becomes the task's question after the step.
    /// While no turn runs only a sign-in goes on, in the person's hands.
    func mayGo(to url: URL, personsStep: Bool) -> Bool {
        guard let turn else { return personsStep }
        guard !approvals.refuses(url, turn: turn.id) else { return false }
        guard approvals.needsCard(for: url, turn: turn.id) else { return true }
        approvals.wants(url)
        return false
    }

    func currentSnapshot() async -> BrowserSnapshot? { await session?.currentSnapshot(conversation: key) }
    func currentSnapshot(conversation: String?) async -> BrowserSnapshot? { await currentSnapshot() }
    func perform(_ action: BrowserAction) async throws -> BrowserSnapshot? {
        // Looked at in the same moment the step begins: after Stop none begins, and none brings the tab back.
        guard turn != nil, let session else { throw BrowserError.takenOver }
        if case .open = action, !session.hasRoom(for: key) { throw BrowserError.noRoom }
        return try await session.perform(action, conversation: key)
    }
    func perform(_ action: BrowserAction, conversation: String?) async throws -> BrowserSnapshot? { try await perform(action) }
    func hand(conversation: String?, answered: Bool) async -> BrowserHand { await session?.hand(conversation: key, answered: answered) ?? .pippas }
    func hasRoom(conversation: String?) async -> Bool { session?.hasRoom(for: key) ?? true }
    nonisolated func halt(conversation: String?) {
        if Thread.isMainThread { MainActor.assumeIsolated { session?.halt(conversation: key) } } else { Task { @MainActor in session?.halt(conversation: key) } }
    }
}

extension WKBrowserSession {
    /// Tasks with a page at a time. With the chat's page that is what the pool holds (`maxActiveWebViews`).
    static let maxTaskTabs = 2

    func isTask(_ tab: Tab) -> Bool { taskTabs[tab.key] != nil }
    func isInSight(_ tab: Tab) -> Bool { isOpen && displayedKey == tab.key }

    func hasRoom(for key: String) -> Bool {
        taskTabs.keys.count { $0 != key && tabs[$0]?.hasContent == true } < Self.maxTaskTabs
    }

    /// The task's tab for a turn, or for the person to look at while it waits. The page in it stays as it is.
    @discardableResult
    func openTask(_ key: String, turns: PippaMCPTurns, approvals: PippaMCPBrowserApprovals) -> TaskTab {
        taskTabs[key]?.isOver = true
        let task = TaskTab(key: key, turns: turns, approvals: approvals, session: self)
        taskTabs[key] = task
        tabs[key]?.handoffMessage = nil
        tabs[key]?.setOff = []
        publish()
        return task
    }

    /// The turn is over, the task is not: the page waits with it.
    func restTask(_ key: String) { if let tab = tabs[key] { endWork(in: tab) } }

    /// Stop: at once and for good. The page goes with everything it was doing.
    func stopTask(_ key: String) {
        guard let task = taskTabs.removeValue(forKey: key) else { return }
        task.isOver = true
        guard let tab = tabs[key] else { return }
        halt(tab)
        forgetConversation(key)
    }

    /// The task is done. A page the person is looking at stays theirs, as any other tab.
    func leaveTask(_ key: String) {
        guard isOpen, displayedKey == key, let tab = tabs[key], tab.hasContent else { return stopTask(key) }
        taskTabs.removeValue(forKey: key)?.isOver = true
        tab.handoffMessage = nil
        endWork(in: tab)
        publish()
    }

    /// The person wants to see the task's page. After a restart its address is loaded again, nothing else.
    func showTask(_ key: String, page: URL?, handoff: String?) async {
        guard isTask(tab(for: key)) else { return }
        selectConversation(key, autoRestore: false)
        isOpen = true
        let tab = tab(for: key)
        if let handoff { showHandoff(handoff, conversation: key) }
        if tab.webView == nil, let page = tab.lastURL ?? page { await loadManually(page, in: tab) }
    }
}
