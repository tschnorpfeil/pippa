import PiRPC
import PippaCore
import SwiftUI

/// The tasks in For You: what needs an answer, what runs, what waits and what is done, each with what Pippa changed. It
/// shows and changes the same records as the words in the chat (`TaskStore`).
struct TasksView: View {
    @ObservedObject var chat: ChatModel
    @ObservedObject var engine: TaskEngine
    @Environment(\.openTaskEditor) private var openEditor

    private var automatic: [TaskOverview] { engine.overviews.filter { $0.watch != nil } }
    /// Not what Pippa prepared without an AI: that stands in Today.
    private var finished: [TaskOverview] { group([.done, .stopped]).filter { $0.task.prepares == nil } }

    private func group(_ states: Set<TaskRun.State>) -> [TaskOverview] { engine.overviews.filter { $0.latest.map { states.contains($0.state) } ?? false } }
    private var unseen: [UUID] { engine.overviews.compactMap(\.latest).filter { !$0.seen }.map(\.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            if engine.store == nil {
                Text(T("Your tasks can’t be opened right now. Quit Pippa and open her again.", table: "Tasks")).font(Typo.callout).foregroundStyle(Theme.need)
            } else if engine.overviews.allSatisfy({ $0.task.prepares != nil }) {
                VStack(alignment: .leading, spacing: Space.m) {
                    Text(T("Give Pippa something to finish while you do something else.", table: "Tasks")).font(Typo.headline).foregroundStyle(Theme.ink)
                    Text(T("Just say it in the chat, for example: “Go through the invoices in Downloads in the background and list what is still open.” Or: “Tell me when my landlord writes.” She works on it on her own, asks here when she needs you, and goes on after a restart.", table: "Tasks"))
                        .font(Typo.callout).foregroundStyle(Theme.ink2).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                }
            }
            section(T("Needs you", table: "Tasks"), group([.needsYou]))
            section(T("In progress", table: "Tasks"), group([.working, .queued, .waiting]))
            if !automatic.isEmpty {
                VStack(alignment: .leading, spacing: Space.l) {
                    title(T("Starts by itself", table: "Tasks"))
                    VStack(spacing: 0) {
                        ForEach(automatic) { item in
                            if item.id != automatic.first?.id { SettingsDivider() }
                            AutomaticRow(item: item, engine: engine) { openEditor(.edit(item.task)) }
                        }
                    }
                    .raised(Radius.card)
                }
            }
            section(T("Finished", table: "Tasks"), finished)
            recipes
        }
        .task(id: unseen) { await engine.saw(unseen) }
    }

    @ViewBuilder private func section(_ title: String, _ items: [TaskOverview]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: Space.l) {
                self.title(title)
                ForEach(items) { item in
                    if let run = item.latest { TaskCard(task: item.task, run: run, earlier: item.runs.dropFirst().filter { $0.result != nil }, startsAgain: item.watch != nil, doing: engine.doing[run.id], chat: chat, engine: engine).id(run.id) }
                }
            }
        }
    }
}

/// What Pippa can do by herself right away, without an AI. One click, and it stands in the list above.
extension TasksView {
    private static var offers: [TaskForm] {
        func offer(_ prepares: TaskPrepared, _ title: String, _ source: TaskTrigger.Source, changes: Bool = false) -> TaskForm {
            TaskForm(PippaTask(title: title, goal: "", mayChange: false, ai: .thisMac, prepares: prepares, trigger: TaskTrigger(source: source, changes: changes, repeats: true)))
        }
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?.path ?? ""
        return [offer(.morning, T("Morning Overview", table: "Views"), .time(.daily(hour: 8, minute: 0))),
                offer(.evening, T("Evening Preview", table: "Views"), .time(.daily(hour: 18, minute: 0))),
                offer(.week, T("Weekly Reset", table: "Views"), .time(.weekly(weekdays: [1], hour: 18, minute: 0))),
                offer(.letters, T("Invoice & Letter Catcher", table: "Views"), .path(downloads)),
                offer(.news, T("Before Meetings", table: "Views"), .before(minutes: 30)),
                offer(.news, T("Calendar Changes", table: "Views"), .tool("calendar_read", arguments: #"{"days":14,"period":"next_days"}"#), changes: true),
                offer(.news, T("Due Reminders", table: "Views"), .tool("reminders_read", arguments: #"{"days":1}"#))]
    }

    @ViewBuilder private var recipes: some View {
        let there = engine.overviews.filter { $0.watch != nil }
        let open = Self.offers.filter { form in
            !there.contains { $0.task.prepares == form.prepares && (form.prepares != .news || $0.task.trigger?.source == form.task?.trigger?.source || $0.task.title == form.title) }
        }
        if engine.store != nil, !open.isEmpty {
            VStack(alignment: .leading, spacing: Space.l) {
                title(T("Turn on in one click", table: "Views"))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: Space.l)], spacing: Space.l) {
                    ForEach(open, id: \.title) { form in OfferCard(form: form, engine: engine) }
                }
            }
        }
    }

    private func title(_ text: String) -> some View { Text(text).font(Typo.headline).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader) }
}

private struct OfferCard: View {
    var form: TaskForm
    var engine: TaskEngine
    private let problemState = State<String?>(initialValue: nil)

    var body: some View {
        if let task = form.task {
            VStack(alignment: .leading, spacing: Space.ml) {
                HStack(alignment: .top, spacing: Space.ml) {
                    Image(systemName: DeskWords.icon(task)).font(Typo.callout.weight(.medium)).foregroundStyle(Theme.accent).frame(width: 18).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: Space.xxs) {
                        Text(task.title).font(Typo.callout.weight(.medium)).foregroundStyle(Theme.ink)
                        Text(problemState.wrappedValue ?? (form.prepares == .news ? task.trigger?.words ?? "" : TaskEditor.explains(form.prepares ?? .news)))
                            .font(Typo.footnote).foregroundStyle(problemState.wrappedValue == nil ? Theme.ink2 : Theme.need).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                Spacer(minLength: 0)
                HStack(spacing: Space.s) {
                    if form.prepares != .news { Text(task.trigger?.words ?? "").font(Typo.caption).foregroundStyle(Theme.ink3).monospacedDigit().lineLimit(1) }
                    Spacer(minLength: Space.s)
                    ActionPill(title: T("Turn on", table: "Views")) {
                        Task { problemState.wrappedValue = await engine.turnOn(task) }
                    }
                    .accessibilityLabel(T("Turn on %@", table: "Views", task.title))
                }
            }
            .padding(Space.card)
            .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
            .raised(Radius.card)
        }
    }
}

/// One task that starts by itself: what starts it, where it stands, and a switch that holds it.
private struct AutomaticRow: View {
    var item: TaskOverview
    var engine: TaskEngine
    var edit: () -> Void
    private let hoverState = State(initialValue: false)

    private var isPaused: Bool { item.watch?.paused ?? false }

    var body: some View {
        HStack(spacing: Space.ml) {
            Button(action: edit) {
                HStack(spacing: Space.ml) {
                    Image(systemName: DeskWords.icon(item.task)).font(Typo.callout.weight(.medium)).foregroundStyle(isPaused ? Theme.ink3 : Theme.accent).frame(width: 18).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: Space.xxs) {
                        Text(item.task.title).font(Typo.callout.weight(.medium)).foregroundStyle(Theme.ink).lineLimit(1)
                        Text(item.task.trigger?.words ?? "").font(Typo.footnote).foregroundStyle(Theme.ink2).monospacedDigit().lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        Text(status).font(Typo.caption).foregroundStyle(cannotRead ? Theme.need : Theme.ink3).monospacedDigit().lineLimit(1)
                    }
                    .layoutPriority(1)
                    Spacer(minLength: Space.m)
                    Image(systemName: "chevron.right").font(Typo.caption.weight(.semibold)).foregroundStyle(hoverState.wrappedValue ? Theme.ink2 : Theme.ink3).accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Toggle(item.task.title, isOn: Binding(get: { !isPaused }, set: { on in Task { if await !engine.pause(item.id, !on), on { edit() } } }))
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
        .padding(.horizontal, Space.card).padding(.vertical, Space.ml)
        .background(hoverState.wrappedValue ? Theme.rowHover : .clear)
        .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering } }
        .contextMenu {
            Button(item.task.trigger?.isWatch == true ? T("Look Now", table: "Tasks") : T("Run Now", table: "Tasks")) { Task { await engine.now(item.id) } }.disabled(isPaused)
            Button(T("Edit…", table: "Views"), action: edit)
            Divider()
            Button(T("Delete Task", table: "Tasks"), role: .destructive) { Task { try? await engine.delete(item.id) } }
        }
    }

    private var cannotRead: Bool { !isPaused && (item.watch?.failures ?? 0) >= 2 }

    private var status: String {
        if isPaused { return T("Paused", table: "Today") }
        if cannotRead { return T("Can’t be read right now. Pippa tries again.", table: "Tasks") }
        var parts: [String] = []
        if case .time? = item.task.trigger?.source, let next = item.watch?.next { parts.append(T("Next: %@", table: "Views", DeskWords.dayAndTime(next))) }
        if let last = item.latest?.ended { parts.append(T("Last: %@", table: "Tasks", DeskWords.relative(last))) }
        if parts.isEmpty { parts.append(T("Watching", table: "Views")) }
        return parts.joined(separator: " · ")
    }
}

/// One task with its latest run.
private struct TaskCard: View {
    var task: PippaTask
    var run: TaskRun
    /// Runs before it that brought something.
    var earlier: [TaskRun] = []
    /// Stop ends this run; the task starts again when its time or its event comes.
    var startsAgain = false
    var doing: String?
    var chat: ChatModel
    var engine: TaskEngine
    private let earlierOpen = State(initialValue: false)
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
                if question.page != nil || run.page != nil {
                    ActionPill(title: T("Show the Page", table: "Tasks")) { Task { await engine.showPage(run) } }
                }
                QuestionCard(question: .init(id: question.id.uuidString, request: Self.request(question), conversationID: nil, asked: question.asked), handlesKeys: false) { response in
                    guard let reply = Self.reply(response, to: question) else { return }
                    Task { await engine.answer(run.id, question.id, reply) }
                }
                .id(question.id)
            }
            if let result = run.result { MarkdownText(text: result).fixedSize(horizontal: false, vertical: true) }
            if !earlier.isEmpty {
                DisclosureGroup(T("Earlier (%lld)", table: "Tasks", earlier.count), isExpanded: earlierOpen.projectedValue) {
                    VStack(alignment: .leading, spacing: Space.l) {
                        ForEach(earlier) { run in
                            VStack(alignment: .leading, spacing: Space.xxs) {
                                Text(DeskWords.relative(run.ended ?? run.updated)).font(Typo.caption).foregroundStyle(Theme.ink3)
                                MarkdownText(text: run.result ?? "").fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(.top, Space.m)
                }
                .font(Typo.footnote).foregroundStyle(Theme.ink2)
            }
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
        case .waiting where run.wait == .browser: T("Waits until another task has closed its page", table: "Tasks")
        case .waiting where run.wait == .event: T("Waiting: %@", table: "Tasks", run.awaits?.words ?? "")
        case .waiting: run.wake.map { T("Its AI can’t be reached. Next try at %@", table: "Tasks", $0.formatted(date: .omitted, time: .shortened)) } ?? ""
        case .needsYou: T("Waits for your answer", table: "Tasks")
        case .done: T("Done · %@", table: "Tasks", DeskWords.relative(run.ended ?? run.updated))
        case .stopped: T("Stopped · %@", table: "Tasks", DeskWords.relative(run.ended ?? run.updated))
        }
    }

    /// Which AI it stays with and what it may do.
    private var facts: String {
        guard task.prepares == nil else { return T("Needs no AI", table: "Tasks") + " · " + T("Only reads", table: "Tasks") }
        let ai = switch task.ai {
        case .thisMac: T("AI on this Mac", table: "Tasks")
        case .online(let destination, _, _): destination.label
        }
        return ai + " · " + (task.mayChange ? T("May change what can be undone", table: "Tasks") : T("Only reads", table: "Tasks"))
    }

    @ViewBuilder private var buttons: some View {
        HStack(spacing: Space.s) {
            if run.state == .waiting, run.awaits?.isWatch != false, run.wait != .browser { ActionPill(title: run.wait == .event ? T("Look Now", table: "Tasks") : T("Try Now", table: "Tasks")) { Task { await engine.hurry(run.id) } } }
            if run.state == .done { ActionPill(title: T("Continue in Chat", table: "Tasks")) { chat.open(task, run) } }
            if !run.state.isFinal { ActionPill(title: T("Stop", table: "Tasks")) { Task { try? await engine.stop(task.id, thisRun: startsAgain) } } }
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
        // "Try Again" and "Done" are the only choices that are not an answer in words.
        case .value(let words): question.options.contains(words) && [.stuck, .page(.signIn), .page(.hand)].contains(question.kind) ? .yes : .text(words)
        case .cancelled, .secret: nil
        }
    }
}
