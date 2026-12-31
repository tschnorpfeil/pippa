import AppKit
import PippaCore
import SwiftUI

/// What the editor starts from: something new, with words and a time that are already known, or a task to change.
enum TaskEditorSeed: Identifiable, Sendable {
    case new(goal: String = "", schedule: ProactiveSchedule? = nil)
    case edit(PippaTask)

    var id: String {
        switch self {
        case .new(let goal, _): "new:" + goal
        case .edit(let task): task.id.uuidString
        }
    }
}

/// Sets up or changes what Pippa does by herself: the same record the words in the chat change (`PippaMCPTasks`). The
/// person at the window needs no card: they see all of it here.
struct TaskEditor: View {
    let seed: TaskEditorSeed
    var onDismiss: () -> Void
    @ObservedObject private var engine = TaskEngine.shared
    private let formState: State<TaskForm>
    private let problemState = State<String?>(initialValue: nil)
    private let savingState = State(initialValue: false)

    init(seed: TaskEditorSeed, onDismiss: @escaping () -> Void) {
        self.seed = seed; self.onDismiss = onDismiss
        formState = State(initialValue: TaskForm(seed))
    }

    private var form: TaskForm { formState.wrappedValue }
    private var binding: Binding<TaskForm> { formState.projectedValue }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(form.task == nil ? T("New Task", table: "Tasks") : T("Change Task", table: "Tasks")).font(Typo.headline).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Space.xxl).padding(.vertical, Space.xl)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xl) {
                    what
                    when
                    how
                }
                .padding(Space.xxl)
            }
            .scrollBounceBehavior(.basedOnSize)
            Divider()
            footer
        }
        .font(Typo.callout).foregroundStyle(Theme.ink)
        .frame(width: 540).frame(minHeight: 460, idealHeight: 600)
        .background(Color(nsColor: Theme.chatTint))
    }

    private var what: some View {
        SettingsSection(title: T("What Pippa does", table: "Tasks")) {
            TextField(T("Name", table: "Tasks"), text: binding.title, prompt: Text(T("Name", table: "Tasks"))).textFieldStyle(.plain).settingsBlock()
            SettingsDivider()
            if let prepares = form.prepares, prepares != .question {
                Text(Self.explains(prepares)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true).settingsBlock()
            } else {
                TextField(T("What should happen?", table: "Tasks"), text: binding.goal,
                          prompt: Text(T("In your own words, for example: Look at new mails from my landlord and tell me what I have to do.", table: "Tasks")), axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(3...10).settingsBlock()
            }
        }
    }

    private var when: some View {
        SettingsSection(title: T("When it starts", table: "Tasks"), footer: form.kind == .kept ? T("Pippa set this up from your words. Tell her in the chat to watch something else.", table: "Tasks") : nil) {
            SettingsRow(title: T("Starts", table: "Tasks")) {
                Picker(T("Starts", table: "Tasks"), selection: binding.kind) {
                    ForEach(form.kinds, id: \.self) { kind in Text(kind == .kept ? form.task?.trigger?.words ?? "" : kind.label).tag(kind) }
                }
                .labelsHidden().fixedSize()
            }
            switch form.kind {
            case .weekly:
                SettingsDivider()
                weekdays
            case .monthly:
                row(T("Day of the month", table: "Views")) {
                    Picker(T("Day of the month", table: "Views"), selection: binding.day) { ForEach(1...31, id: \.self) { Text(verbatim: "\($0).").tag($0) } }.labelsHidden().fixedSize()
                }
            case .every, .before:
                row(form.kind == .every ? T("How often", table: "Views") : T("How long before", table: "Views")) {
                    let choices = form.kind == .every ? [15, 30, 60, 120, 240, 480, 1440] : [10, 15, 30, 60, 120]
                    Picker(T("How often", table: "Views"), selection: form.kind == .every ? binding.minutes : binding.lead) {
                        ForEach(Set(choices + [form.kind == .every ? form.minutes : form.lead]).sorted(), id: \.self) { Text(Self.duration($0)).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
            case .once:
                row(T("Date & time", table: "Views")) {
                    DatePicker(T("Date & time", table: "Views"), selection: binding.date, in: Date()..., displayedComponents: [.date, .hourAndMinute]).labelsHidden().datePickerStyle(.field)
                        .environment(\.locale, DeskWords.locale)
                }
            case .folder:
                row(T("Folder", table: "Views")) {
                    HStack(spacing: Space.m) {
                        if !form.folder.isEmpty { Text((form.folder as NSString).lastPathComponent).foregroundStyle(Theme.ink2).lineLimit(1).truncationMode(.middle).help(form.folder) }
                        Button(T("Choose…", table: "Settings"), action: chooseFolder).pippa(.secondary)
                    }
                }
            case .now, .daily, .weekdays, .kept: EmptyView()
            }
            if [.daily, .weekdays, .weekly, .monthly].contains(form.kind) {
                row(T("At", table: "Views")) {
                    DatePicker(T("At", table: "Views"), selection: binding.date, displayedComponents: .hourAndMinute).labelsHidden().datePickerStyle(.field)
                        .environment(\.locale, DeskWords.locale)
                }
            }
            if form.kind != .now, form.kind != .once {
                if ![.daily, .weekdays, .weekly, .monthly, .every].contains(form.kind) {
                    row(T("Only the first time", table: "Tasks")) { toggle(T("Only the first time", table: "Tasks"), binding.once) }
                }
                row(T("Ends", table: "Tasks")) {
                    HStack(spacing: Space.m) {
                        if form.ends {
                            DatePicker(T("Ends", table: "Tasks"), selection: binding.end, in: Date()..., displayedComponents: .date).labelsHidden().datePickerStyle(.field)
                                .environment(\.locale, DeskWords.locale)
                        }
                        toggle(T("Ends", table: "Tasks"), binding.ends)
                    }
                }
            }
        }
    }

    private var how: some View {
        SettingsSection(title: T("How", table: "Tasks")) {
            if form.prepares == nil {
                SettingsRow(title: T("May change things", table: "Tasks"), detail: T("Only what Pippa can undo. Sending always asks you first.", table: "Tasks")) { toggle(T("May change things", table: "Tasks"), binding.mayChange) }
                SettingsDivider()
            }
            SettingsRow(title: T("Tell me", table: "Tasks"), detail: T("Off: what comes of it waits quietly in For You.", table: "Tasks")) { toggle(T("Tell me", table: "Tasks"), binding.tells) }
        }
    }

    private var footer: some View {
        HStack(spacing: Space.m) {
            if let task = form.task {
                Button(T("Delete", table: "Views"), role: .destructive) { Task { try? await engine.delete(task.id); onDismiss() } }.pippa(.quiet)
            }
            if let problem = problemState.wrappedValue { Text(problem).font(Typo.footnote).foregroundStyle(Theme.need).fixedSize(horizontal: false, vertical: true) }
            Spacer(minLength: 0)
            Button(T("Cancel", table: "Views")) { onDismiss() }.keyboardShortcut(.cancelAction).pippa(.secondary)
            Button(form.task != nil ? T("Save", table: "Views") : form.kind == .now ? T("Start", table: "Tasks") : T("Set Up", table: "Tasks"), action: save)
                .keyboardShortcut(.defaultAction).pippa(.primary).disabled(!form.isReady || savingState.wrappedValue)
        }
        .padding(.horizontal, Space.xxl).padding(.vertical, Space.l)
    }

    private func save() {
        savingState.wrappedValue = true
        Task {
            problemState.wrappedValue = await engine.save(form)
            savingState.wrappedValue = false
            if problemState.wrappedValue == nil { onDismiss() }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        NSApp.activate()
        if panel.runModal() == .OK, let url = panel.url { binding.wrappedValue.folder = url.path }
    }

    private func row<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) { SettingsDivider(); SettingsRow(title: title) { content() } }
    }
    private func toggle(_ name: String, _ isOn: Binding<Bool>) -> some View { Toggle(name, isOn: isOn).labelsHidden().toggleStyle(.switch).controlSize(.small) }

    private var weekdays: some View {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = DeskWords.locale
        // Monday first, as people read a week. Calendar numbering: 1 = Sunday.
        return HStack(spacing: Space.xs) {
            ForEach([2, 3, 4, 5, 6, 7, 1], id: \.self) { day in
                let isOn = form.weekdays.contains(day)
                Button {
                    if !isOn { binding.wrappedValue.weekdays.insert(day) } else if form.weekdays.count > 1 { binding.wrappedValue.weekdays.remove(day) }
                } label: {
                    Text(calendar.shortStandaloneWeekdaySymbols[day - 1].trimmingCharacters(in: CharacterSet(charactersIn: ".")))
                        .font(Typo.footnote.weight(.medium)).foregroundStyle(isOn ? Color.white : Theme.ink)
                        .frame(maxWidth: .infinity).frame(height: 28)
                        .background(isOn ? Theme.accentFill : Theme.fill2, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(calendar.standaloneWeekdaySymbols[day - 1]).accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .settingsBlock()
    }

    static func duration(_ minutes: Int) -> String {
        Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .wide).locale(DeskWords.locale))
    }

    static func explains(_ prepares: TaskPrepared) -> String {
        switch prepares {
        case .morning: T("Your day at a glance: appointments, due reminders and open items.", table: "Views")
        case .evening: T("What’s on tomorrow and what is still open today.", table: "Views")
        case .week: T("The next seven days: busy days, overlaps and overdue reminders.", table: "Views")
        case .letters: T("Spots new letters, bills, or PDFs in a folder you pick so you don’t miss deadlines.", table: "Views")
        case .news: T("Tells you what is new, without an AI.", table: "Tasks")
        case .question: T("Brings your question back.", table: "Tasks")
        }
    }
}

/// What the editor holds until it is saved.
struct TaskForm: Equatable {
    enum Kind: Hashable {
        case now, daily, weekdays, weekly, monthly, every, once, before, folder
        /// What the task has already and only words can change: a source, or another task.
        case kept
        @MainActor var label: String {
            switch self {
            case .now: T("Now", table: "Tasks")
            case .daily: T("Every day", table: "Tasks")
            case .weekdays: T("On weekdays", table: "Tasks")
            case .weekly: T("On certain days", table: "Tasks")
            case .monthly: T("Every month", table: "Tasks")
            case .every: T("At intervals", table: "Tasks")
            case .once: T("Once, later", table: "Tasks")
            case .before: T("Before appointments", table: "Tasks")
            case .folder: T("When files arrive in a folder", table: "Tasks")
            case .kept: ""
            }
        }
    }
    var task: PippaTask?
    var title = "", goal = ""
    var prepares: TaskPrepared?
    var kind = Kind.now
    var date = Calendar.autoupdatingCurrent.date(bySettingHour: 8, minute: 0, second: 0, of: Date().addingTimeInterval(86_400)) ?? Date().addingTimeInterval(86_400)
    var weekdays: Set<Int> = [2]
    var day = 1, minutes = 60, lead = 30
    var folder = ""
    var once = false, ends = false
    var end = Date().addingTimeInterval(30 * 86_400)
    var mayChange = false, tells = true

    init(_ seed: TaskEditorSeed) {
        switch seed {
        case .new(let goal, let schedule):
            self.goal = goal
            if let schedule { take(schedule) }
        case .edit(let task): take(task)
        }
    }

    init(_ task: PippaTask) { take(task) }

    private mutating func take(_ task: PippaTask) {
        self.task = task; title = task.title; goal = task.goal; prepares = task.prepares; mayChange = task.mayChange; tells = task.isSilent != true
        guard let trigger = task.trigger else { return }
        once = !trigger.repeats
        if let until = trigger.until { ends = true; end = until.addingTimeInterval(-1) }
        switch trigger.source {
        case .time(let schedule): take(schedule)
        case .path(let path): folder = path; kind = .folder
        case .tool, .task, .page:
            if let minutes = trigger.source.minutesBefore { lead = minutes; kind = .before } else { kind = .kept }
        }
    }

    private mutating func take(_ schedule: ProactiveSchedule) {
        func at(_ hour: Int, _ minute: Int) { date = Calendar.autoupdatingCurrent.date(bySettingHour: hour, minute: minute, second: 0, of: date) ?? date }
        switch schedule {
        case .daily(let hour, let minute): kind = .daily; at(hour, minute)
        case .weekdays(let hour, let minute): kind = .weekdays; at(hour, minute)
        case .weekly(let days, let hour, let minute): kind = .weekly; weekdays = Set(days); at(hour, minute)
        case .monthly(let day, let hour, let minute): kind = .monthly; self.day = day; at(hour, minute)
        case .interval(let minutes): kind = .every; self.minutes = minutes
        case .once(let date): kind = .once; self.date = date
        }
    }

    var kinds: [Kind] {
        let times: [Kind] = [.daily, .weekdays, .weekly, .monthly, .every, .once]
        // What needs its source keeps one; the overviews need only a time.
        if prepares == .letters { return [.folder] }
        if prepares == .news { return kind == .kept ? [.kept] : [.before, .folder] }
        if prepares != nil { return times }
        return (task == nil ? [.now] : []) + (task?.trigger.map { TaskForm.isKept($0) } == true ? [.kept] : []) + times + [.before, .folder]
    }
    private static func isKept(_ trigger: TaskTrigger) -> Bool {
        switch trigger.source { case .tool: trigger.source.minutesBefore == nil; case .task, .page: true; case .time, .path: false }
    }

    var isReady: Bool {
        (!goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || prepares != nil && prepares != .question)
            && (kind != .folder || !folder.isEmpty) && (kind != .once || date > Date()) && (!ends || end > Date() || kind == .now || kind == .once)
    }

    var trigger: TaskTrigger? {
        let time = Calendar.autoupdatingCurrent.dateComponents([.hour, .minute], from: date), hour = time.hour ?? 8, minute = time.minute ?? 0
        let source: TaskTrigger.Source
        switch kind {
        case .now: return nil
        case .daily: source = .time(.daily(hour: hour, minute: minute))
        case .weekdays: source = .time(.weekdays(hour: hour, minute: minute))
        case .weekly: source = .time(.weekly(weekdays: weekdays.sorted(), hour: hour, minute: minute))
        case .monthly: source = .time(.monthly(day: day, hour: hour, minute: minute))
        case .every: source = .time(.interval(minutes: minutes))
        case .once: source = .time(.once(at: date))
        case .before: source = .before(minutes: lead)
        case .folder: source = .path(folder)
        case .kept:
            guard let kept = task?.trigger else { return nil }
            source = kept.source
        }
        // The end is a day and counts to its end.
        let calendar = Calendar.autoupdatingCurrent, until = ends && kind != .once ? calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: end)) : nil
        return TaskTrigger(source: source, changes: task?.trigger?.source == source ? task?.trigger?.changes ?? false : false, repeats: !once, until: until)
    }

    /// The task as the form says it now. `ai`: for one that needs it and has none yet.
    func made(ai: TaskAI) -> PippaTask {
        var made = task ?? PippaTask(title: "", goal: "", mayChange: false, ai: ai)
        let words = goal.trimmingCharacters(in: .whitespacesAndNewlines), name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        made.goal = words; made.title = name.isEmpty ? String(words.prefix(60)) : name
        made.mayChange = prepares == nil && mayChange; made.isSilent = tells ? nil : true; made.prepares = prepares; made.trigger = trigger
        return made
    }
}

extension TaskEngine {
    /// Saves what the person set up at the window. What stands in the way, or `nil`.
    func save(_ form: TaskForm) async -> String? {
        guard store != nil else { return T("Your tasks can’t be opened right now. Quit Pippa and open her again.", table: "Tasks") }
        guard let ai = form.prepares != nil || form.task != nil ? .thisMac : TaskAI(InferenceSettings.load(from: PiSession.settingsDirectory)) else {
            return T("The AI you use has no Mac access, so it can’t work on its own. You can allow it in Settings, AI.", table: "Tasks")
        }
        return await save(form.made(ai: ai), instead: form.task)
    }

    /// One click on what Pippa offers.
    func turnOn(_ task: PippaTask) async -> String? { await save(task, instead: nil) }

    private func save(_ task: PippaTask, instead old: PippaTask?) async -> String? {
        guard let store else { return nil }
        var there: TaskReading?
        if let trigger = task.trigger, trigger.isWatch, trigger != old?.trigger {
            there = await read(trigger.source)
            guard there != nil else { return T("Pippa can’t read that right now. Look at Settings, Permissions.", table: "Tasks") }
        }
        do {
            if old != nil {
                let new = task
                _ = try await store.change(task.id) { $0.title = new.title; $0.goal = new.goal; $0.mayChange = new.mayChange; $0.isSilent = new.isSilent; $0.trigger = new.trigger }
            } else { try await store.add(task, request: UUID().uuidString) }
            if let there { try await store.observe(task.id, there) }
        } catch { return T("That couldn’t be saved. Please try again.", table: "Tasks") }
        if task.trigger != nil { ProactivityCoordinator.shared.askForFocus() }
        look()
        return nil
    }
}
