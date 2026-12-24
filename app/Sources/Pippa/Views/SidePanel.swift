import AppKit
import Combine
import Observation
import PippaCore
import SwiftUI

/// What the panel on the right can show. `show(_:)` on `SidePanelModel.shared` is the only way to open it.
enum SidePanelContent: Equatable {
    /// "About this answer": what the latest answer read, did and checked.
    case details
    /// One registered `PanelArtifact`, by its id.
    case artifact(String)
    /// Pippa's browser, on the tab of the conversation on screen.
    case browser
}

enum SidePanelTab: String, CaseIterable, Identifiable {
    case details, artifact, browser
    var id: String { rawValue }

    var title: String {
        switch self {
        case .details: T("Details", table: "App")
        case .artifact: T("Result", table: "App")
        case .browser: T("Browser", table: "App")
        }
    }
}

/// The one panel beside the conversation: whether it is open, which tab shows and how wide it is. The browser session
/// keeps deciding when a page needs the person (`WKBrowserSession.isOpen`); the panel follows it and tells it back when
/// another tab takes its place, so there is one place to look and one button to press.
@MainActor
final class SidePanelModel: ObservableObject {
    static let shared = SidePanelModel(browser: .shared, artifacts: .shared, defaults: Pippa.defaults)

    /// Below this window width the conversation list and the panel take turns: there is room for one of them.
    static let compactBelow: CGFloat = 1100
    static let minWidth: CGFloat = 320
    static let idealWidth: CGFloat = 400
    static let maxWidth: CGFloat = 760
    /// The conversation beside the open panel never gets narrower. In a window too small for both, the panel covers it.
    static let minConversation: CGFloat = 420
    static func covers(window: CGFloat) -> Bool { window < minConversation + minWidth }

    @Published private(set) var isOpen: Bool
    @Published private(set) var tab: SidePanelTab = .details
    /// The artifact the Artifact tab shows; without one in this conversation, the conversation's latest.
    @Published private(set) var artifactID: String?
    /// How wide the person left the panel; the same for every tab, so changing tabs moves nothing.
    @Published private(set) var chosenWidth: CGFloat
    /// An artifact was opened large: until the panel closes or its edge is dragged, it takes the room it can get.
    @Published private(set) var enlarged = false
    var width: CGFloat { enlarged ? Self.maxWidth : chosenWidth }

    let browser: WKBrowserSession
    let artifacts: ArtifactRegistry
    /// `nil` in snapshots and checks: nothing is remembered.
    private var defaults: UserDefaults?
    /// The tab a page took the place of: it returns when Pippa closes the page again.
    private var coveredTab: SidePanelTab?
    private var browserLink: AnyCancellable?

    init(browser: WKBrowserSession, artifacts: ArtifactRegistry, defaults: UserDefaults?) {
        self.browser = browser
        self.artifacts = artifacts
        self.defaults = defaults
        isOpen = defaults?.bool(forKey: "contextPanel") ?? false
        let saved = defaults?.double(forKey: "sidePanelWidth") ?? 0
        chosenWidth = saved > 0 ? min(Self.maxWidth, max(Self.minWidth, saved)) : Self.idealWidth
        // `$isOpen` reports before the session has the new value: only the value passed on counts here.
        browserLink = browser.$isOpen.dropFirst().sink { [weak self] open in self?.browserChanged(open) }
    }

    /// Opens the panel on this tab. An artifact nobody registered opens nothing.
    func show(_ content: SidePanelContent, enlarged: Bool = false) {
        switch content {
        case .details:
            open(.details)
            defaults?.set(true, forKey: "contextPanel")
        case .artifact(let id):
            guard artifacts.item(id) != nil else { return }
            artifactID = id
            if enlarged { self.enlarged = true }
            open(.artifact)
        case .browser:
            browser.isOpen = true
        }
    }

    /// The artifact on screen goes on under another id: nothing opens or moves for it.
    func replace(_ id: String, with other: String) { if artifactID == id { artifactID = other } }

    func close() {
        coveredTab = nil
        isOpen = false
        enlarged = false
        // Closing a page says nothing about Details: whoever keeps it open finds it again.
        if tab != .browser { defaults?.set(false, forKey: "contextPanel") }
        if browser.isOpen { browser.isOpen = false }
    }

    /// The toolbar button. `shown`: the tab on screen now, if any; `offered`: what this conversation has.
    func toggle(shown: SidePanelTab?, offered: [SidePanelTab]) {
        if shown != nil { return close() }
        choose(offered.contains(tab) ? tab : offered.first ?? .details)
    }

    /// A click on a tab.
    func choose(_ tab: SidePanelTab) {
        switch tab {
        case .details: show(.details)
        case .browser: show(.browser)
        case .artifact: open(.artifact)
        }
    }

    /// The tabs for the conversation on screen. Before its first answer, and on "For You", only the browser can be there.
    func offered(conversation: String?, showsTranscript: Bool) -> [SidePanelTab] {
        guard showsTranscript else { return [.browser] }
        return artifact(in: conversation) == nil ? [.details, .browser] : [.details, .artifact, .browser]
    }

    /// The tab on screen, or `nil` while the panel is closed or its tab has nothing for this conversation. The choice
    /// stays: back in the conversation it came from, the panel is there again.
    func shown(conversation: String?, showsTranscript: Bool) -> SidePanelTab? {
        isOpen && offered(conversation: conversation, showsTranscript: showsTranscript).contains(tab) ? tab : nil
    }

    /// The artifact for this conversation: the chosen one, else its latest.
    func artifact(in conversation: String?) -> PanelArtifact? {
        let items = artifacts.items(in: conversation)
        return items.first { $0.id == artifactID } ?? items.last
    }

    /// The person dragged the panel's edge. `limit`: the widest it can be in this window; a panel a small window
    /// squeezed keeps the width it was given.
    func remember(width: CGFloat, limit: CGFloat) {
        let width = width.rounded()
        guard width >= Self.minWidth, width <= Self.maxWidth, abs(width - self.width) >= 1,
              !(width < self.width && width >= limit - 1) else { return }
        chosenWidth = width
        enlarged = false
        defaults?.set(Double(width), forKey: "sidePanelWidth")
    }

    /// The panel's widest in a window: the conversation keeps its minimum, and so does the list where both are shown.
    static func limit(window: CGFloat) -> CGFloat {
        let others = minConversation + (window < compactBelow ? 0 : Layout.sidebarIdeal)
        return covers(window: window) ? window : min(maxWidth, window - others)
    }

    private func open(_ tab: SidePanelTab) {
        coveredTab = nil
        self.tab = tab
        isOpen = true
        if browser.isOpen { browser.isOpen = false }
    }

    private func browserChanged(_ open: Bool) {
        if open {
            guard !(isOpen && tab == .browser) else { return }
            coveredTab = isOpen ? tab : nil
            tab = .browser
            isOpen = true
        } else if isOpen, tab == .browser {
            if let coveredTab { tab = coveredTab } else { isOpen = false; enlarged = false }
            coveredTab = nil
        }
    }

    /// Snapshots only: this panel from now on, nothing read from or written to the person's choices.
    func showForSnapshot(_ content: SidePanelContent?, width: CGFloat = SidePanelModel.idealWidth) {
        defaults = nil
        chosenWidth = width
        close()
        tab = .details
        if let content { show(content) }
    }
}

/// Something the Artifact tab can show: a chart, a drawing, a table, a draft. `id` stays the same while its content
/// changes; registering it again replaces it.
struct PanelArtifact: Identifiable {
    let id: String
    var title: String
    /// An SF Symbol for its kind.
    var symbol: String
    /// The conversation it belongs to: only there the tab offers it.
    var conversation: String?
    /// What fills the tab; `nil` shows a plain placeholder with the title.
    var content: (@MainActor () -> AnyView)?
}

/// The artifacts the panel knows, oldest first. A view that reads `items(in:)` while it draws is drawn again when
/// something changes in that conversation, and only then: other conversations fill theirs in the background.
@MainActor
final class ArtifactRegistry {
    static let shared = ArtifactRegistry()
    private(set) var items: [PanelArtifact] = []
    private var revisions: [String: Revision] = [:]

    /// What the views of one conversation observe.
    @Observable
    final class Revision { var number = 0 }

    func register(_ item: PanelArtifact) {
        let before = self.item(item.id)?.conversation
        if let index = items.firstIndex(where: { $0.id == item.id }) { items[index] = item } else { items.append(item) }
        changed(item.conversation)
        if before != item.conversation { changed(before) }
    }

    func remove(_ id: String) {
        guard let item = item(id) else { return }
        items.removeAll { $0.id == id }
        changed(item.conversation)
    }

    /// Drops what belonged to a deleted conversation.
    func forgetConversation(_ id: String) {
        items.removeAll { $0.conversation == id }
        changed(id)
        revisions[id] = nil
    }

    func item(_ id: String) -> PanelArtifact? { items.first { $0.id == id } }

    func items(in conversation: String?) -> [PanelArtifact] {
        guard let conversation else { return [] }
        if revisions[conversation] == nil { revisions[conversation] = Revision() }
        _ = revisions[conversation]?.number
        return items.filter { $0.conversation == conversation }
    }

    private func changed(_ conversation: String?) {
        if let conversation { revisions[conversation]?.number += 1 }
    }
}

/// The panel's content for one tab. The tabs themselves sit in the window's bar above it.
struct SidePanel: View {
    @ObservedObject var model: SidePanelModel
    @ObservedObject var chat: ChatModel
    @ObservedObject var setup: SetupModel
    var tab: SidePanelTab
    /// The widest the panel can be in this window.
    var limit: CGFloat
    /// There is no room for the conversation beside it.
    var covers = false

    var body: some View {
        Group {
            switch tab {
            case .details: ContextPanel(chat: chat, setup: setup)
            case .artifact:
                let artifact = model.artifact(in: chat.currentID)
                // Each artifact has a view of its own: what one scrolled or selected never shows up in the next.
                ArtifactPanel(artifact: artifact).id(artifact?.id)
            case .browser:
                BrowserPanelView(browser: model.browser, suggestion: browserSuggestion, conversation: chat.currentID) { key in
                    // A tab belongs to its conversation: choosing it opens that conversation, which shows the tab.
                    if chat.conversations.contains(where: { $0.id == key }) { chat.select(key) }
                    else { model.browser.selectConversation(key == WKBrowserSession.defaultKey ? nil : key) }
                }
            }
        }
        // No height of its own: asked for its least size, a text that never shortens reports one letter per line, and the
        // window's content grew by that, with the composer below the edge.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
        .background(Theme.sideTint)
        .background { PanelWidth(wanted: covers ? limit : min(model.width, limit)) { if !covers { model.remember(width: $0, limit: limit) } } }
    }

    /// The latest public page the conversation read, offered by the empty browser ("Open … in Pippa").
    private var browserSuggestion: URL? {
        for message in (chat.current?.messages ?? []).reversed() {
            if let url = (message.sources ?? []).reversed().lazy.compactMap(SourceChips.browsable).first { return url }
        }
        return nil
    }
}

/// Keeps the inspector's column at the width the person chose, or what a small window leaves of it: SwiftUI takes the
/// ideal of `inspectorColumnWidth` only when the column is made. Reports a width only while the person drags the edge,
/// so a panel sliding in is never mistaken for a choice.
private struct PanelWidth: NSViewRepresentable {
    var wanted: CGFloat
    var dragged: (CGFloat) -> Void

    func makeNSView(context: Context) -> Keeper { Keeper() }
    func updateNSView(_ view: Keeper, context: Context) {
        view.dragged = dragged
        view.wanted = wanted
    }

    final class Keeper: NSView {
        var dragged: (CGFloat) -> Void = { _ in }
        var wanted: CGFloat = 0 { didSet { if wanted != oldValue { keep() } } }
        private weak var split: NSSplitView?
        private var setting = false
        private var settled: DispatchWorkItem?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            var view = superview
            while let current = view, !(current is NSSplitView) { view = current.superview }
            split = view as? NSSplitView
            guard let split else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(columnsMoved), name: NSSplitView.didResizeSubviewsNotification, object: split)
            NotificationCenter.default.addObserver(self, selector: #selector(windowResized), name: NSWindow.didResizeNotification, object: window)
            keep()
        }

        /// The panel's column and the divider before it.
        private var column: (view: NSView, divider: Int)? {
            guard let split, let index = split.arrangedSubviews.firstIndex(where: { isDescendant(of: $0) }), index > 0 else { return nil }
            return (split.arrangedSubviews[index], index - 1)
        }

        /// Columns also move while the panel slides in and while the window changes its size; the person's drag is the
        /// one that follows the pointer.
        private var isDragged: Bool { NSApp.currentEvent?.type == .leftMouseDragged && window?.inLiveResize == false }

        @objc private func columnsMoved() {
            guard !setting else { return }
            if isDragged {
                if let column { dragged(column.view.frame.width) }
            } else {
                keepAfterwards()
            }
        }

        @objc private func windowResized() { keepAfterwards() }

        /// Once more when everything stands still: a window made small and wide again leaves the column at any width.
        private func keepAfterwards() {
            settled?.cancel()
            let item = DispatchWorkItem { [weak self] in self?.keep() }
            settled = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: item)
        }

        private func keep() {
            // After this update: the split view is in the middle of its own layout now.
            DispatchQueue.main.async { [weak self] in
                guard let self, let split, let column, !column.view.isHidden, abs(column.view.frame.width - wanted) >= 1 else { return }
                // The pointer is ahead of what it wanted a moment ago.
                guard !isDragged else { return keepAfterwards() }
                setting = true
                split.setPosition(split.bounds.width - wanted, ofDividerAt: column.divider)
                setting = false
            }
        }
    }
}

/// The Artifact tab: the registered view, or what it is until there is one.
private struct ArtifactPanel: View {
    var artifact: PanelArtifact?

    var body: some View {
        if let content = artifact?.content {
            content()
        } else {
            VStack(spacing: Space.ml) {
                Image(systemName: artifact?.symbol ?? "square.on.square")
                    .font(.system(size: 26, weight: .regular)).foregroundStyle(Theme.ink3)
                    .accessibilityHidden(true)
                if let artifact {
                    Text(artifact.title).font(Typo.headline).foregroundStyle(Theme.ink)
                        .multilineTextAlignment(.center).lineLimit(3)
                }
            }
            .padding(Space.x3)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
