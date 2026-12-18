import AppKit
import PippaCore
import SwiftUI

/// "For You": two calm tabs — Ready (prepared items waiting for you) and Routines (your routines + 1-click recipes).
/// Nothing here sends or changes anything by itself; every result waits for the person.
struct ProactiveDeskView: View {
    enum DeskTab: Hashable {
        case ready
        case routines
    }

    @ObservedObject var chat: ChatModel
    @ObservedObject var setup: SetupModel
    @ObservedObject private var coordinator = ProactivityCoordinator.shared
    @Environment(\.openRoutineEditor) private var openEditor
    private let tabState: State<DeskTab>
    private let snoozedOpen = State(initialValue: false)
    private let activityOpen = State(initialValue: false)

    init(chat: ChatModel, setup: SetupModel) {
        self.chat = chat
        self.setup = setup
        let coord = ProactivityCoordinator.shared
        let initial: DeskTab = (coord.settings.enabled && !coord.openMatters.isEmpty) ? .ready : .routines
        tabState = State(initialValue: initial)
    }

    private var settings: ProactivitySettings { coordinator.settings }
    private var selectedTab: DeskTab { tabState.wrappedValue }

    /// Routines the person actually enabled, created, ran, or customized (excluding untouched disabled seeds).
    private var yourRoutines: [ProactiveRoutine] {
        coordinator.routines.filter { routine in
            routine.enabled
                || routine.builtInKey == nil
                || routine.lastRunAt != nil
                || abs(routine.updatedAt.timeIntervalSince(routine.createdAt)) > 1
        }
    }

    /// Unused built-in recipes shown under "Turn on in one click".
    private var unusedRecipes: [ProactiveRoutineTemplate] {
        let activeTemplates = Set(yourRoutines.map(\.template))
        return Self.recipeTemplates.filter { !activeTemplates.contains($0) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.x3) {
                header
                tabBar
                if selectedTab == .ready {
                    readyContent.transition(.opacity)
                } else {
                    routinesContent.transition(.opacity)
                }
            }
            .animation(Theme.quick, value: selectedTab)
            .animation(Theme.arrive, value: settings.enabled)
            .animation(Theme.arrive, value: coordinator.openMatters.map(\.id))
            .frame(maxWidth: Layout.column, alignment: .leading)
            .padding(.horizontal, Layout.gutter)
            .padding(.vertical, Space.x4)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.automatic)
        .background(Color(nsColor: Theme.chatTint))
        .onChange(of: settings.enabled) { _, enabled in
            if !enabled { tabState.wrappedValue = .routines }
        }
        .onChange(of: coordinator.openDeskToken) { _, _ in
            if settings.enabled && !coordinator.openMatters.isEmpty {
                tabState.wrappedValue = .ready
            }
        }
    }

    // MARK: Header & Tabs

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: Space.l) {
                titleBlock
                Spacer(minLength: Space.m)
                headerActions
            }
            VStack(alignment: .leading, spacing: Space.l) {
                titleBlock
                headerActions
            }
        }
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(T("For You", table: "Views"))
                .font(Typo.title).foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            pulse
        }
    }

    /// Whether Pippa is watching right now, in one line.
    private var pulse: some View {
        let next = coordinator.nextScheduledSummary
        let (color, text): (Color, String) = {
            if !settings.enabled { return (Theme.ink3, T("Off — turn on a routine below to start", table: "Views")) }
            if coordinator.isFocusActiveNow {
                let base = T("Waiting during Focus", table: "Views")
                return (Theme.need, next.map { base + " · " + $0 } ?? base)
            }
            let base = T("Watching quietly", table: "Views")
            return (Theme.ok, next.map { base + " · " + $0 } ?? base)
        }()
        return HStack(spacing: Space.s) {
            Circle().fill(color).frame(width: 7, height: 7).accessibilityHidden(true)
            Text(text).font(Typo.footnote).foregroundStyle(Theme.ink2).monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var headerActions: some View {
        HStack(spacing: Space.s) {
            GhostButton(title: T("Settings…", table: "App"), symbol: "gearshape") {
                SettingsWindow.shared.show(.general)
            }
            if settings.enabled {
                GhostButton(title: T("Pause", table: "Views"), symbol: "pause") { coordinator.setEnabled(false) }
            } else if coordinator.hasSavedRoutines || !coordinator.routines.isEmpty {
                GhostButton(title: T("Resume", table: "Views"), symbol: "play") { coordinator.setEnabled(true) }
            }
            Button { openEditor(.blank) } label: {
                Label(T("New", table: "Views"), systemImage: "plus")
                    .font(Typo.footnote.weight(.medium))
            }
            .pippa(.primary)
            .help(T("Create a new routine", table: "Views"))
        }
    }

    private var tabBar: some View {
        let openCount = settings.enabled ? coordinator.openMatters.count : 0
        let readyTitle = openCount > 0 ? T("Ready (%lld)", table: "Views", openCount) : T("Ready", table: "Views")
        return Picker(T("For You", table: "Views"), selection: tabState.projectedValue) {
            Text(readyTitle).tag(DeskTab.ready)
            Text(T("Routines", table: "Views")).tag(DeskTab.routines)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Ready tab

    private var readyContent: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            if !settings.enabled {
                HStack(spacing: Space.m) {
                    Image(systemName: "sparkles").foregroundStyle(Theme.accent).accessibilityHidden(true)
                    Text(T("Turn on a routine to let Pippa prepare helpful items here quietly.", table: "Views"))
                        .foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: Space.s)
                    ActionPill(title: T("Browse Routines", table: "Views")) {
                        tabState.wrappedValue = .routines
                    }
                }
                .font(Typo.callout)
                .padding(.horizontal, Space.card).padding(.vertical, Space.l)
                .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            } else if coordinator.openMatters.isEmpty {
                HStack(spacing: Space.m) {
                    Image(systemName: "checkmark.circle").foregroundStyle(Theme.ok).accessibilityHidden(true)
                    Text(T("All caught up. New items will appear here quietly.", table: "Views"))
                        .foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .font(Typo.callout)
                .padding(.horizontal, Space.card).padding(.vertical, Space.l)
                .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            } else {
                ForEach(coordinator.openMatters) { matter in
                    MatterCard(matter: matter, coordinator: coordinator,
                               canRun: setup.canAnswer && !chat.isAnswering)
                        .transition(.opacity)
                }
            }
            if settings.enabled && !coordinator.snoozedMatters.isEmpty { snoozed }
        }
    }

    private var snoozed: some View {
        DisclosureGroup(isExpanded: snoozedOpen.projectedValue) {
            VStack(spacing: 0) {
                ForEach(Array(coordinator.snoozedMatters.enumerated()), id: \.element.id) { index, matter in
                    if index > 0 { SettingsDivider() }
                    HStack(spacing: Space.ml) {
                        Image(systemName: "moon.zzz").font(Typo.footnote).foregroundStyle(Theme.ink3).frame(width: 18)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: Space.xxs) {
                            Text(matter.title).font(Typo.callout).foregroundStyle(Theme.ink).lineLimit(1)
                            if let until = matter.snoozedUntil {
                                Text(T("Back %@", table: "Views", RoutineUI.dayAndTime(until)))
                                    .font(Typo.caption).foregroundStyle(Theme.ink3).monospacedDigit()
                            }
                        }
                        Spacer(minLength: Space.m)
                        GhostButton(title: T("Open in Chat", table: "Views"), symbol: "bubble.left") {
                            coordinator.openInChat(matter, autoSend: false, surface: .panel)
                        }
                        GhostButton(title: T("Done", table: "Island"), symbol: "checkmark") {
                            coordinator.markDone(matter, surface: .panel)
                        }
                    }
                    .padding(.horizontal, Space.card).padding(.vertical, Space.ml)
                }
            }
            .raised(Radius.card)
            .padding(.top, Space.m)
        } label: {
            Text(T("Snoozed (%lld)", table: "Views", coordinator.snoozedMatters.count))
                .font(Typo.callout.weight(.medium)).foregroundStyle(Theme.ink2).monospacedDigit()
        }
    }

    // MARK: Routines tab

    private static let recipeTemplates: [ProactiveRoutineTemplate] = [
        .morningBrief, .eveningPreview, .weeklyReview, .folderWatch, .meetingPrep, .calendarRadar, .reminderRadar,
    ]

    private var routinesContent: some View {
        let configured = yourRoutines
        let unused = unusedRecipes
        return VStack(alignment: .leading, spacing: Space.x3) {
            if configured.isEmpty {
                Text(T("Pippa prepares things quietly on your Mac and places them here. She never sends or changes anything without you.", table: "Views"))
                    .font(Typo.callout).foregroundStyle(Theme.ink2).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: Space.l) {
                    sectionTitle(T("Your routines", table: "Views"))
                    VStack(spacing: 0) {
                        ForEach(Array(configured.enumerated()), id: \.element.id) { index, routine in
                            if index > 0 { SettingsDivider() }
                            RoutineRow(routine: routine, coordinator: coordinator,
                                       running: coordinator.runningRoutineIDs.contains(routine.id),
                                       edit: { openEditor(.edit(routine)) })
                        }
                    }
                    .raised(Radius.card)
                }
            }

            if !unused.isEmpty {
                VStack(alignment: .leading, spacing: Space.l) {
                    sectionTitle(T("Turn on in one click", table: "Views"))
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: Space.l)], spacing: Space.l) {
                        ForEach(unused, id: \.self) { template in
                            RecipeCard(template: template) {
                                coordinator.activateStarterPack(template)
                            }
                        }
                    }
                }
            }

            if !coordinator.recentRuns.isEmpty { activitySection }
        }
    }

    // MARK: Recent activity

    private var activitySection: some View {
        DisclosureGroup(isExpanded: activityOpen.projectedValue) {
            VStack(spacing: 0) {
                ForEach(Array(coordinator.recentRuns.enumerated()), id: \.element.id) { index, run in
                    if index > 0 { SettingsDivider() }
                    HStack(spacing: Space.ml) {
                        Text(run.routineTitle).font(Typo.callout).foregroundStyle(Theme.ink).lineLimit(1)
                        Spacer(minLength: Space.m)
                        Text(RoutineUI.outcomeLabel(run.outcome)).font(Typo.footnote).foregroundStyle(Theme.ink2)
                        Text(RoutineUI.relative(run.finishedAt)).font(Typo.caption).foregroundStyle(Theme.ink3)
                            .monospacedDigit().frame(minWidth: 70, alignment: .trailing)
                    }
                    .padding(.horizontal, Space.card).padding(.vertical, Space.m)
                    .accessibilityElement(children: .combine)
                }
            }
            .raised(Radius.card)
            .padding(.top, Space.m)
        } label: {
            Text(T("Recent activity", table: "Views")).font(Typo.callout.weight(.medium)).foregroundStyle(Theme.ink2)
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(Typo.headline).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Pieces

/// One 1-click recipe card: what it prepares, when it runs, and one click to turn it on.
private struct RecipeCard: View {
    var template: ProactiveRoutineTemplate
    var activate: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.ml) {
            HStack(alignment: .top, spacing: Space.ml) {
                RoutineIcon(template: template)
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(RoutineUI.title(template)).font(Typo.headline).foregroundStyle(Theme.ink)
                    Text(RoutineUI.explanation(template)).font(Typo.callout).foregroundStyle(Theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            Spacer(minLength: 0)
            HStack(spacing: Space.s) {
                Label(RoutineUI.cadence(template), systemImage: "clock")
                    .font(Typo.caption).foregroundStyle(Theme.ink3).monospacedDigit().lineLimit(1)
                Spacer(minLength: Space.s)
                ActionPill(title: T("Turn on", table: "Views"), action: activate)
                    .accessibilityLabel(T("Turn on %@", table: "Views", RoutineUI.title(template)))
            }
        }
        .padding(Space.card)
        .frame(maxWidth: .infinity, minHeight: 132, alignment: .topLeading)
        .raised(Radius.card)
    }
}

/// A routine's symbol in a calm semantic tinted well.
struct RoutineIcon: View {
    var template: ProactiveRoutineTemplate
    var size: CGFloat = 30

    var body: some View {
        let tint = RoutineUI.tint(template)
        Image(systemName: RoutineUI.icon(template))
            .font(Typo.callout.weight(.medium)).foregroundStyle(tint.foreground)
            .frame(width: size, height: size)
            .background(tint.background, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// The look of `ActionPill` for a menu's label ("⋯").
private struct PillLabel<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .font(Typo.footnote.weight(.medium)).foregroundStyle(Theme.ink)
            .lineLimit(1)
            .padding(.horizontal, Space.ml).frame(height: 26)
            .background(Theme.fill2, in: Capsule())
            .contentShape(Capsule())
    }
}

/// One prepared item: what it is, the summary, contextual delight actions, files, and 2 buttons + "⋯".
private struct MatterCard: View {
    var matter: ProactiveMatter
    var coordinator: ProactivityCoordinator
    var canRun: Bool
    private let expandedState = State(initialValue: false)

    private var isLong: Bool {
        matter.summary.count > 360 || matter.summary.filter { $0 == "\n" }.count >= 6
    }

    private var isPrepareForChat: Bool {
        coordinator.ownerRoutine(for: matter)?.executionMode == .prepareForChat
    }

    private var isMeetingPrep: Bool {
        matter.matterKey.hasPrefix("meeting-prep:")
            || matter.sourceRef == "routine:meeting-prep"
            || coordinator.ownerRoutine(for: matter)?.template == .meetingPrep
    }

    private var meetingCallURL: URL? {
        guard isMeetingPrep,
              let url = UpcomingMeetingPrepBuilder.extractJoinLineURL(from: matter.summary),
              PippaMCPBrowserTool.isAllowedURL(url)
        else { return nil }
        return url
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(spacing: Space.s) {
                Label(RoutineUI.kindLabel(matter.kind), systemImage: RoutineUI.kindIcon(matter.kind))
                    .font(Typo.caption.weight(.semibold)).foregroundStyle(Theme.accent)
                Spacer(minLength: Space.m)
                Text(RoutineUI.relative(matter.updatedAt)).font(Typo.caption).foregroundStyle(Theme.ink3).monospacedDigit()
            }
            Text(matter.title).font(Typo.headline).foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            if !matter.summary.isEmpty {
                Text(matter.summary)
                    .font(Typo.callout).foregroundStyle(Theme.ink2).lineSpacing(2)
                    .lineLimit(expandedState.wrappedValue ? nil : 6)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if isLong {
                    Button(expandedState.wrappedValue ? T("Show less", table: "Views") : T("Show more", table: "Views")) {
                        withAnimation(Theme.arrive) { expandedState.wrappedValue.toggle() }
                    }
                    .pippa(.quiet).font(Typo.footnote)
                }
            }
            if !matter.preparedFiles.isEmpty { files }
            if matter.kind == .watchedFile { watchedFileChips }
            actions.padding(.top, Space.xs)
        }
        .padding(Space.card)
        .frame(maxWidth: .infinity, alignment: .leading)
        .raised(Radius.card)
    }

    private var files: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Space.s) {
                ForEach(matter.preparedFiles, id: \.self) { path in
                    let url = URL(fileURLWithPath: path)
                    NativeFilePreviewButton(url: url) {
                        HStack(spacing: Space.s) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                                .resizable().frame(width: 16, height: 16)
                                .accessibilityHidden(true)
                            Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                .frame(maxWidth: 180, alignment: .leading)
                        }
                        .font(Typo.footnote).foregroundStyle(Theme.ink)
                        .padding(.horizontal, Space.m).frame(height: 28)
                        .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
                        .contentShape(Rectangle())
                    }
                }
            }
        }
    }

    /// Quiet 1-click chips for watched files: explain in plain words or pull out deadlines right away.
    private var watchedFileChips: some View {
        HStack(spacing: Space.s) {
            DelightChip(title: T("Explain simply", table: "Views"), symbol: "text.alignleft") {
                coordinator.openInChat(
                    matter,
                    promptOverride: T("Explain this document in plain words and tell me if I need to do anything.", table: "Views"),
                    autoSend: canRun,
                    surface: .panel
                )
            }
            DelightChip(title: T("Find deadlines", table: "Views"), symbol: "calendar.badge.clock") {
                coordinator.openInChat(
                    matter,
                    promptOverride: T("Find any dates, deadlines, amounts due, or notice periods in this document.", table: "Views"),
                    autoSend: canRun,
                    surface: .panel
                )
            }
        }
    }

    private var actions: some View {
        HStack(spacing: Space.s) {
            if isPrepareForChat {
                ActionPill(title: T("Ask Pippa", table: "App"), primary: true) {
                    coordinator.openInChat(matter, autoSend: canRun, surface: .panel)
                }
            } else {
                ActionPill(title: T("Open in Chat", table: "Views"), primary: true) {
                    coordinator.openInChat(matter, autoSend: false, surface: .panel)
                }
            }
            if let callURL = meetingCallURL {
                ActionPill(title: T("Join Call", table: "Views")) {
                    NSWorkspace.shared.open(callURL)
                }
            }
            ActionPill(title: T("Done", table: "Island")) {
                coordinator.markDone(matter, surface: .panel)
            }
            Menu {
                Button(T("Later (3 hours)", table: "Views")) { coordinator.snooze(matter, hours: 3, surface: .panel) }
                Button(T("Later (Tomorrow morning)", table: "Views")) { coordinator.snoozeUntilTomorrowMorning(matter, surface: .panel) }
                Divider()
                Button(T("Mute these", table: "Views")) { coordinator.muteKind(matter.kind, dismissing: matter, surface: .panel) }
                Button(T("Dismiss", table: "Views")) { coordinator.dismissMatter(matter, surface: .panel) }
            } label: {
                PillLabel { Image(systemName: "ellipsis") }
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help(T("More", table: "Views"))
            .accessibilityLabel(T("More", table: "Views"))
            Spacer(minLength: 0)
        }
    }
}

private struct DelightChip: View {
    var title: String
    var symbol: String
    var action: () -> Void
    private let hoverState = State(initialValue: false)

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(Typo.caption.weight(.medium))
                .foregroundStyle(hoverState.wrappedValue ? Theme.ink : Theme.ink2)
                .padding(.horizontal, Space.m).frame(height: 24)
                .background(hoverState.wrappedValue ? Theme.fill2 : Theme.fill, in: Capsule())
                .overlay { Capsule().strokeBorder(Theme.hairline, lineWidth: 1) }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering } }
    }
}

/// One routine in "Your routines": clicking anywhere on the row opens the editor directly; trailing switch toggles it.
private struct RoutineRow: View {
    var routine: ProactiveRoutine
    var coordinator: ProactivityCoordinator
    var running: Bool
    var edit: () -> Void
    private let hoverState = State(initialValue: false)

    private var displayTitle: String {
        RoutineUI.displayTitle(for: routine)
    }

    var body: some View {
        HStack(spacing: Space.ml) {
            Button(action: edit) {
                HStack(spacing: Space.ml) {
                    RoutineIcon(template: routine.template, size: 28)
                        .opacity(routine.enabled ? 1 : 0.55)
                    VStack(alignment: .leading, spacing: Space.xxs) {
                        Text(displayTitle).font(Typo.callout.weight(.medium)).foregroundStyle(Theme.ink).lineLimit(1)
                        Text(routine.humanTriggerSummary(language: RoutineUI.language))
                            .font(Typo.footnote).foregroundStyle(Theme.ink2).monospacedDigit().lineLimit(1)
                        status
                    }
                    .layoutPriority(1)
                    Spacer(minLength: Space.m)
                    if running {
                        SpinRing(size: 12, lineWidth: 1.6)
                            .accessibilityLabel(T("Running…", table: "Views"))
                    }
                    Image(systemName: "chevron.right")
                        .font(Typo.caption.weight(.semibold))
                        .foregroundStyle(hoverState.wrappedValue ? Theme.ink2 : Theme.ink3)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Toggle(displayTitle, isOn: Binding(get: { routine.enabled },
                                                set: { coordinator.toggleRoutine(routine.id, enabled: $0) }))
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
        .padding(.horizontal, Space.card).padding(.vertical, Space.ml)
        .background(hoverState.wrappedValue ? Theme.rowHover : .clear)
        .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering } }
        .contextMenu {
            Button(T("Run now", table: "Views")) { coordinator.runRoutineNow(routine.id) }
                .disabled(running || !coordinator.settings.enabled || !routine.enabled)
            Button(T("Edit…", table: "Views"), action: edit)
            Divider()
            Button(T("Delete", table: "Views"), role: .destructive) { coordinator.deleteRoutine(routine.id) }
        }
    }

    private var status: some View {
        HStack(spacing: Space.s) {
            Text(statusText).font(Typo.caption).foregroundStyle(Theme.ink3).monospacedDigit().lineLimit(1)
            if routine.executionMode == .localAIReadOnly {
                Text(T("Checks quietly on this Mac", table: "Views"))
                    .font(Typo.caption.weight(.medium)).foregroundStyle(Theme.ink2)
                    .padding(.horizontal, Space.s).frame(height: 18)
                    .background(Theme.fill2, in: Capsule())
                    .lineLimit(1).fixedSize()
            }
        }
    }

    private var statusText: String {
        guard routine.enabled else { return T("Off", table: "Views") }
        if running { return T("Running…", table: "Views") }
        switch routine.lastOutcome {
        case .prepared?:
            if let date = routine.lastRunAt { return T("Prepared · %@", table: "Views", RoutineUI.relative(date)) }
            return T("Prepared", table: "Views")
        case .silent?: return T("Quiet — nothing new", table: "Views")
        case .held?: return T("Waiting", table: "Views")
        case .failed?: return T("Couldn’t run", table: "Views")
        case .skipped?: return T("Skipped", table: "Views")
        case nil:
            if let next = routine.nextRunAt { return T("Next: %@", table: "Views", RoutineUI.dayAndTime(next)) }
            return T("Watching", table: "Views")
        }
    }
}

// MARK: - Words and symbols

/// Plain words and calm symbols for routines and what they prepare, shared by the desk, the editor and the welcome.
@MainActor
enum RoutineUI {
    /// The language Pippa's UI runs in.
    static var language: String {
        (Bundle.module.preferredLocalizations.first ?? "en").lowercased().hasPrefix("de") ? "de" : "en"
    }

    static var locale: Locale { Locale(identifier: language) }

    static func parse(_ text: String) -> ParsedRoutineDraft? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return RoutineNaturalLanguageParser.parse(trimmed, language: language)
    }

    static func icon(_ template: ProactiveRoutineTemplate) -> String {
        switch template {
        case .morningBrief: "sun.horizon"
        case .eveningPreview: "moon.stars"
        case .weeklyReview: "calendar"
        case .folderWatch: "doc.text.magnifyingglass"
        case .calendarRadar: "calendar.badge.clock"
        case .meetingPrep: "person.2"
        case .reminderRadar: "bell"
        case .followUp: "arrow.turn.down.right"
        case .customCheck: "repeat"
        }
    }

    static func tint(_ template: ProactiveRoutineTemplate) -> Theme.DiscoveryTint {
        switch template {
        case .morningBrief, .eveningPreview: .document
        case .weeklyReview, .calendarRadar, .meetingPrep: .calendar
        case .reminderRadar: .mail
        case .folderWatch: .pdf
        case .followUp, .customCheck: .neutral
        }
    }

    static func title(_ template: ProactiveRoutineTemplate) -> String {
        switch template {
        case .morningBrief: T("Morning Overview", table: "Views")
        case .eveningPreview: T("Evening Preview", table: "Views")
        case .weeklyReview: T("Weekly Reset", table: "Views")
        case .folderWatch: T("Invoice & Letter Catcher", table: "Views")
        case .calendarRadar: T("Calendar Changes", table: "Views")
        case .meetingPrep: T("Before Meetings", table: "Views")
        case .reminderRadar: T("Due Reminders", table: "Views")
        case .followUp: T("Follow-up", table: "Views")
        case .customCheck: T("Custom", table: "Views")
        }
    }

    /// Default titles seeded by `ProactiveRoutine.starterPacks` and `ProactiveRoutine.watchedFolder` (EN & DE).
    static func isDefaultSeededTitle(_ title: String, for template: ProactiveRoutineTemplate) -> Bool {
        switch template {
        case .morningBrief: return title == "Morning Brief" || title == "Morgenbrief"
        case .eveningPreview: return title == "Evening Preview" || title == "Abendvorschau"
        case .weeklyReview: return title == "Weekly Review" || title == "Wochenüberblick"
        case .folderWatch: return title == "Watch Folder" || title == "Ordner beobachten"
        case .calendarRadar: return title == "Calendar Radar" || title == "Terminradar"
        case .meetingPrep: return title == "Meeting Prep" || title == "Termin-Vorbereitung"
        case .reminderRadar: return title == "Reminder Radar" || title == "Erinnerungsradar"
        case .followUp, .customCheck: return false
        }
    }

    /// Uses the friendly gallery title for untouched built-in routines so "Turn on" matches "Your routines" seamlessly.
    static func displayTitle(for routine: ProactiveRoutine) -> String {
        if routine.template.isBuiltIn && isDefaultSeededTitle(routine.title, for: routine.template) {
            return title(routine.template)
        }
        return routine.title
    }

    static func explanation(_ template: ProactiveRoutineTemplate) -> String {
        switch template {
        case .morningBrief: T("Your day at a glance: appointments, due reminders and open items.", table: "Views")
        case .eveningPreview: T("What’s on tomorrow and what is still open today.", table: "Views")
        case .weeklyReview: T("The next seven days: busy days, overlaps and overdue reminders.", table: "Views")
        case .folderWatch: T("Spots new letters, bills, or PDFs in a folder you pick so you don’t miss deadlines.", table: "Views")
        case .calendarRadar: T("Lets you know when an appointment is added, moved, or changes place.", table: "Views")
        case .meetingPrep: T("Time, place and matching reminders before an appointment.", table: "Views")
        case .reminderRadar: T("Lets you know when reminders become overdue or due today.", table: "Views")
        case .followUp: T("Comes back to something on a day you choose.", table: "Views")
        case .customCheck: T("Your own check, in your own words.", table: "Views")
        }
    }

    /// When a recipe runs, in a few words.
    static func cadence(_ template: ProactiveRoutineTemplate) -> String {
        switch template {
        case .morningBrief: T("Every day at 08:00", table: "Views")
        case .eveningPreview: T("Every day at 18:00", table: "Views")
        case .weeklyReview: T("Sundays at 18:00", table: "Views")
        case .folderWatch: T("When new files arrive", table: "Views")
        case .calendarRadar: T("When appointments change", table: "Views")
        case .meetingPrep: T("30 min before appointments", table: "Views")
        case .reminderRadar: T("When reminders come due", table: "Views")
        case .followUp, .customCheck: T("When you choose", table: "Views")
        }
    }

    static func kindLabel(_ kind: ProactiveMatterKind) -> String {
        switch kind {
        case .morningBrief: T("Morning overview", table: "Views")
        case .watchedFile: T("New file", table: "Views")
        case .followUp: T("Follow-up", table: "Views")
        case .routine: T("Routine", table: "Views")
        case .calendarChange: T("Calendar change", table: "Views")
        case .reminderDue: T("Due reminder", table: "Views")
        }
    }

    static func kindIcon(_ kind: ProactiveMatterKind) -> String {
        switch kind {
        case .morningBrief: "sun.horizon"
        case .watchedFile: "folder"
        case .followUp: "arrow.turn.down.right"
        case .routine: "repeat"
        case .calendarChange: "calendar"
        case .reminderDue: "bell"
        }
    }

    static func outcomeLabel(_ outcome: RoutineRunOutcome) -> String {
        switch outcome {
        case .prepared: T("Prepared", table: "Views")
        case .silent: T("Nothing new", table: "Views")
        case .held: T("Waiting", table: "Views")
        case .skipped: T("Skipped", table: "Views")
        case .failed: T("Couldn’t run", table: "Views")
        }
    }

    /// "2 hours ago", "in 3 hours".
    static func relative(_ date: Date, now: Date = Date()) -> String {
        if abs(date.timeIntervalSince(now)) < 60 { return T("Just now", table: "Views") }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: now)
    }

    /// "Thu 08:00", or "08:00" for today.
    static func dayAndTime(_ date: Date) -> String {
        // 24-hour like the routines' own sentences ("Every day at 18:00"), whatever the locale's clock.
        let parts = Calendar.autoupdatingCurrent.dateComponents([.hour, .minute], from: date)
        let time = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        if Calendar.autoupdatingCurrent.isDateInToday(date) { return time }
        return date.formatted(Date.FormatStyle(locale: locale).weekday(.abbreviated)) + " " + time
    }
}
