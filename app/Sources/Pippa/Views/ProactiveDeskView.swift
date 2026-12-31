import AppKit
import PippaCore
import SwiftUI

/// For You: Today (`MorningPageView`), what Pippa prepared without an AI, and Tasks (`TasksView`), what she works on, what
/// starts by itself and what is done.
struct ProactiveDeskView: View {
    enum DeskTab: Hashable {
        case today
        case tasks
    }

    @ObservedObject var chat: ChatModel
    @ObservedObject var setup: SetupModel
    @ObservedObject private var coordinator = ProactivityCoordinator.shared
    @ObservedObject private var tasks = TaskEngine.shared
    @Environment(\.openTaskEditor) private var openEditor
    private let tabState: State<DeskTab>

    /// `tab`: for snapshots and checks; otherwise the day, once there is one.
    init(chat: ChatModel, setup: SetupModel, tab: DeskTab? = nil) {
        self.chat = chat
        self.setup = setup
        let tasks = TaskEngine.shared
        // The page that has something for the person.
        tabState = State(initialValue: tab ?? (tasks.opensTasks || tasks.waitingForPerson > 0 || ProactivityCoordinator.shared.openMatters.isEmpty ? .tasks : .today))
    }

    private var selectedTab: DeskTab { tabState.wrappedValue }

    var body: some View {
        Group {
            if selectedTab == .today {
                MorningPageView(chat: chat, setup: setup, showTasks: { tabState.wrappedValue = .tasks }) { top }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.x3) {
                        top
                        TasksView(chat: chat, engine: tasks)
                    }
                    .frame(maxWidth: Layout.column, alignment: .leading)
                    .padding(.horizontal, Layout.gutter)
                    .padding(.vertical, Space.x4)
                    .frame(maxWidth: .infinity)
                }
                .scrollIndicators(.automatic)
            }
        }
        .transition(.opacity)
        .animation(Theme.quick, value: selectedTab)
        .background(Color(nsColor: Theme.chatTint))
        .onChange(of: coordinator.openDeskToken) { _, _ in
            if tasks.opensTasks { tabState.wrappedValue = .tasks; tasks.opensTasks = false }
            else if !coordinator.openMatters.isEmpty { tabState.wrappedValue = .today }
        }
        .onAppear { tasks.opensTasks = false }
    }

    private var top: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            header
            tabBar
        }
    }

    // MARK: Header & Tabs

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.l) {
                pulse
                Spacer(minLength: Space.m)
                headerActions
            }
            VStack(alignment: .leading, spacing: Space.l) {
                pulse
                headerActions
            }
        }
    }

    /// What comes next, in one line. The window's title already says where this is.
    private var pulse: some View {
        let next = tasks.next.map { T("Next: %@", table: "Today", $0) }
        let waits = coordinator.isFocusActiveNow
        let text = waits ? [T("Waiting during Focus", table: "Views"), next].compactMap { $0 }.joined(separator: " · ") : next ?? T("Nothing planned", table: "Tasks")
        return HStack(spacing: Space.s) {
            Circle().fill(waits ? Theme.need : next == nil ? Theme.ink3 : Theme.ok).frame(width: 7, height: 7).accessibilityHidden(true)
            Text(text).font(Typo.footnote).foregroundStyle(Theme.ink2).monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var headerActions: some View {
        HStack(spacing: Space.s) {
            GhostButton(title: T("Settings…", table: "App"), symbol: "gearshape") {
                SettingsWindow.shared.show(.forYou)
            }
            Button { openEditor(.new()) } label: {
                Label(T("New", table: "Views"), systemImage: "plus")
                    .font(Typo.footnote.weight(.medium))
            }
            // One blue button on the page: beside prepared items it is theirs.
            .modifier(NewTaskLook(isPrimary: selectedTab == .tasks))
            .help(T("Set up something Pippa does by herself", table: "Tasks"))
        }
    }

    private var tabBar: some View {
        let openCount = coordinator.openMatters.count
        let today = openCount > 0 ? T("Today (%lld)", table: "Today", openCount) : T("Today", table: "Today")
        return Picker(T("For You", table: "Views"), selection: tabState.projectedValue) {
            Text(today).tag(DeskTab.today)
            Text(tasks.waitingForPerson > 0 ? T("Tasks (%lld)", table: "Tasks", tasks.waitingForPerson) : T("Tasks", table: "Tasks")).tag(DeskTab.tasks)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct NewTaskLook: ViewModifier {
    var isPrimary: Bool
    func body(content: Content) -> some View {
        if isPrimary { content.pippa(.primary) } else { content.pippa(.secondary) }
    }
}
