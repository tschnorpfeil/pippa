import AppKit
import PippaCore
import SwiftUI

/// The one window: conversations on the left (`Sidebar`), the chat in the middle (`Transcript`, or `Welcome` before
/// the first question), and one panel on the right (`SidePanel`: details, artifact, browser).
struct ChatView: View {
    @ObservedObject var chat: ChatModel
    @ObservedObject var setup: SetupModel
    @ObservedObject private var palette = PaletteModel.shared
    @ObservedObject private var sidebar = SidebarModel.shared
    @ObservedObject private var dropFeedback = DropFeedback.chat
    @ObservedObject private var panel = SidePanelModel.shared
    @ObservedObject private var approvals = Approvals.shared
    /// Hidden on a brand-new first run, so Setup feels spacious and calm, and while the open panel needs its room.
    private let columnVisibilityState: State<NavigationSplitViewVisibility>
    /// The list was hidden here, not by the person: it comes back by itself.
    private let autoHiddenSidebarState: State<Bool>
    private let windowWidthState = State<CGFloat?>(initialValue: nil)
    /// How wide the person dragged the conversation list.
    private let listWidthState = State(initialValue: PanelRoom.list)
    @ObservedObject private var proactivity = ProactivityCoordinator.shared
    /// "For You" instead of the conversation in the middle.
    private let forYouState: State<Bool>
    /// Stable presenter for the routine editor sheet so `@Environment(\.openRoutineEditor)` stays `Equatable`
    /// across streaming tokens and never invalidates `MessageView.equatable()`.
    @StateObject private var editorPresenter = RoutineEditorPresenter()
    /// Checks count here how often the window draws itself again.
    static var redrawnForCheck: (@MainActor () -> Void)?

    /// `showingForYou`: snapshots start on "For You".
    init(chat: ChatModel, setup: SetupModel, showingForYou: Bool = false) {
        self.chat = chat
        self.setup = setup
        forYouState = State(initialValue: showingForYou)
        let firstRunHidden = chat.conversations.isEmpty && setup.needsAttention && !showingForYou
        columnVisibilityState = State(initialValue: firstRunHidden ? .detailOnly : .automatic)
        autoHiddenSidebarState = State(initialValue: firstRunHidden)
    }

    private var showingForYou: Bool { forYouState.wrappedValue }
    private var isShowingTranscript: Bool { !showingForYou && (chat.current?.messages.isEmpty == false) }
    private var offeredTabs: [SidePanelTab] { panel.offered(conversation: chat.currentID, showsTranscript: isShowingTranscript) }
    private var openTab: SidePanelTab? { panel.shown(conversation: chat.currentID, showsTranscript: isShowingTranscript) }
    /// Where the panel would cover the conversation, it steps aside for a question there until that is answered.
    private var stepsAside: Bool {
        openTab != nil && isShowingTranscript && !approvals.questions.isEmpty && PanelRoom.covers(window: windowWidth, list: listWidth)
    }
    private var shownTab: SidePanelTab? { stepsAside ? nil : openTab }
    private var windowWidth: CGFloat { windowWidthState.wrappedValue ?? PanelRoom.compactBelow }
    private var listWidth: CGFloat { max(PanelRoom.list, listWidthState.wrappedValue) }
    /// The conversation's title only: which AI answers lives quietly in the sidebar footer.
    private var title: String { showingForYou ? T("For You", table: "App") : chat.current?.title ?? "Pippa" }

    var body: some View {
        let _ = Self.redrawnForCheck?()
        NavigationSplitView(columnVisibility: columnVisibilityState.projectedValue) {
            Sidebar(chat: chat, setup: setup, showingForYou: forYouState.projectedValue)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxX.rounded() } action: { listWidthState.wrappedValue = $0 }
                .navigationSplitViewColumnWidth(min: 200, ideal: Layout.sidebarIdeal, max: 340)
        } detail: {
            Group {
                if showingForYou {
                    ProactiveDeskView(chat: chat, setup: setup)
                } else if let conversation = chat.current, !conversation.messages.isEmpty {
                    Transcript(chat: chat, setup: setup, conversation: conversation)
                } else {
                    Welcome(chat: chat, setup: setup)
                }
            }
            .frame(width: isCovered ? PanelRoom.minConversation : nil)
            .frame(minWidth: isCovered ? 0 : shownTab == nil ? 320 : PanelRoom.minConversation, maxWidth: .infinity, alignment: .leading)
            // The window hears of no minimum: SwiftUI counts the floating list twice in it, and a sum wider than the window
            // cuts the content off on macOS 27.0, or crashes with the panel open. The panel's limit keeps
            // `PanelRoom.minConversation`.
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: Theme.chatTint))
            .overlay { if dropFeedback.targeted { DropOverlay() } }
            .navigationTitle(title)
            // The system greys its own title out in a window behind another one, far below readable. Ours stays.
            .toolbar(removing: .title)
            .overlay {
                WindowTitle(text: title, leading: columnVisibilityState.wrappedValue == .detailOnly ? 144 : Layout.gutter,
                            trailing: shownTab == nil ? namesPanel ? 150 : 88 : Layout.gutter)
            }
            // SwiftUI also says `false` when the panel hides by itself (⌘N, a conversation without this tab). That closes
            // nothing: only a panel on screen can be closed.
            .inspector(isPresented: Binding(get: { shownTab != nil }, set: { if !$0, shownTab != nil { panel.close() } })) {
                let limit = PanelRoom.limit(window: windowWidth, list: listWidth)
                SidePanel(model: panel, chat: chat, setup: setup, tab: shownTab ?? panel.tab, limit: limit, covers: isCovered)
                    .inspectorColumnWidth(min: isCovered ? limit : SidePanelModel.minWidth, ideal: isCovered ? limit : min(panel.width, limit), max: limit)
                    .toolbar {
                        // At the trailing end, so both sit above the panel however wide it is.
                        ToolbarSpacer(.flexible)
                        if let shownTab {
                            ToolbarItem { SidePanelTabs(tabs: offeredTabs, shown: shownTab) { panel.choose($0) } }
                                .sharedBackgroundVisibility(.hidden)
                        }
                        if isShowingTranscript || shownTab != nil { ToolbarItem { panelButton } }
                    }
            }
            .onChange(of: forYouState.wrappedValue) { _, showing in
                if showing, !Island.shared.isOpen, VoiceInputModel.shared.isActive {
                    VoiceInputModel.shared.stop()
                }
                syncSidebar()
            }
        }
        // The window's own width, also while its columns still want more than that.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { _, width in
            let first = windowWidthState.wrappedValue == nil
            windowWidthState.wrappedValue = width
            syncSidebar(animated: !first)
        }
        .onChange(of: openTab != nil) { _, _ in syncSidebar() }
        .onChange(of: columnVisibilityState.wrappedValue) { _, visibility in sidebarChanged(visibility) }
        .sheet(isPresented: Binding(get: { chat.review != nil }, set: { if !$0 { chat.dismissReview() } })) {
            ShareReviewSheet(chat: chat)
        }
        .sheet(isPresented: $setup.showsOnlineSetup) {
            OnlineSetupSheet(settings: .shared, setup: setup) { setup.showsOnlineSetup = false }
        }
        .sheet(isPresented: $setup.showsLocalServerSetup) {
            LocalServerSheet(settings: .shared, setup: setup) { setup.showsLocalServerSetup = false }
        }
        .sheet(item: $editorPresenter.seed) { seed in
            RoutineEditorSheet(seed: seed) { editorPresenter.dismiss() }
        }
        .environment(\.openRoutineEditor, RoutineEditorAction(id: editorPresenter.id) { [weak editorPresenter] seed in
            editorPresenter?.open(seed)
        })
        .onReceive(proactivity.$openDeskRequested) { requested in
            guard requested else { return }
            forYouState.wrappedValue = true
            proactivity.openDeskRequested = false
        }
        // Any explicit chat activation (sidebar conversation, ⌘N, Open in Chat, Island, file drop) leaves "For You".
        // Each conversation has its own browser tab: the panel follows the chat.
        .onAppear {
            panel.browser.selectConversation(chat.currentID)
            syncSidebar(animated: false)
        }
        .onChange(of: chat.currentID) { _, id in
            forYouState.wrappedValue = false
            panel.browser.selectConversation(id)
        }
        .worksWithAnswers(of: chat)
        .onChange(of: setup.needsAttention) { _, _ in syncSidebar() }
        .onChange(of: chat.conversations.isEmpty) { _, _ in syncSidebar() }
        .onChange(of: proactivity.openChatToken) { _, _ in forYouState.wrappedValue = false }
        // Renaming and searching need the list, also when it was hidden.
        .onChange(of: sidebar.revealed) { _, _ in
            if columnVisibilityState.wrappedValue == .detailOnly { withAnimation(Theme.arrive) { columnVisibilityState.wrappedValue = .automatic } }
        }
        .environment(\.underPalette, palette.isOpen)
        .overlay {
            if palette.isOpen { PaletteView(model: palette).transition(.opacity) }
        }
        .animation(palette.isOpen ? Theme.press : Theme.leave, value: palette.isOpen)
        .onAppear { [weak editorPresenter] in palette.openRoutine = { editorPresenter?.open($0) } }
    }

    private var panelButton: some View {
        let count = shownTab == .details ? 0 : contextCount
        return Button { panel.toggle(shown: shownTab, offered: offeredTabs) } label: {
            // The count stands beside the symbol: over its corner the bar's round glass cut it off.
            HStack(spacing: Space.xs) {
                Image(systemName: "sidebar.right")
                if namesPanel { Text(T("Details", table: "App")).font(Typo.footnote.weight(.medium)) }
                if count > 0 {
                    Text(verbatim: "\(min(count, 99))")
                        .font(Typo.figure).foregroundStyle(Theme.ink2)
                        .contentTransition(.numericText())
                }
            }
        }
        .animation(Theme.move, value: count)
        .disabled(stepsAside)
        .help(T("Show or hide the panel", table: "App"))
        .accessibilityLabel(T("Show or hide the panel", table: "App"))
        .accessibilityValue(count > 0 ? T("%lld read or changed", table: "App", count) : "")
    }

    /// The panel's symbol in words, while it is closed, would open on Details, and the window has room.
    private var namesPanel: Bool { shownTab == nil && isShowingTranscript && windowWidth >= PanelRoom.compactBelow && (panel.tab == .details || !offeredTabs.contains(panel.tab)) }

    /// The panel stands where the conversation was: the window is too small for both.
    private var isCovered: Bool { shownTab != nil && PanelRoom.covers(window: windowWidth, list: listWidth) }

    /// The panel took the list's room in a narrow window.
    private var panelNeedsRoom: Bool { openTab != nil && windowWidth < PanelRoom.compactBelow }

    /// Hides the list on a first run and while the panel needs its room, and brings it back afterwards.
    private func syncSidebar(animated: Bool = true) {
        let firstRun = chat.conversations.isEmpty && setup.needsAttention && !showingForYou
        let hides = firstRun || panelNeedsRoom
        let hidden = autoHiddenSidebarState.wrappedValue
        guard hides != hidden, !(hides && columnVisibilityState.wrappedValue == .detailOnly) else { return }
        autoHiddenSidebarState.wrappedValue = hides
        withAnimation(!animated ? nil : hides ? Theme.leave : Theme.arrive) {
            columnVisibilityState.wrappedValue = hides ? .detailOnly : .automatic
        }
    }

    /// The person brought the list back while it was hidden for them: it stays, and a panel without room for both goes.
    private func sidebarChanged(_ visibility: NavigationSplitViewVisibility) {
        guard visibility != .detailOnly, panelNeedsRoom else { return }
        autoHiddenSidebarState.wrappedValue = false
        panel.close()
    }

    /// What the latest answer read and did: shown on the panel button unless Details lists it.
    private var contextCount: Int {
        guard !showingForYou, let answer = chat.current?.messages.last(where: { $0.role == .assistant }) else { return 0 }
        return (answer.sources?.count ?? 0) + answer.receipts.count
    }
}

/// The conversation's title in the window's bar, above the conversation it names and in the ink of its text.
private struct WindowTitle: View {
    var text: String
    /// Past the window's own buttons while the list is hidden.
    var leading: CGFloat
    /// Before the panel's button.
    var trailing: CGFloat

    var body: some View {
        GeometryReader { geometry in
            let bar = geometry.safeAreaInsets.top
            Text(text)
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
                .lineLimit(1).truncationMode(.tail)
                .accessibilityAddTraits(.isHeader)
                .padding(.leading, leading).padding(.trailing, trailing)
                .frame(width: geometry.size.width, height: bar, alignment: .leading)
                .offset(y: -bar)
        }
        .animation(Theme.move, value: leading)
        // The bar still moves the window here.
        .allowsHitTesting(false)
    }
}

/// Details, Result and Browser above the panel. Drawn here because the system's segments lose their contrast in a window
/// behind another one.
private struct SidePanelTabs: View {
    var tabs: [SidePanelTab]
    var shown: SidePanelTab
    var choose: (SidePanelTab) -> Void
    @Namespace private var highlight

    var body: some View {
        HStack(spacing: Space.xxs) {
            ForEach(tabs) { tab in
                Button { choose(tab) } label: {
                    Text(tab.title)
                        .font(Typo.footnote.weight(.medium)).foregroundStyle(tab == shown ? Theme.ink : Theme.ink2)
                        .lineLimit(1)
                        .padding(.horizontal, Space.ml).frame(height: 26)
                        .background {
                            if tab == shown { Capsule().fill(Theme.fill3).matchedGeometryEffect(id: "shown", in: highlight) }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(tab == shown ? .isSelected : [])
            }
        }
        .fixedSize()
        .animation(Theme.move, value: shown)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(T("Panel", table: "App"))
    }
}

/// Snapshots only: every "Worked for …" row starts open, to check the steps and the thinking.
private struct ExpandsWorkKey: EnvironmentKey { static let defaultValue = false }

/// Stable presenter backing `RoutineEditorAction` so environment identity never churns during streaming.
@MainActor
private final class RoutineEditorPresenter: ObservableObject {
    @Published var seed: RoutineEditorSeed?
    let id = UUID()
    func open(_ seed: RoutineEditorSeed) { self.seed = seed }
    func dismiss() { self.seed = nil }
}

/// Opens the routine editor from anywhere in the chat window: "Save as routine…", "Make routine", the desk.
struct RoutineEditorAction: Equatable, Sendable {
    let id: UUID
    private let open: @MainActor @Sendable (RoutineEditorSeed) -> Void

    init(id: UUID = UUID(), open: @escaping @MainActor @Sendable (RoutineEditorSeed) -> Void) {
        self.id = id
        self.open = open
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    @MainActor func callAsFunction(_ seed: RoutineEditorSeed) { open(seed) }
}

private struct OpenRoutineEditorKey: EnvironmentKey {
    static let defaultValue = RoutineEditorAction(id: UUID(uuidString: "00000000-0000-0000-0000-000000000000")!) { _ in }
}

extension EnvironmentValues {
    var expandsWork: Bool {
        get { self[ExpandsWorkKey.self] }
        set { self[ExpandsWorkKey.self] = newValue }
    }

    var openRoutineEditor: RoutineEditorAction {
        get { self[OpenRoutineEditorKey.self] }
        set { self[OpenRoutineEditorKey.self] = newValue }
    }
}

/// Files over the window: a solid accent tint with a solid 1 pt accent edge, like Pippa Island's drop tray.
private struct DropOverlay: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.panel, style: .continuous)
        shape
            .fill(Theme.accentTint)
            .overlay(shape.strokeBorder(Theme.accent, lineWidth: 1))
            .overlay {
                VStack(spacing: Space.m) {
                    Image(systemName: "arrow.down.doc").font(.system(size: 32, weight: .medium))
                    Text(T("Drop files for Pippa", table: "App")).font(Typo.headline)
                }
                .foregroundStyle(Theme.accent)
            }
            .padding(Space.l)
            .allowsHitTesting(false)
    }
}
