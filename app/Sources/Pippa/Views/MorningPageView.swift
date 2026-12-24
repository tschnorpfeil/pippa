import AppKit
import PippaCore
import SwiftUI

/// For You in the morning: what needs the person, what is prepared, what Pippa watches. One item is in hand and shows
/// everything about itself; the others are one line each, so many stay calm. A real list, because only that gives the
/// trackpad its swipes.
struct MorningPageView<Header: View>: View {
    @ObservedObject var chat: ChatModel
    @ObservedObject var setup: SetupModel
    var showRoutines: () -> Void
    @ViewBuilder var header: Header
    @ObservedObject private var coordinator = ProactivityCoordinator.shared
    @StateObject private var desk = MorningDesk()
    private let unfoldedState = State<Set<String>>(initialValue: [])
    private let laterOpen = State(initialValue: false)

    /// More than this in one part folds behind "Show %lld more".
    static var fold: Int { 6 }

    private var canRun: Bool { setup.canAnswer && !chat.isAnswering }

    var body: some View {
        GeometryReader { geometry in
            let isNarrow = geometry.size.width < 560
            ScrollViewReader { proxy in
                List {
                    header.padding(.top, Space.x4 - Space.s).padding(.bottom, Space.l).deskRow()
                    content(isNarrow: isNarrow)
                    Color.clear.frame(height: Space.x4).deskRow()
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .environment(\.defaultMinListRowHeight, 1)
                .animation(Theme.arrive, value: coordinator.openMatters.map(\.id))
                .animation(Theme.move, value: desk.current?.id)
                .onChange(of: desk.picked) { _, id in
                    if let id { withAnimation(Theme.move) { proxy.scrollTo(id) } }
                }
            }
        }
        .overlay(alignment: .bottom) { undoBar }
        .background(KeyCatcher { event in
            guard let key = MorningDesk.key(for: event) else { return false }
            // Held down, a key answers one item, not one after another; only the arrows go on.
            if event.isARepeat, key != .next, key != .previous { return true }
            return desk.press(key) { MatterActions(matter: $0, coordinator: coordinator, canRun: canRun).main.run() }
        })
        .onDisappear { desk.leave() }
    }

    @ViewBuilder private func content(isNarrow: Bool) -> some View {
        let page = desk.page
        if !coordinator.settings.enabled, !coordinator.isPaused {
            notice(symbol: "sparkles", title: T("Pippa isn’t preparing anything yet", table: "Today"),
                   text: T("Turn on a routine to let Pippa prepare helpful items here quietly.", table: "Views"),
                   button: T("Browse Routines", table: "Views"), action: showRoutines)
        } else {
            if coordinator.couldNotRead {
                notice(symbol: "exclamationmark.triangle", title: T("Pippa couldn’t open what she prepared", table: "Today"),
                       text: T("Try again in a moment. If it stays like this, restart Pippa.", table: "Today"),
                       button: T("Try Again", table: "App"), action: coordinator.readAgain)
            } else if page.all.isEmpty {
                notice(symbol: "checkmark.circle", title: T("Nothing needs you right now", table: "Today"),
                       text: coordinator.isPaused ? T("Pippa prepares something again once you resume.", table: "Today")
                           : T("What Pippa prepares next will appear here quietly.", table: "Today"))
            }
            part("needs", T("Needs you", table: "Today"), page.needsYou, isNarrow)
            part("prepared", T("Prepared for you", table: "Today"), page.prepared, isNarrow)
            watching
            if !coordinator.snoozedMatters.isEmpty { later.padding(.top, Space.xs).deskRow() }
        }
    }

    @ViewBuilder private func part(_ id: String, _ title: String, _ matters: [ProactiveMatter], _ isNarrow: Bool) -> some View {
        if !matters.isEmpty {
            sectionTitle(title, count: matters.count)
            let isOpen = unfoldedState.wrappedValue.contains(id) || matters.count <= Self.fold + 1
            // The one in hand is never folded away.
            let shown = isOpen ? matters : matters.enumerated().filter { $0.offset < Self.fold || $0.element.id == desk.current?.id }.map(\.element)
            ForEach(shown) { matter in
                MatterCard(matter: matter, desk: desk, coordinator: coordinator, isInHand: matter.id == desk.current?.id, isNarrow: isNarrow, canRun: canRun)
                    .id(matter.id)
                    .deskRow()
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        Button(T("Done", table: "Island")) { desk.done(matter) }.tint(Theme.ok)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        ForEach(desk.laterChoices) { choice in
                            Button(choice.title(language: RoutineUI.language)) { desk.later(matter, choice) }.tint(Theme.accentFill)
                        }
                    }
            }
            if !isOpen {
                Button(T("Show %lld more", table: "Today", matters.count - shown.count)) {
                    withAnimation(Theme.arrive) { _ = unfoldedState.wrappedValue.insert(id) }
                }
                .pippa(.quiet).font(Typo.footnote.weight(.medium))
                .padding(.leading, Space.card)
                .deskRow()
            }
        }
    }

    private func sectionTitle(_ text: String, count: Int? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            Text(text).font(Typo.headline).foregroundStyle(Theme.ink)
            if let count, count > 1 { Text(verbatim: "\(count)").font(Typo.figure).foregroundStyle(Theme.ink2) }
        }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
        .padding(.top, Space.l).padding(.bottom, Space.xxs)
        .deskRow()
    }

    private func notice(symbol: String, title: String, text: String, button: String? = nil, action: @escaping () -> Void = {}) -> some View {
        VStack(spacing: Space.m) {
            Image(systemName: symbol).font(.system(size: 26, weight: .regular)).foregroundStyle(Theme.ink3).accessibilityHidden(true)
            Text(title).font(Typo.headline).foregroundStyle(Theme.ink).multilineTextAlignment(.center)
            Text(text).font(Typo.callout).foregroundStyle(Theme.ink2).lineSpacing(2).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 420)
            if let button { ActionPill(title: button, primary: true, action: action).padding(.top, Space.xs) }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Space.x4)
        .accessibilityElement(children: .contain)
        .deskRow()
    }

    // MARK: What she watches

    /// One line that leads to the routines, and says when one of them didn't work. Paused, she watches nothing.
    @ViewBuilder private var watching: some View {
        let routines = coordinator.settings.enabled ? coordinator.routines.filter(\.enabled) : []
        let failed = routines.filter { $0.lastOutcome == .failed && !coordinator.runningRoutineIDs.contains($0.id) }.count
        if !routines.isEmpty {
            Button(action: showRoutines) {
                HStack(spacing: Space.s) {
                    Text(T("Pippa is watching (%lld)", table: "Today", routines.count))
                    if failed > 0 {
                        Label(T("%lld didn’t work last time", table: "Today", failed), systemImage: "exclamationmark.triangle").foregroundStyle(Theme.need)
                    }
                    Image(systemName: "chevron.right").font(Typo.caption.weight(.semibold)).accessibilityHidden(true)
                }
                .quietLine()
            }
            .buttonStyle(.plain)
            .padding(.top, Space.l)
            .deskRow()
        }
    }

    // MARK: Later

    private var later: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Button { withAnimation(Theme.arrive) { laterOpen.wrappedValue.toggle() } } label: {
                HStack(spacing: Space.s) {
                    Text(T("Snoozed (%lld)", table: "Views", coordinator.snoozedMatters.count))
                    Image(systemName: "chevron.right").font(Typo.caption.weight(.semibold))
                        .rotationEffect(.degrees(laterOpen.wrappedValue ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .quietLine()
            }
            .buttonStyle(.plain)
            .accessibilityValue(laterOpen.wrappedValue ? T("Open", table: "Today") : T("Closed", table: "Today"))
            if laterOpen.wrappedValue { VStack(spacing: 0) {
                ForEach(Array(coordinator.snoozedMatters.enumerated()), id: \.element.id) { index, matter in
                    if index > 0 { SettingsDivider() }
                    HStack(spacing: Space.ml) {
                        Image(systemName: "moon.zzz").font(Typo.footnote).foregroundStyle(Theme.ink2).frame(width: 18)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: Space.xxs) {
                            Text(matter.title).font(Typo.callout).foregroundStyle(Theme.ink).lineLimit(1)
                            if let until = matter.snoozedUntil {
                                Text(T("Back %@", table: "Views", RoutineUI.dayAndTime(until)))
                                    .font(Typo.caption).foregroundStyle(Theme.ink2).monospacedDigit()
                            }
                        }
                        Spacer(minLength: Space.m)
                        ActionPill(title: T("Open in Chat", table: "Views")) { coordinator.openInChat(matter, autoSend: false, surface: .panel) }
                        ActionPill(title: T("Done", table: "Island")) { desk.done(matter) }
                    }
                    .padding(.horizontal, Space.card).padding(.vertical, Space.m)
                }
            }
            .surface() }
        }
    }

    // MARK: Undo

    @ViewBuilder private var undoBar: some View {
        Group {
            if let receipt = desk.receipt {
                HStack(spacing: Space.l) {
                    Text(Self.words(receipt)).font(Typo.callout).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.middle)
                    Button(T("Undo", table: "App")) { desk.undo() }.pippa(.quiet).font(Typo.callout.weight(.semibold))
                        .help("⌘Z")
                }
                .bar()
                .onAppear { AccessibilityNotification.Announcement(Self.words(receipt)).post() }
                .id(receipt.id)
            } else if desk.failed {
                Text(T("That couldn’t be saved. The item is back in the list.", table: "Today"))
                    .font(Typo.callout).foregroundStyle(Theme.ink).bar()
            }
        }
        .animation(Theme.arrive, value: desk.receipt?.id)
        .animation(Theme.arrive, value: desk.failed)
    }

    private static func words(_ receipt: MorningDesk.Receipt) -> String {
        switch receipt.kind {
        case .done: T("Done: %@", table: "Today", receipt.title)
        case .later(let date): T("Back %@: %@", table: "Today", RoutineUI.dayAndTime(date), receipt.title)
        case .hidden: T("Dismissed: %@", table: "Today", receipt.title)
        }
    }
}

private extension View {
    /// A row of the page: the list's own lines, colours and insets are out of the way.
    func deskRow() -> some View {
        frame(maxWidth: Layout.column, alignment: .leading)
            .frame(maxWidth: .infinity)
            .listRowInsets(EdgeInsets(top: Space.xs, leading: Layout.gutter, bottom: Space.xs, trailing: Layout.gutter))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }

    /// A line below the items that opens something.
    func quietLine() -> some View {
        font(Typo.callout.weight(.medium)).monospacedDigit().foregroundStyle(Theme.ink2).contentShape(Rectangle())
    }

    /// `raised` without its shadow: a list cuts it off at the edge of the row.
    func surface(lifted: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
        return background(Theme.chatCard, in: shape)
            .overlay { shape.strokeBorder(lifted ? Theme.hairlineLifted : Theme.hairline, lineWidth: 1).allowsHitTesting(false) }
    }

    func bar() -> some View {
        padding(.horizontal, Space.xl).padding(.vertical, Space.ml)
            .raised(Radius.card, lifted: true)
            .frame(maxWidth: 480)
            .padding(.horizontal, Layout.gutter).padding(.bottom, Space.xxl)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// What can be done with an item, its main action first. Everything here opens or asks; nothing is sent or changed.
@MainActor
struct MatterActions {
    struct Action: Identifiable {
        let title: String
        var hint = ""
        let run: () -> Void
        var id: String { title }
    }

    let main: Action
    let others: [Action]

    init(matter: ProactiveMatter, coordinator: ProactivityCoordinator, canRun: Bool) {
        func ask(_ title: String, _ prompt: String) -> Action {
            Action(title: title) { coordinator.openInChat(matter, promptOverride: prompt, autoSend: canRun, surface: .panel) }
        }
        let open = Action(title: T("Open in Chat", table: "Views")) { coordinator.openInChat(matter, autoSend: false, surface: .panel) }
        if matter.kind == .watchedFile {
            main = ask(T("Explain simply", table: "Views"), T("Explain this document in plain words and tell me if I need to do anything.", table: "Views"))
            others = [ask(T("Find deadlines", table: "Views"), T("Find any dates, deadlines, amounts due, or notice periods in this document.", table: "Views")), open]
        } else if let link = Self.meetingLink(matter, coordinator) {
            // Anyone can put a link into an invitation: only a service Pippa knows gets the main button.
            let isKnown = UpcomingMeetingPrepBuilder.isKnownMeetingService(link.host() ?? "")
            let join = Action(title: isKnown ? T("Join", table: "Today") : T("Open Link", table: "Today"), hint: T("Opens %@", table: "Today", link.host() ?? "")) {
                NSWorkspace.shared.open(link)
            }
            main = isKnown ? join : open
            others = isKnown ? [open] : [join]
        } else if coordinator.ownerRoutine(for: matter)?.executionMode == .prepareForChat {
            main = Action(title: T("Ask Pippa", table: "App")) { coordinator.openInChat(matter, autoSend: canRun, surface: .panel) }
            others = []
        } else {
            main = open
            others = []
        }
    }

    private static func meetingLink(_ matter: ProactiveMatter, _ coordinator: ProactivityCoordinator) -> URL? {
        guard matter.matterKey.hasPrefix("meeting-prep:") || matter.sourceRef == "routine:meeting-prep"
                || coordinator.ownerRoutine(for: matter)?.template == .meetingPrep,
              let url = UpcomingMeetingPrepBuilder.extractJoinLineURL(from: matter.summary),
              PippaMCPBrowserTool.isAllowedURL(url) else { return nil }
        return url
    }
}

/// One prepared item. In hand: the summary, its files and all buttons. Otherwise one line with its main action.
private struct MatterCard: View {
    var matter: ProactiveMatter
    @ObservedObject var desk: MorningDesk
    var coordinator: ProactivityCoordinator
    var isInHand: Bool
    var isNarrow: Bool
    var canRun: Bool
    private let expandedState = State(initialValue: false)

    private var actions: MatterActions { MatterActions(matter: matter, coordinator: coordinator, canRun: canRun) }
    private var isLong: Bool { matter.summary.count > 360 || matter.summary.filter { $0 == "\n" }.count >= 6 }

    var body: some View {
        let actions = self.actions
        VStack(alignment: .leading, spacing: Space.m) {
            if isInHand { open(actions) } else { line(actions) }
        }
        .padding(.horizontal, Space.card).padding(.vertical, isInHand ? Space.card : Space.ml)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface(lifted: isInHand)
        .contentShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .onTapGesture { if !isInHand { desk.pick(matter.id) } }
        .contextMenu { menu(actions) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(RoutineUI.kindLabel(matter.kind) + ", " + matter.title)
        .accessibilityAction(named: T("Done", table: "Island")) { desk.done(matter) }
        .accessibilityAction(named: T("Later", table: "Island")) { desk.later(matter) }
        .accessibilityAction(named: T("Show details", table: "Today")) { desk.pick(matter.id) }
    }

    private func line(_ actions: MatterActions) -> some View {
        HStack(spacing: Space.ml) {
            Image(systemName: RoutineUI.kindIcon(matter.kind)).font(Typo.callout.weight(.medium)).foregroundStyle(Theme.ink2).frame(width: 18)
                .accessibilityHidden(true)
            // In a narrow window the words need the whole width: the buttons stand below them.
            VStack(alignment: .leading, spacing: Space.s) {
                HStack(spacing: Space.m) {
                    VStack(alignment: .leading, spacing: 1) {
                        // The end of a file's name tells more than its middle.
                        Text(matter.kind == .watchedFile ? WatchedFolderScanner.shortTitle(matter.title) : matter.title).font(Typo.callout.weight(.medium)).foregroundStyle(Theme.ink)
                            .lineLimit(1).truncationMode(matter.kind == .watchedFile ? .middle : .tail)
                        // An amount and its due date often stand at the end.
                        if let first = matter.summary.split(whereSeparator: \.isNewline).first {
                            Text(String(first)).font(Typo.footnote).foregroundStyle(Theme.ink2).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if !isNarrow { buttons(actions) }
                }
                if isNarrow { buttons(actions) }
            }
        }
    }

    private func buttons(_ actions: MatterActions) -> some View {
        HStack(spacing: Space.s) {
            pill(actions.main)
            ActionPill(title: T("Done", table: "Island")) { desk.done(matter) }
        }
        .fixedSize()
    }

    @ViewBuilder private func open(_ actions: MatterActions) -> some View {
        HStack(spacing: Space.s) {
            Label(RoutineUI.kindLabel(matter.kind), systemImage: RoutineUI.kindIcon(matter.kind))
                .font(Typo.caption.weight(.semibold)).foregroundStyle(Theme.accent)
            Spacer(minLength: Space.m)
            Text(RoutineUI.relative(matter.updatedAt)).font(Typo.caption).foregroundStyle(Theme.ink2).monospacedDigit()
        }
        Text(matter.title).font(Typo.headline).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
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
        // German labels run longer: in a narrow window what isn't the main action wraps below it.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.s) { asking(actions); Spacer(minLength: Space.m); answering(actions) }
            VStack(alignment: .leading, spacing: Space.s) {
                HStack(spacing: Space.s) { asking(actions) }
                HStack(spacing: Space.s) { answering(actions) }
            }
        }
        .padding(.top, Space.xs)
    }

    @ViewBuilder private func asking(_ actions: MatterActions) -> some View {
        pill(actions.main, primary: true)
        if let second = actions.others.first { pill(second) }
    }

    @ViewBuilder private func answering(_ actions: MatterActions) -> some View {
        ActionPill(title: T("Done", table: "Island")) { desk.done(matter) }.help(T("Done", table: "Island") + " · E")
        pillMenu(T("Later", table: "Island")) {
            Text(T("Later", table: "Island"))
        } items: { laterItems }
        .help(T("Later", table: "Island") + " · L")
        pillMenu(T("More", table: "Views")) { Image(systemName: "ellipsis") } items: { menu(actions) }
            .help(T("More", table: "Views"))
    }

    private func pill(_ action: MatterActions.Action, primary: Bool = false) -> some View {
        ActionPill(title: action.title, primary: primary, action: action.run).help(action.hint)
    }

    private func pillMenu<L: View, Items: View>(_ name: String, @ViewBuilder label: () -> L, @ViewBuilder items: () -> Items) -> some View {
        Menu { items() } label: {
            label()
                .font(Typo.footnote.weight(.medium)).foregroundStyle(Theme.ink).lineLimit(1)
                .padding(.horizontal, Space.ml).frame(height: 26)
                .background(Theme.fill2, in: Capsule()).contentShape(Capsule())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel(name)
    }

    @ViewBuilder private var laterItems: some View {
        ForEach(desk.laterChoices) { choice in
            Button("\(choice.title(language: RoutineUI.language)), \(RoutineUI.time(choice.date))") { desk.later(matter, choice) }
        }
    }

    @ViewBuilder private func menu(_ actions: MatterActions) -> some View {
        ForEach([actions.main] + actions.others) { action in Button(action.title, action: action.run) }
        Divider()
        Button(T("Done", table: "Island")) { desk.done(matter) }
        Menu(T("Later", table: "Island")) { laterItems }
        Divider()
        Button(T("Dismiss", table: "Views")) { desk.hide(matter) }
        Button(T("Mute these", table: "Views")) { coordinator.muteKind(matter.kind, dismissing: matter, surface: .panel) }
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
}
