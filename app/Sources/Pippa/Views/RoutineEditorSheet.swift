import AppKit
import PippaCore
import SwiftUI

/// What the routine editor starts from: nothing, a sentence the person typed, or a routine to change.
enum RoutineEditorSeed: Identifiable, Sendable {
    case blank
    case fromText(String)
    /// A question the person keeps asking, at the time it usually comes.
    case learned(String, ProactiveSchedule)
    case edit(ProactiveRoutine)

    var id: String {
        switch self {
        case .blank: "blank"
        case .fromText(let text): "text:" + text
        case .learned(let question, _): "learned:" + question
        case .edit(let routine): "edit:" + routine.id.uuidString
        }
    }
}

/// Visual "When → Pippa prepares" builder for creating or editing a routine. Nothing is saved before "Save".
struct RoutineEditorSheet: View {
    let seed: RoutineEditorSeed
    var onDismiss: () -> Void
    @ObservedObject private var coordinator = ProactivityCoordinator.shared
    @ObservedObject private var setup = SetupModel.shared
    private let formState: State<RoutineForm>
    private let moreOptionsOpen = State(initialValue: false)
    private let titleEditedState: State<Bool>
    private let folderProbeTaskState = State<Task<Void, Never>?>(initialValue: nil)

    init(seed: RoutineEditorSeed, onDismiss: @escaping () -> Void) {
        self.seed = seed
        self.onDismiss = onDismiss
        let initial = RoutineForm(seed: seed)
        formState = State(initialValue: initial)
        titleEditedState = State(initialValue: !initial.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private var form: RoutineForm { formState.wrappedValue }
    private var binding: Binding<RoutineForm> { formState.projectedValue }
    private var isEditing: Bool { form.existing != nil }

    private var liveTargetTitle: String {
        let trimmed = form.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if form.template == .customCheck { return T("Custom check", table: "Views") }
        return RoutineUI.title(form.template)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xl) {
                    liveFlowSummary
                    whenSection
                    whatSection
                    moreOptionsSection
                }
                .padding(Space.xxl)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            Divider()
            footer
        }
        .font(Typo.callout)
        .foregroundStyle(Theme.ink)
        .frame(width: 540)
        .frame(minHeight: 500, idealHeight: 620)
        .background(Color(nsColor: Theme.chatTint))
        .onDisappear { folderProbeTaskState.wrappedValue?.cancel() }
    }

    // MARK: Header & Live Summary

    private var header: some View {
        HStack(spacing: Space.ml) {
            RoutineIcon(template: form.template)
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(isEditing ? T("Edit Routine", table: "Views") : T("New Routine", table: "Views"))
                    .font(Typo.headline).foregroundStyle(Theme.ink)
                    .accessibilityAddTraits(.isHeader)
                Text(form.outcome)
                    .font(Typo.footnote).foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Space.xxl).padding(.vertical, Space.xl)
    }

    /// Top live visual summary pill: "When [X] → Pippa prepares [Y]".
    private var liveFlowSummary: some View {
        let triggerText = form.trigger.humanSummary(language: RoutineUI.language)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.m) {
                flowPill(label: T("When", table: "Views"), value: triggerText, symbol: form.reactive ? "bolt.fill" : "clock")
                Image(systemName: "arrow.right")
                    .font(Typo.caption.weight(.semibold))
                    .foregroundStyle(Theme.ink3)
                    .accessibilityHidden(true)
                flowPill(label: form.onlyAsks ? T("Pippa brings back", table: "Today") : T("Pippa prepares", table: "Views"), value: liveTargetTitle, symbol: RoutineUI.icon(form.template))
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: Space.s) {
                flowPill(label: T("When", table: "Views"), value: triggerText, symbol: form.reactive ? "bolt.fill" : "clock")
                HStack(spacing: Space.s) {
                    Image(systemName: "arrow.turn.down.right")
                        .font(Typo.caption.weight(.semibold))
                        .foregroundStyle(Theme.ink3)
                        .accessibilityHidden(true)
                    flowPill(label: form.onlyAsks ? T("Pippa brings back", table: "Today") : T("Pippa prepares", table: "Views"), value: liveTargetTitle, symbol: RoutineUI.icon(form.template))
                }
            }
        }
        .padding(Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
    }

    private func flowPill(label: String, value: String, symbol: String) -> some View {
        HStack(spacing: Space.s) {
            Image(systemName: symbol)
                .font(Typo.caption.weight(.semibold))
                .foregroundStyle(Theme.accent)
                .accessibilityHidden(true)
            Text(label)
                .font(Typo.caption)
                .foregroundStyle(Theme.ink3)
            Text(value)
                .font(Typo.footnote.weight(.semibold))
                .foregroundStyle(Theme.ink)
                .monospacedDigit()
                .lineLimit(1)
        }
        .padding(.horizontal, Space.ml)
        .padding(.vertical, Space.s)
        .background(Theme.chatCard, in: Capsule())
        .overlay { Capsule().strokeBorder(Theme.hairline, lineWidth: 1) }
    }

    // MARK: When

    private var whenSection: some View {
        SettingsSection(title: T("When", table: "Views")) {
            if !isEditing {
                Picker(T("When", table: "Views"), selection: Binding(
                    get: { form.reactive },
                    set: { isEvent in
                        withAnimation(Theme.quick) {
                            if isEvent {
                                if !form.reactive { binding.wrappedValue.apply(.folderWatch) }
                            } else {
                                if form.reactive {
                                    binding.wrappedValue.apply(.customCheck)
                                    titleEditedState.wrappedValue = false
                                }
                            }
                        }
                    }
                )) {
                    Text(T("On a schedule", table: "Views")).tag(false)
                    Text(T("When something happens", table: "Views")).tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .settingsBlock()
                SettingsDivider()
            }
            if form.reactive { reactiveRows } else { scheduleRows }
        }
    }

    @ViewBuilder private var scheduleRows: some View {
        SettingsRow(title: T("Repeats", table: "Views")) {
            Picker(T("Repeats", table: "Views"), selection: binding.cadence) {
                ForEach(RoutineForm.Cadence.allCases, id: \.self) { cadence in Text(cadence.label).tag(cadence) }
            }
            .labelsHidden().fixedSize()
        }
        switch form.cadence {
        case .specificDays:
            SettingsDivider()
            weekdayRow
        case .monthly:
            SettingsDivider()
            SettingsRow(title: T("Day of the month", table: "Views")) {
                Picker(T("Day of the month", table: "Views"), selection: binding.dayOfMonth) {
                    ForEach(1...31, id: \.self) { day in Text(verbatim: "\(day).").tag(day) }
                }
                .labelsHidden().fixedSize()
            }
        case .interval:
            SettingsDivider()
            SettingsRow(title: T("How often", table: "Views")) {
                Picker(T("How often", table: "Views"), selection: binding.intervalMinutes) {
                    ForEach(RoutineForm.intervalChoices(including: form.intervalMinutes), id: \.self) { minutes in
                        Text(RoutineForm.durationLabel(minutes)).tag(minutes)
                    }
                }
                .labelsHidden().fixedSize()
            }
        case .once:
            SettingsDivider()
            SettingsRow(title: T("Date & time", table: "Views")) {
                DatePicker(T("Date & time", table: "Views"), selection: binding.onceDate, in: form.minOnceDate..., displayedComponents: [.date, .hourAndMinute])
                    .labelsHidden().datePickerStyle(.field)
                    .environment(\.locale, RoutineUI.locale)
            }
        case .daily, .weekdays:
            EmptyView()
        }
        if form.cadence != .interval && form.cadence != .once {
            SettingsDivider()
            SettingsRow(title: T("At", table: "Views")) {
                DatePicker(T("At", table: "Views"), selection: binding.timeOfDay, displayedComponents: .hourAndMinute)
                    .labelsHidden().datePickerStyle(.field)
                    .environment(\.locale, RoutineUI.locale)
            }
        }
    }

    private var weekdayRow: some View {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = RoutineUI.locale
        let names = calendar.shortStandaloneWeekdaySymbols
        // Monday first, as people read a week. Calendar numbering: 1 = Sunday.
        let order = [2, 3, 4, 5, 6, 7, 1]
        return HStack(spacing: Space.xs) {
            ForEach(order, id: \.self) { day in
                let on = form.weekdays.contains(day)
                Button {
                    if on {
                        if binding.wrappedValue.weekdays.count > 1 { binding.wrappedValue.weekdays.remove(day) }
                    } else {
                        binding.wrappedValue.weekdays.insert(day)
                    }
                } label: {
                    Text(names[day - 1].trimmingCharacters(in: CharacterSet(charactersIn: ".")))
                        .font(Typo.footnote.weight(.medium))
                        .foregroundStyle(on ? Color.white : Theme.ink)
                        .frame(maxWidth: .infinity).frame(height: 28)
                        .background(on ? Theme.accentFill : Theme.fill2, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(calendar.standaloneWeekdaySymbols[day - 1])
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .settingsBlock()
    }

    @ViewBuilder private var reactiveRows: some View {
        if !isEditing {
            SettingsRow(title: T("Event", table: "Views")) {
                Picker(T("Event", table: "Views"), selection: Binding(
                    get: { form.event },
                    set: { nextEvent in
                        withAnimation(Theme.quick) {
                            switch nextEvent {
                            case .folder: binding.wrappedValue.apply(.folderWatch)
                            case .calendarChange: binding.wrappedValue.apply(.calendarRadar)
                            case .upcomingMeeting: binding.wrappedValue.apply(.meetingPrep)
                            case .reminderDue: binding.wrappedValue.apply(.reminderRadar)
                            }
                            titleEditedState.wrappedValue = true
                        }
                    }
                )) {
                    ForEach(RoutineForm.Event.allCases, id: \.self) { event in
                        Text(event.label).tag(event)
                    }
                }
                .labelsHidden().fixedSize()
            }
        } else {
            SettingsRow(title: form.event.label) { EmptyView() }
        }
        SettingsDivider()
        switch form.event {
        case .folder:
            folderWatchRow
        case .calendarChange:
            SettingsRow(title: T("Look ahead", table: "Views")) {
                Picker(T("Look ahead", table: "Views"), selection: binding.lookaheadHours) {
                    ForEach(RoutineForm.lookaheadChoices(including: form.lookaheadHours), id: \.self) { hours in
                        Text(RoutineForm.lookaheadLabel(hours)).tag(hours)
                    }
                }
                .labelsHidden().fixedSize()
            }
        case .upcomingMeeting:
            SettingsRow(title: T("How long before", table: "Views")) {
                Picker(T("How long before", table: "Views"), selection: binding.leadMinutes) {
                    ForEach(RoutineForm.leadChoices(including: form.leadMinutes), id: \.self) { minutes in
                        Text(RoutineForm.durationLabel(minutes)).tag(minutes)
                    }
                }
                .labelsHidden().fixedSize()
            }
        case .reminderDue:
            SettingsRow(title: T("Overdue reminders and ones due today", table: "Views"),
                        detail: T("Reads only the Reminders you already allowed.", table: "Views")) { EmptyView() }
        }
    }

    /// 1-click folder presets (Downloads, Desktop, Documents) right alongside Choose….
    private var folderWatchRow: some View {
        let presets: [(label: String, symbol: String, url: URL?)] = [
            (T("Downloads", table: "Views"), "arrow.down.circle", FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first),
            (T("Desktop", table: "Views"), "menubar.dock.rectangle", FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first),
            (T("Documents", table: "Views"), "doc.on.doc", FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first),
        ]
        let currentPath = form.folderPath.isEmpty ? nil : URL(fileURLWithPath: form.folderPath).standardizedFileURL.path
        return VStack(alignment: .leading, spacing: Space.m) {
            HStack(spacing: Space.m) {
                Text(T("Folder", table: "Views")).font(Typo.callout).foregroundStyle(Theme.ink)
                Spacer(minLength: Space.s)
                if !form.folderPath.isEmpty {
                    Text(URL(fileURLWithPath: form.folderPath).lastPathComponent)
                        .font(Typo.footnote.weight(.medium))
                        .foregroundStyle(Theme.ink2)
                        .lineLimit(1)
                } else {
                    Text(T("Pick one below", table: "Views"))
                        .font(Typo.footnote)
                        .foregroundStyle(Theme.ink3)
                }
            }
            FlowRow(spacing: Space.s, maxItemWidth: 160) {
                ForEach(presets, id: \.symbol) { preset in
                    if let url = preset.url {
                        let selected = currentPath == url.standardizedFileURL.path
                        FolderPresetPill(title: preset.label, symbol: preset.symbol, selected: selected) {
                            selectPresetFolder(url)
                        }
                    }
                }
                FolderPresetPill(title: T("Choose…", table: "Settings"), symbol: "folder", selected: false) {
                    folderProbeTaskState.wrappedValue?.cancel()
                    if let picked = coordinator.chooseFolderForRoutine() {
                        binding.wrappedValue.folderPath = picked.path
                        binding.wrappedValue.folderBookmark = picked.bookmark
                    }
                }
            }
        }
        .settingsBlock()
    }

    /// Probes readability off-main so TCC-denied or missing preset folders fall back to `NSOpenPanel` pre-positioned at `url`.
    private func selectPresetFolder(_ url: URL) {
        folderProbeTaskState.wrappedValue?.cancel()
        folderProbeTaskState.wrappedValue = Task {
            let probe: (readable: Bool, bookmark: Data?) = await Task.detached(priority: .userInitiated) {
                var isDir: ObjCBool = false
                let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
                guard exists, FileManager.default.isReadableFile(atPath: url.path) else {
                    return (false, nil)
                }
                do {
                    _ = try FileManager.default.contentsOfDirectory(atPath: url.path)
                } catch {
                    return (false, nil)
                }
                let bookmark = ProactivityCoordinator.folderBookmark(for: url)
                return (true, bookmark)
            }.value
            guard !Task.isCancelled, form.reactive, form.event == .folder else { return }
            if probe.readable {
                binding.wrappedValue.folderPath = url.path
                binding.wrappedValue.folderBookmark = probe.bookmark
            } else if let picked = coordinator.chooseFolderForRoutine(startingAt: url) {
                binding.wrappedValue.folderPath = picked.path
                binding.wrappedValue.folderBookmark = picked.bookmark
            }
        }
    }

    // MARK: What Pippa prepares

    private static let templateChoices: [ProactiveRoutineTemplate] = [
        .customCheck, .morningBrief, .eveningPreview, .weeklyReview, .folderWatch, .meetingPrep, .calendarRadar, .reminderRadar,
    ]

    private var whatSection: some View {
        SettingsSection(title: form.onlyAsks ? T("What Pippa brings back", table: "Today") : T("What Pippa prepares", table: "Views")) {
            if !isEditing {
                FlowRow(spacing: Space.s, maxItemWidth: 220) {
                    ForEach(Self.templateChoices, id: \.self) { template in
                        TemplateChip(template: template, selected: form.template == template) {
                            withAnimation(Theme.quick) {
                                binding.wrappedValue.apply(template)
                                titleEditedState.wrappedValue = template != .customCheck
                            }
                        }
                    }
                }
                .settingsBlock()
                SettingsDivider()
            }
            if form.usesOwnWords {
                let label = form.onlyAsks ? T("Your question", table: "Today") : T("What should Pippa check?", table: "Views")
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(label).font(Typo.footnote).foregroundStyle(Theme.ink2)
                    TextField(T("For example: Check my unread mails for invoices", table: "Views"), text: binding.instruction, axis: .vertical)
                        .textFieldStyle(.roundedBorder).lineLimit(3...6)
                        .accessibilityLabel(label)
                        .onChange(of: form.instruction) { _, newValue in
                            guard !titleEditedState.wrappedValue else { return }
                            binding.wrappedValue.title = RoutineForm.suggestedTitle(from: newValue)
                        }
                }
                .settingsBlock()
                SettingsDivider()
            } else {
                Text(RoutineUI.explanation(form.template))
                    .font(Typo.footnote)
                    .foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                    .settingsBlock()
                SettingsDivider()
            }
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(T("Name", table: "Views")).font(Typo.footnote).foregroundStyle(Theme.ink2)
                TextField(T("For example: Check my invoices", table: "Views"), text: binding.title)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel(T("Name", table: "Views"))
                    .onChange(of: form.title) { _, newValue in
                        let suggested = RoutineForm.suggestedTitle(from: form.instruction)
                        if !newValue.isEmpty && newValue != suggested {
                            titleEditedState.wrappedValue = true
                        }
                    }
            }
            .settingsBlock()
        }
    }

    // MARK: More options (collapsed by default)

    private var moreOptionsSummary: String {
        var parts: [String] = []
        parts.append(form.deliveryMode == .deskOnly ? T("For You only", table: "Views") : T("For You & Pippa Island", table: "Views"))
        if form.onlyWhenNew {
            parts.append(T("Only when new", table: "Views"))
        }
        if form.usesOwnWords && form.executionMode == .localAIReadOnly {
            parts.append(T("Checks quietly on this Mac", table: "Views"))
        }
        return parts.joined(separator: " · ")
    }

    private var moreOptionsSection: some View {
        DisclosureGroup(isExpanded: moreOptionsOpen.projectedValue) {
            VStack(alignment: .leading, spacing: 0) {
                Picker(T("Where", table: "Views"), selection: binding.deliveryMode) {
                    Text(T("For You & Pippa Island", table: "Views")).tag(RoutineDeliveryMode.islandAndDesk)
                    Text(T("For You only", table: "Views")).tag(RoutineDeliveryMode.deskOnly)
                }
                .pickerStyle(.radioGroup).labelsHidden()
                .settingsBlock()
                SettingsDivider()
                SettingsRow(title: T("Only when something is new", table: "Views"),
                            detail: T("Stays quiet when nothing changed since last time.", table: "Views")) {
                    Toggle(T("Only when something is new", table: "Views"), isOn: binding.onlyWhenNew)
                        .labelsHidden().toggleStyle(.switch)
                }
                if form.usesOwnWords {
                    SettingsDivider()
                    SettingsRow(
                        title: T("Check quietly on this Mac", table: "Views"),
                        detail: setup.hasLocalAI
                            ? T("The AI on this Mac answers in the background from your mail, calendar, reminders, and files, without sending or changing anything. Pippa can’t look things up on the web then.", table: "Today")
                            : T("Set up Pippa’s AI on this Mac in Settings to use this.", table: "Views")
                    ) {
                        Toggle(T("Check quietly on this Mac", table: "Views"), isOn: Binding(
                            get: { form.executionMode == .localAIReadOnly },
                            set: { on in binding.wrappedValue.executionMode = on ? .localAIReadOnly : .prepareForChat }
                        ))
                        .labelsHidden().toggleStyle(.switch)
                        .disabled(!setup.hasLocalAI && form.executionMode != .localAIReadOnly)
                    }
                }
            }
            .padding(.horizontal, Space.xl).padding(.vertical, Space.xs)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.chatCard, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1) }
            .padding(.top, Space.m)
        } label: {
            HStack(spacing: Space.m) {
                Text(T("More options", table: "Views"))
                    .font(Typo.callout.weight(.semibold))
                    .foregroundStyle(Theme.ink)
                Text(moreOptionsSummary)
                    .font(Typo.footnote)
                    .foregroundStyle(Theme.ink3)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: Space.m) {
            if let existing = form.existing {
                Button(T("Delete", table: "Views"), role: .destructive) {
                    coordinator.deleteRoutine(existing.id)
                    onDismiss()
                }
                .pippa(.quiet)
            }
            Spacer(minLength: 0)
            Button(T("Cancel", table: "Views")) { onDismiss() }
                .keyboardShortcut(.cancelAction)
                .pippa(.secondary)
            Button(isEditing ? T("Save", table: "Views") : T("Add Routine", table: "Views")) { save() }
                .keyboardShortcut(.defaultAction)
                .pippa(.primary)
                .disabled(!form.canSave)
        }
        .padding(.horizontal, Space.xxl).padding(.vertical, Space.l)
    }

    private func save() {
        guard form.canSave else { return }
        let routine = form.routine(language: RoutineUI.language)
        if form.existing != nil { coordinator.updateRoutine(routine) } else { coordinator.createRoutine(routine) }
        onDismiss()
    }
}

// MARK: - Pieces

private struct FolderPresetPill: View {
    var title: String
    var symbol: String
    var selected: Bool
    var action: () -> Void
    private let hoverState = State(initialValue: false)

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(Typo.footnote.weight(.medium))
                .foregroundStyle(selected ? Theme.accent : Theme.ink)
                .lineLimit(1)
                .padding(.horizontal, Space.ml).frame(height: 28)
                .background(selected ? Theme.accentTint : (hoverState.wrappedValue ? Theme.fill3 : Theme.fill2), in: Capsule())
                .overlay { if selected { Capsule().strokeBorder(Theme.accent.opacity(0.5), lineWidth: 1) } }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering } }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct TemplateChip: View {
    var template: ProactiveRoutineTemplate
    var selected: Bool
    var action: () -> Void
    private let hoverState = State(initialValue: false)

    var body: some View {
        Button(action: action) {
            Label(RoutineUI.title(template), systemImage: RoutineUI.icon(template))
                .font(Typo.footnote.weight(.medium))
                .foregroundStyle(selected ? Theme.accent : Theme.ink)
                .lineLimit(1)
                .padding(.horizontal, Space.ml).frame(height: 28)
                .background(selected ? Theme.accentTint : (hoverState.wrappedValue ? Theme.fill3 : Theme.fill2), in: Capsule())
                .overlay { if selected { Capsule().strokeBorder(Theme.accent.opacity(0.5), lineWidth: 1) } }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering } }
        .help(RoutineUI.explanation(template))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - The form's values

/// Everything the sheet edits, turned into a `ProactiveRoutine` only on save.
struct RoutineForm {
    enum Cadence: CaseIterable, Hashable {
        case daily, weekdays, specificDays, monthly, interval, once

        @MainActor var label: String {
            switch self {
            case .daily: T("Every day", table: "Views")
            case .weekdays: T("Weekdays", table: "Views")
            case .specificDays: T("Specific days", table: "Views")
            case .monthly: T("Monthly", table: "Views")
            case .interval: T("Every few hours", table: "Views")
            case .once: T("Once", table: "Views")
            }
        }
    }

    enum Event: CaseIterable, Hashable {
        case folder, calendarChange, upcomingMeeting, reminderDue

        @MainActor var label: String {
            switch self {
            case .folder: T("New files in a folder", table: "Views")
            case .calendarChange: T("Appointments change", table: "Views")
            case .upcomingMeeting: T("Before an appointment", table: "Views")
            case .reminderDue: T("Reminders come due", table: "Views")
            }
        }
    }

    var existing: ProactiveRoutine?
    var template: ProactiveRoutineTemplate = .customCheck
    var title = ""
    var instruction = ""
    var reactive = false
    var cadence: Cadence = .daily
    var hour = 9
    var minute = 0
    var weekdays: Set<Int> = [2]
    var dayOfMonth = 1
    var intervalMinutes = 120
    var onceDate = Date().addingTimeInterval(3600)
    /// Stable lower bound for the `.once` date picker, computed once in `init` so the picker keeps its identity.
    private(set) var minOnceDate = Date()
    var event: Event = .folder
    var folderPath = ""
    var folderBookmark: Data?
    var lookaheadHours = 48
    var leadMinutes = 30
    var executionMode: RoutineExecutionMode = .prepareForChat
    var deliveryMode: RoutineDeliveryMode = .islandAndDesk
    var onlyWhenNew = true

    @MainActor init(seed: RoutineEditorSeed) {
        let now = Date()
        onceDate = now.addingTimeInterval(3600)
        switch seed {
        case .blank:
            apply(.customCheck)
        case .fromText(let text):
            if let draft = RoutineUI.parse(text) {
                template = draft.template
                title = draft.title
                instruction = draft.instruction
                load(draft.trigger)
                executionMode = draft.template.isBuiltIn ? .deterministic : .prepareForChat
                deliveryMode = [.calendarRadar, .meetingPrep, .reminderRadar].contains(draft.template) ? .deskOnly : .islandAndDesk
            } else {
                apply(.customCheck)
                instruction = text.trimmingCharacters(in: .whitespacesAndNewlines)
                title = Self.suggestedTitle(from: instruction)
            }
        case .learned(let question, let schedule):
            apply(.customCheck)
            instruction = question
            title = Self.suggestedTitle(from: question)
            load(.schedule(schedule))
        case .edit(let routine):
            existing = routine
            template = routine.template
            title = routine.title
            instruction = routine.instruction
            load(routine.trigger)
            executionMode = routine.executionMode
            deliveryMode = routine.deliveryMode
            onlyWhenNew = routine.onlyWhenNew
        }
        minOnceDate = min(onceDate, now)
    }

    /// The person's own words matter only for their own routines; built-in ones have fixed builders.
    var usesOwnWords: Bool { !template.isBuiltIn }
    /// No answer waits at that time, only the question itself.
    var onlyAsks: Bool { usesOwnWords && executionMode != .localAIReadOnly }

    /// What really happens when the time has come.
    var outcome: String {
        if onlyAsks { return T("At that time your question waits in For You. Click it and Pippa answers.", table: "Today") }
        if usesOwnWords { return T("When it is time, the AI on this Mac answers, without the web. Nothing is sent or changed.", table: "Today") }
        return T("Pippa prepares it quietly and waits for you. Nothing is sent or changed by itself.", table: "Views")
    }

    var canSave: Bool {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if reactive && event == .folder && folderPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        if !reactive && cadence == .specificDays && weekdays.isEmpty { return false }
        return true
    }

    /// Fills sensible values for a template, like the starter routines.
    @MainActor mutating func apply(_ template: ProactiveRoutineTemplate) {
        self.template = template
        let language = RoutineUI.language
        if template == .folderWatch {
            let starter = ProactiveRoutine.watchedFolder(path: folderPath, language: language)
            title = RoutineUI.title(.folderWatch)
            instruction = starter.instruction
            reactive = true
            event = .folder
            executionMode = .deterministic
            deliveryMode = .islandAndDesk
        } else if let starter = ProactiveRoutine.starterPacks(language: language).first(where: { $0.template == template }) {
            title = RoutineUI.title(template)
            instruction = starter.instruction
            load(starter.trigger)
            executionMode = .deterministic
            deliveryMode = starter.deliveryMode
        } else {
            title = ""
            instruction = ""
            reactive = false
            cadence = .daily
            hour = 9; minute = 0
            executionMode = .prepareForChat
            deliveryMode = .islandAndDesk
        }
    }

    /// Derives a clean, short title from the first clause of a custom instruction.
    static func suggestedTitle(from instruction: String) -> String {
        let collapsed = instruction
            .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " .,;:!?"))
        guard !collapsed.isEmpty else { return "" }
        let limit = 40
        let clipped: String
        if collapsed.count <= limit {
            clipped = collapsed
        } else {
            let prefix = String(collapsed.prefix(limit))
            if let lastSpace = prefix.lastIndex(of: " "), prefix.distance(from: prefix.startIndex, to: lastSpace) >= 12 {
                clipped = String(prefix[..<lastSpace])
            } else {
                clipped = prefix
            }
        }
        guard let first = clipped.first else { return "" }
        return first.uppercased() + clipped.dropFirst()
    }

    private mutating func load(_ trigger: ProactiveTrigger) {
        switch trigger {
        case .schedule(let schedule):
            reactive = false
            switch schedule {
            case .daily(let h, let m): cadence = .daily; hour = h; minute = m
            case .weekdays(let h, let m): cadence = .weekdays; hour = h; minute = m
            case .weekly(let days, let h, let m):
                if days == ProactiveSchedule.workWeek { cadence = .weekdays } else if days == Array(1...7) { cadence = .daily } else { cadence = .specificDays }
                weekdays = Set(days); hour = h; minute = m
            case .monthly(let day, let h, let m): cadence = .monthly; dayOfMonth = day; hour = h; minute = m
            case .interval(let minutes): cadence = .interval; intervalMinutes = minutes
            case .once(let date): cadence = .once; onceDate = date
            }
        case .folder(let path, let bookmark):
            reactive = true; event = .folder; folderPath = path; folderBookmark = bookmark
        case .calendarChange(let hours):
            reactive = true; event = .calendarChange; lookaheadHours = hours
        case .upcomingMeeting(let minutes):
            reactive = true; event = .upcomingMeeting; leadMinutes = minutes
        case .reminderDue:
            reactive = true; event = .reminderDue
        }
    }

    var trigger: ProactiveTrigger {
        if reactive {
            switch event {
            case .folder: return .folder(path: folderPath, bookmark: folderBookmark)
            case .calendarChange: return .calendarChange(lookaheadHours: lookaheadHours)
            case .upcomingMeeting: return .upcomingMeeting(leadMinutes: leadMinutes)
            case .reminderDue: return .reminderDue
            }
        }
        switch cadence {
        case .daily: return .schedule(.daily(hour: hour, minute: minute))
        case .weekdays: return .schedule(.weekdays(hour: hour, minute: minute))
        case .specificDays: return .schedule(.weekly(weekdays: Array(weekdays).sorted(), hour: hour, minute: minute))
        case .monthly: return .schedule(.monthly(day: dayOfMonth, hour: hour, minute: minute))
        case .interval: return .schedule(.interval(minutes: intervalMinutes))
        case .once: return .schedule(.once(at: onceDate))
        }
    }

    /// The time of day as a `Date` today, for the time picker.
    var timeOfDay: Date {
        get { Calendar.autoupdatingCurrent.date(bySettingHour: hour, minute: minute, second: 0, of: Date()) ?? Date() }
        set {
            let parts = Calendar.autoupdatingCurrent.dateComponents([.hour, .minute], from: newValue)
            hour = parts.hour ?? hour
            minute = parts.minute ?? minute
        }
    }

    func routine(language: String) -> ProactiveRoutine {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanInstruction = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        let mode: RoutineExecutionMode = template.isBuiltIn ? .deterministic
            : (executionMode == .localAIReadOnly ? .localAIReadOnly : .prepareForChat)
        if var routine = existing {
            routine.title = cleanTitle
            routine.instruction = cleanInstruction.isEmpty ? routine.instruction : cleanInstruction
            routine.trigger = trigger
            routine.executionMode = mode
            routine.deliveryMode = deliveryMode
            routine.onlyWhenNew = onlyWhenNew
            return routine
        }
        return ProactiveRoutine(
            title: cleanTitle,
            instruction: cleanInstruction.isEmpty ? cleanTitle : cleanInstruction,
            template: template,
            trigger: trigger,
            executionMode: mode,
            deliveryMode: deliveryMode,
            enabled: true,
            onlyWhenNew: onlyWhenNew,
            builtInKey: nil,
            createdAt: Date()
        )
    }

    static func intervalChoices(including current: Int) -> [Int] {
        Array(Set([15, 30, 60, 120, 240, current])).sorted()
    }

    static func leadChoices(including current: Int) -> [Int] {
        Array(Set([15, 30, 60, current])).sorted()
    }

    static func lookaheadChoices(including current: Int) -> [Int] {
        Array(Set([24, 48, 168, current])).sorted()
    }

    @MainActor static func durationLabel(_ minutes: Int) -> String {
        if minutes % 60 == 0 {
            let hours = minutes / 60
            return hours == 1 ? T("1 hour", table: "Views") : T("%lld hours", table: "Views", hours)
        }
        return T("%lld min", table: "Views", minutes)
    }

    @MainActor static func lookaheadLabel(_ hours: Int) -> String {
        if hours % 24 == 0 && hours >= 72 { return T("%lld days", table: "Views", hours / 24) }
        return T("%lld h", table: "Views", hours)
    }
}

extension ProactiveRoutineTemplate {
    /// Built-in templates have their own builders on this Mac; follow-ups and custom checks use the person's words.
    var isBuiltIn: Bool { self != .customCheck && self != .followUp }
}
