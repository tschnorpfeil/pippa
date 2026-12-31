import PiRPC
import PippaCore
import SwiftUI

/// The tasks in For You: what needs an answer, what runs, what waits and what is done, each with what Pippa changed. It
/// shows and changes the same records as the words in the chat (`TaskStore`).
struct TasksView: View {
    @ObservedObject var chat: ChatModel
    @ObservedObject var engine: TaskEngine

    private func group(_ states: Set<TaskRun.State>) -> [TaskOverview] { engine.overviews.filter { $0.latest.map { states.contains($0.state) } ?? false } }
    private var unseen: [UUID] { engine.overviews.compactMap(\.latest).filter { !$0.seen }.map(\.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            if engine.store == nil {
                Text(T("Your tasks can’t be opened right now. Quit Pippa and open her again.", table: "Tasks")).font(Typo.callout).foregroundStyle(Theme.need)
            } else if engine.overviews.isEmpty {
                VStack(alignment: .leading, spacing: Space.m) {
                    Text(T("Give Pippa something to finish while you do something else.", table: "Tasks")).font(Typo.headline).foregroundStyle(Theme.ink)
                    Text(T("Just say it in the chat, for example: “Go through the invoices in Downloads in the background and list what is still open.” She works on it on her own, asks here when she needs you, and goes on after a restart.", table: "Tasks"))
                        .font(Typo.callout).foregroundStyle(Theme.ink2).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                }
            }
            section(T("Needs you", table: "Tasks"), group([.needsYou]))
            section(T("In progress", table: "Tasks"), group([.working, .queued, .waiting]))
            section(T("Finished", table: "Tasks"), group([.done, .stopped]))
        }
        .task(id: unseen) { await engine.saw(unseen) }
    }

    @ViewBuilder private func section(_ title: String, _ items: [TaskOverview]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: Space.l) {
                Text(title).font(Typo.headline).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
                ForEach(items) { item in
                    if let run = item.latest { TaskCard(task: item.task, run: run, doing: engine.doing[run.id], chat: chat, engine: engine).id(run.id) }
                }
            }
        }
    }
}

/// One task with its latest run.
private struct TaskCard: View {
    var task: PippaTask
    var run: TaskRun
    var doing: String?
    var chat: ChatModel
    var engine: TaskEngine
    private let openState = State(initialValue: false)
    private let summaryState = State<RunSummary?>(initialValue: nil)
    private let undoingState = State(initialValue: false)

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            HStack(alignment: .top, spacing: Space.ml) {
                mark.frame(width: 18, height: 18)
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(task.title).font(Typo.callout.weight(.medium)).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                    Text(status).font(Typo.footnote).foregroundStyle(run.state == .needsYou ? Theme.need : Theme.ink2).monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                    Text(facts).font(Typo.caption).foregroundStyle(Theme.ink3).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: Space.m)
                buttons
            }
            if openState.wrappedValue {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(task.goal).font(Typo.footnote).foregroundStyle(Theme.ink2).textSelection(.enabled)
                    if let done = task.doneWhen { Text(T("Done when: %@", table: "Tasks", done)).font(Typo.footnote).foregroundStyle(Theme.ink2).textSelection(.enabled) }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            if let question = run.question, run.state == .needsYou {
                QuestionCard(question: .init(id: question.id.uuidString, request: Self.request(question), conversationID: nil, asked: question.asked), handlesKeys: false) { response in
                    guard let reply = Self.reply(response, to: question) else { return }
                    Task { await engine.answer(run.id, question.id, reply) }
                }
                .id(question.id)
            }
            if let result = run.result { MarkdownText(text: result).fixedSize(horizontal: false, vertical: true) }
            if let summary = summaryState.wrappedValue, summary.changes > 0 || summary.unclear > 0 {
                RunReceiptRow(summary: summary, undoing: undoingState.wrappedValue, undo: run.state.isFinal ? { undo() } : nil)
            }
        }
        .padding(Space.card)
        .frame(maxWidth: .infinity, alignment: .leading)
        .raised(Radius.card)
        .contextMenu { menu }
        .task(id: run.updated) { summaryState.wrappedValue = await PippaMCPService.runSummary(run.id) }
    }

    @ViewBuilder private var mark: some View {
        switch run.state {
        case .working: SpinRing(size: 14, lineWidth: 1.6).accessibilityHidden(true)
        case .queued, .waiting: Image(systemName: "clock").foregroundStyle(Theme.ink3).accessibilityHidden(true)
        case .needsYou: Image(systemName: "questionmark.circle.fill").foregroundStyle(Theme.need).accessibilityHidden(true)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.ok).accessibilityHidden(true)
        case .stopped: Image(systemName: "stop.circle").foregroundStyle(Theme.ink3).accessibilityHidden(true)
        }
    }

    private var status: String {
        switch run.state {
        case .working: doing ?? T("Working…", table: "Tasks")
        case .queued: T("Starts as soon as the AI is free", table: "Tasks")
        case .waiting: run.wake.map { T("Its AI can’t be reached. Next try at %@", table: "Tasks", $0.formatted(date: .omitted, time: .shortened)) } ?? ""
        case .needsYou: T("Waits for your answer", table: "Tasks")
        case .done: T("Done · %@", table: "Tasks", RoutineUI.relative(run.ended ?? run.updated))
        case .stopped: T("Stopped · %@", table: "Tasks", RoutineUI.relative(run.ended ?? run.updated))
        }
    }

    /// Which AI it stays with and what it may do.
    private var facts: String {
        let ai = switch task.ai {
        case .thisMac: T("AI on this Mac", table: "Tasks")
        case .online(let destination, _, _): destination.label
        }
        return ai + " · " + (task.mayChange ? T("May change what can be undone", table: "Tasks") : T("Only reads", table: "Tasks"))
    }

    @ViewBuilder private var buttons: some View {
        HStack(spacing: Space.s) {
            if run.state == .waiting { ActionPill(title: T("Try Now", table: "Tasks")) { Task { await engine.hurry(run.id) } } }
            if run.state == .done { ActionPill(title: T("Continue in Chat", table: "Tasks")) { chat.open(task, run) } }
            if !run.state.isFinal { ActionPill(title: T("Stop", table: "Tasks")) { Task { try? await engine.stop(task.id) } } }
            Menu { menu } label: { Image(systemName: "ellipsis").font(Typo.caption.weight(.semibold)).frame(width: 22, height: 22).contentShape(Rectangle()) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(T("More for %@", table: "Tasks", task.title))
        }
    }

    @ViewBuilder private var menu: some View {
        Button(openState.wrappedValue ? T("Hide What You Asked", table: "Tasks") : T("Show What You Asked", table: "Tasks")) { openState.wrappedValue.toggle() }
        Button(T("Delete Task", table: "Tasks"), role: .destructive) { Task { try? await engine.delete(task.id) } }
    }

    private func undo() {
        undoingState.wrappedValue = true
        Task {
            summaryState.wrappedValue = await PippaMCPService.undoRun(run.id).summary
            undoingState.wrappedValue = false
        }
    }

    static func request(_ question: TaskQuestion) -> PiUIRequest {
        // The mark for "in your own words" (`ApprovalChoices`).
        let options = question.takesText && !question.options.isEmpty ? question.options + ["Something else…"] : question.options
        return PiUIRequest(id: question.id.uuidString, method: question.isYesNo ? "confirm" : options.isEmpty ? "editor" : "select",
                           title: question.title, message: question.message, options: options,
                           lasting: question.lasting.flatMap(PiUIRequest.Lasting.init))
    }
    static func reply(_ response: PiUIResponse, to question: TaskQuestion) -> TaskAnswer.Reply? {
        switch response {
        case .confirmed(let yes): yes ? .yes : .no
        // "Try Again" is the only choice that is not an answer in words.
        case .value(let words): question.kind == .stuck && question.options.contains(words) ? .yes : .text(words)
        case .cancelled, .secret: nil
        }
    }
}
