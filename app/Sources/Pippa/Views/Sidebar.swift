import AppKit
import PippaCore
import SwiftUI

/// The conversations: "New Conversation" on top, then pinned and by day. One line per conversation; a running answer,
/// an unseen answer or a pin shows at the end of its row, and on hover the row's menu takes that place. The arrows open
/// one after the other, ⇧ and ⌘ choose several, and ⌫ deletes what is chosen, with Undo below the list.
struct Sidebar: View {
    @ObservedObject var chat: ChatModel
    @ObservedObject var setup: SetupModel = .shared
    @ObservedObject private var model = SidebarModel.shared
    /// "For You" shows in the middle instead of a conversation.
    var showingForYou: Binding<Bool>
    @ObservedObject private var proactivity = ProactivityCoordinator.shared
    @ObservedObject private var approvals = Approvals.shared
    /// What the search found, and the words it answers.
    private let foundState = State<Found?>(initialValue: nil)
    /// The latest deletion whose bar still shows.
    private let undoState = State<UUID?>(initialValue: nil)
    @FocusState private var searching: Bool
    @Environment(\.colorScheme) private var colorScheme

    fileprivate struct Found: Equatable {
        var words: String
        var matches: [String: ConversationMatch]
        var total: Int
    }
    /// The search runs again when the words or the list change.
    private struct Asked: Equatable { var words: String, conversations: Int, answering: Bool }

    private var query: String { model.search.trimmingCharacters(in: .whitespaces) }

    /// One chosen conversation is the open one; more are chosen for something to do with them.
    private var selection: Binding<Set<String>> {
        Binding {
            if model.selection.count > 1 { return model.selection }
            return showingForYou.wrappedValue ? [] : Set(chat.currentID.map { [$0] } ?? [])
        } set: { chosen in
            let several = chosen.count > 1 ? chosen : []
            if model.selection != several { withAnimation(Theme.arrive) { model.selection = several } }
            if chosen.count == 1, let id = chosen.first { open(id) }
        }
    }

    var body: some View {
        let groups = self.groups
        let found = query.isEmpty ? nil : foundState.wrappedValue
        List(selection: selection) {
            NewConversationRow { newConversation() }
                .listRowInsets(EdgeInsets(top: Space.xxs, leading: 0, bottom: 0, trailing: 0))
                .selectionDisabled()
            ForYouRow(selected: showingForYou.wrappedValue,
                      count: proactivity.settings.enabled ? proactivity.openMatters.count : 0) {
                showingForYou.wrappedValue = true
            }
            .listRowInsets(EdgeInsets(top: Space.xxs, leading: 0, bottom: Space.s, trailing: 0))
            .selectionDisabled()
            if groups.isEmpty && chat.isLoaded {
                emptyState
                    .listRowInsets(EdgeInsets(top: Space.x3, leading: Space.m, bottom: Space.l, trailing: Space.m))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .selectionDisabled()
            } else {
                ForEach(groups, id: \.title) { group in
                    Section {
                        ForEach(group.items) { conversation in
                            row(conversation, found?.matches[conversation.id], words: found?.words)
                                .tag(conversation.id)
                                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: Space.xxs, trailing: 0))
                        }
                    } header: {
                        // The system's own grey for these is 2:1 on the list; a day is there to be read.
                        Text(group.title).font(Typo.caption.weight(.semibold)).foregroundStyle(Theme.ink3)
                    }
                }
                if let found, found.total > found.matches.count {
                    Text(T("%lld more. Type another word to narrow it down.", table: "Composer", found.total - found.matches.count))
                        .font(Typo.caption).foregroundStyle(Theme.ink3).fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, Space.m).listRowSeparator(.hidden).selectionDisabled()
                }
            }
        }
        .contextMenu(forSelectionType: String.self) { ids in
            if !ids.isEmpty { ConversationMenu(chat: chat, model: model, ids: ids) }
        }
        .onDeleteCommand { delete() }
        .onExitCommand { withAnimation(Theme.leave) { model.selection = [] } }
        .onKeyPress(.return) {
            guard model.renaming == nil, !searching else { return .ignored }
            chat.composerFocus += 1
            return .handled
        }
        // Dark only: light keeps the system's own list background.
        .scrollContentBackground(colorScheme == .dark ? .hidden : .automatic)
        .background(Theme.sideTint)
        .searchable(text: $model.search, placement: .sidebar, prompt: T("Search", table: "App"))
        .searchFocused($searching)
        .onSubmit(of: .search) { if let first = groups.first?.items.first { open(first.id) } }
        .onChange(of: model.searchFocus) { _, _ in searching = true }
        .task(id: Asked(words: query, conversations: chat.conversations.count, answering: chat.isAnswering)) { await search() }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if let problem = chat.deletionProblem {
                    ProblemBar(text: problem) { withAnimation(Theme.leave) { chat.deletionProblem = nil } }
                }
                if model.selection.count > 1 {
                    SelectionBar(chat: chat, model: model, delete: delete)
                } else if let deletion = chat.deletions.last, deletion.id == undoState.wrappedValue {
                    UndoBar(deletion: deletion) { withAnimation(Theme.arrive) { chat.undoDeletion(deletion.id) } }
                }
                SidebarFooter(setup: setup)
            }
        }
        .onChange(of: chat.deletions.last?.id, initial: true) { _, id in showUndo(id) }
        // A conversation that is gone is no longer chosen.
        .onChange(of: chat.conversations.count) { _, _ in
            let here = model.selection.intersection(chat.conversations.map(\.id))
            if here != model.selection { model.selection = here.count > 1 ? here : [] }
        }
    }

    private func row(_ conversation: Conversation, _ match: ConversationMatch?, words: String?) -> some View {
        let id = conversation.id
        return ConversationRow(conversation: conversation,
                               selected: selection.wrappedValue.contains(id),
                               answering: (chat.isAnswering && chat.answeringID == id) || (chat.isMakingPDF && chat.pdfConversationID == id),
                               asks: approvals.questions.contains { $0.conversationID == id },
                               queued: chat.queuedSends[id] != nil,
                               unseen: chat.unseenIDs.contains(id),
                               words: words, passage: match?.passage,
                               renaming: model.renaming == id,
                               commitRename: { name in
                                   let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                                   if !name.isEmpty, name != conversation.title { chat.rename(id, to: name) }
                                   model.renaming = nil
                               },
                               cancelRename: { model.renaming = nil }) {
            ConversationMenu(chat: chat, model: model, ids: [id])
        }
        // The open conversation is chosen already, so the list reports no click: it still goes to the found place.
        .simultaneousGesture(TapGesture().onEnded { if id == chat.currentID, match != nil, NSEvent.modifierFlags.isDisjoint(with: [.command, .shift]) { open(id) } })
        .background(PlainSelection())
    }

    /// While searching, at the place that was found.
    private func open(_ id: String) {
        showingForYou.wrappedValue = false
        if let found = foundState.wrappedValue, !query.isEmpty, let match = found.matches[id] { chat.open(id, at: match.message, words: found.words) }
        else if chat.currentID != id { chat.select(id) }
    }

    private func delete() {
        guard model.renaming == nil else { return }
        let chosen = selection.wrappedValue
        withAnimation(Theme.leave) { model.selection = []; chat.delete(chosen) }
    }

    /// The bar stays a while; ⌘Z and ⌘K bring the conversations back for longer (`ChatModel.undoDeletionFor`).
    private func showUndo(_ id: UUID?) {
        withAnimation(id == nil ? Theme.leave : Theme.arrive) { undoState.wrappedValue = id }
        guard let id else { return }
        Task {
            try? await Task.sleep(for: .seconds(NSWorkspace.shared.isVoiceOverEnabled ? 120 : 20))
            if undoState.wrappedValue == id { withAnimation(Theme.leave) { undoState.wrappedValue = nil } }
        }
    }

    private func search() async {
        let words = query
        guard !words.isEmpty else { foundState.wrappedValue = nil; return }
        let (matches, total) = await ConversationIndex.shared.matches(words, in: chat.conversations, limit: 200)
        guard !Task.isCancelled else { return }
        foundState.wrappedValue = Found(words: words, matches: Dictionary(matches.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }), total: total)
    }

    private func newConversation() {
        showingForYou.wrappedValue = false
        chat.newConversation()
    }

    private var emptyState: some View {
        VStack(spacing: Space.ml) {
            Text(!query.isEmpty ? T("Nothing found", table: "App")
                 : chat.unreadable > 0 ? T("Pippa couldn’t read your saved conversations. Try restarting Pippa.", table: "App")
                 : T("No conversations yet", table: "App"))
                .font(Typo.callout).foregroundStyle(Theme.ink2).multilineTextAlignment(.center)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
            if !query.isEmpty {
                Button(T("Clear Search", table: "App")) { model.search = "" }.controlSize(.small)
            }
        }
        .padding(.horizontal, Space.m)
        .padding(.vertical, Space.xl)
        .frame(maxWidth: .infinity)
    }

    /// Pinned first, then by day. Worked out once per redraw (`body`), not once per use.
    private var groups: [(title: String, items: [Conversation])] {
        // Until the first answer (a few milliseconds) the list stays as it is.
        let matches = query.isEmpty ? nil : foundState.wrappedValue?.matches
        let found = matches.map { matches in chat.conversations.filter { matches[$0.id] != nil } } ?? chat.conversations
        let calendar = Calendar.current
        // The day boundaries once, not a date calculation per conversation.
        let today = calendar.startOfDay(for: Date())
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? today
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        let sevenDaysAgo = calendar.date(byAdding: .day, value: -6, to: today) ?? today
        let thirtyDaysAgo = calendar.date(byAdding: .day, value: -29, to: today) ?? today
        func title(_ date: Date) -> String {
            if date >= today && date < tomorrow { return T("Today", table: "App") }
            if date >= yesterday && date < today { return T("Yesterday", table: "App") }
            if date >= sevenDaysAgo { return T("Previous 7 Days", table: "App") }
            if date >= thirtyDaysAgo { return T("Previous 30 Days", table: "App") }
            return T("Older", table: "App")
        }
        let pinned = found.filter { $0.pinned == true }
        var result: [(title: String, items: [Conversation])] = pinned.isEmpty ? [] : [(T("Pinned", table: "App"), pinned)]
        for conversation in found where conversation.pinned != true {
            let name = title(conversation.updated)
            if result.last?.title == name { result[result.count - 1].items.append(conversation) } else { result.append((name, [conversation])) }
        }
        return result
    }
}

/// What can be done with one conversation or with several.
private struct ConversationMenu: View {
    var chat: ChatModel
    var model: SidebarModel
    var ids: Set<String>

    var body: some View {
        let chosen = chat.conversations.filter { ids.contains($0.id) }
        if chosen.count == 1, let one = chosen.first {
            Button(T("Rename…", table: "App")) { model.renaming = one.id }
            Button(one.pinned == true ? T("Unpin", table: "App") : T("Pin", table: "App")) { chat.togglePin(one.id) }
            Divider()
        }
        Button(T("Export as PDF…", table: "Composer")) { ConversationExport.save(chosen, as: .pdf) }.disabled(chosen.allSatisfy(\.messages.isEmpty))
        Button(T("Export as Markdown…", table: "Composer")) { ConversationExport.save(chosen, as: .markdown) }.disabled(chosen.allSatisfy(\.messages.isEmpty))
        Divider()
        Button(chosen.count > 1 ? T("Delete %lld Conversations", table: "Composer", chosen.count) : T("Delete", table: "App"), role: .destructive) {
            withAnimation(Theme.leave) { model.selection = []; chat.delete(Set(chosen.map(\.id))) }
        }
        .disabled(!chosen.contains { chat.canDelete($0.id) })
    }
}

/// Several are chosen: how many, and what to do with them.
private struct SelectionBar: View {
    var chat: ChatModel
    var model: SidebarModel
    var delete: () -> Void

    var body: some View {
        HStack(spacing: Space.s) {
            Text(T("%lld selected", table: "Composer", model.selection.count)).font(Typo.footnote.weight(.medium)).foregroundStyle(Theme.ink)
                .monospacedDigit().lineLimit(1)
            Spacer(minLength: Space.xs)
            Menu {
                Button(T("Export as PDF…", table: "Composer")) { export(.pdf) }
                Button(T("Export as Markdown…", table: "Composer")) { export(.markdown) }
            } label: {
                Image(systemName: "square.and.arrow.up").font(Typo.footnote.weight(.medium)).foregroundStyle(Theme.ink2)
                    .frame(width: 26, height: 26).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help(T("Export", table: "Composer")).accessibilityLabel(T("Export", table: "Composer"))
            ActionPill(title: T("Delete", table: "App"), action: delete)
        }
        .modifier(SidebarBar())
    }

    private func export(_ format: ConversationExport.Format) {
        ConversationExport.save(chat.conversations.filter { model.selection.contains($0.id) }, as: format)
    }
}

/// After deleting: what is gone, and the way back.
private struct UndoBar: View {
    var deletion: ChatModel.Deletion
    var undo: () -> Void

    var body: some View {
        HStack(spacing: Space.s) {
            Text(deletion.kept.count == 1 ? T("Conversation deleted", table: "Composer") : T("%lld conversations deleted", table: "Composer", deletion.kept.count))
                .font(Typo.footnote).foregroundStyle(Theme.ink).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Space.xs)
            ActionPill(title: T("Undo", table: "App"), action: undo)
        }
        .modifier(SidebarBar())
        .onAppear { AccessibilityNotification.Announcement(T("Conversation deleted", table: "Composer")).post() }
    }
}

/// Something was not deleted, and why it may be.
private struct ProblemBar: View {
    var text: String
    var close: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            Text(text).font(Typo.footnote).foregroundStyle(Theme.need).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Space.xs)
            Button(action: close) {
                Image(systemName: "xmark").font(Typo.caption.weight(.semibold)).imageScale(.small).foregroundStyle(Theme.ink3)
                    .frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(T("Close", table: "App"))
            .accessibilityLabel(T("Close", table: "App"))
        }
        .modifier(SidebarBar())
        .onAppear { AccessibilityNotification.Announcement(text).post() }
    }
}

/// A line above the footer, on the list's own ground.
private struct SidebarBar: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, Space.l).padding(.vertical, Space.m)
            .frame(maxWidth: .infinity, minHeight: 42)
            .background { Rectangle().fill(.bar).overlay(Theme.sideTint) }
            .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 1) }
            .transition(.opacity)
            .accessibilityElement(children: .contain)
    }
}

/// The rows draw their own selection; the system's coloured bar under them would be a second one.
private struct PlainSelection: NSViewRepresentable {
    final class Finder: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Not while the table is still making its rows.
            DispatchQueue.main.async { [weak self] in self?.apply() }
        }
        private func apply() {
            var view = superview
            while let here = view, !(here is NSTableView) { view = here.superview }
            if let table = view as? NSTableView, table.selectionHighlightStyle != .none { table.selectionHighlightStyle = .none }
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Finder { Finder() }
    func updateNSView(_ view: Finder, context: Context) {}
}

/// The first row: a new conversation, with its shortcut.
private struct NewConversationRow: View {
    var action: () -> Void
    private let hoverState = State(initialValue: false)

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.m) {
                Image(systemName: "square.and.pencil")
                    .font(Typo.callout.weight(.medium)).foregroundStyle(Theme.ink2)
                    .frame(width: 18)
                Text(T("New Conversation", table: "App"))
                    .font(Typo.callout.weight(.medium)).foregroundStyle(Theme.ink)
                Spacer(minLength: Space.xs)
                Text(verbatim: "⌘N").font(Typo.caption).foregroundStyle(Theme.ink3)
            }
            .padding(.horizontal, Space.m)
            .frame(height: Space.x4)
            .background(hoverState.wrappedValue ? Theme.rowHover : .clear,
                        in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering } }
        .help(T("New Conversation", table: "App") + " (⌘N)")
    }
}

/// "For You": what Pippa prepared quietly. Shows a clean count capsule only when something is waiting.
private struct ForYouRow: View {
    var selected: Bool
    var count: Int
    var action: () -> Void
    private let hoverState = State(initialValue: false)

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.m) {
                Image(systemName: selected ? "tray.fill" : "tray")
                    .font(Typo.callout.weight(.medium)).foregroundStyle(selected ? Theme.ink : Theme.ink2)
                    .frame(width: 18)
                Text(T("For You", table: "App"))
                    .font(Typo.callout.weight(.medium)).foregroundStyle(Theme.ink)
                Spacer(minLength: Space.xs)
                if count > 0 {
                    Text(verbatim: "\(min(count, 99))")
                        .font(Typo.caption.weight(.semibold)).monospacedDigit()
                        .contentTransition(.numericText())
                        .foregroundStyle(Theme.ink2)
                        .padding(.horizontal, Space.s)
                        .frame(minWidth: 20, minHeight: 18)
                        .background(Theme.fill2, in: Capsule())
                        .accessibilityLabel(T("%lld ready", table: "App", count))
                }
            }
            .padding(.horizontal, Space.m)
            .frame(height: Space.x4)
            .background {
                let shape = RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                if selected {
                    shape.fill(Theme.rowSelected).overlay { shape.strokeBorder(Theme.hairline, lineWidth: 1) }
                        .shadow(color: .black.opacity(0.04), radius: 1, y: 0.5)
                } else if hoverState.wrappedValue {
                    shape.fill(Theme.rowHover)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(Theme.quick, value: count)
        .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering } }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(T("What Pippa prepared for you", table: "App"))
    }
}

/// One conversation on one line: what it was about, its title, and at the end its state or (on hover) its menu.
private struct ConversationRow<MenuItems: View>: View {
    var conversation: Conversation
    var selected: Bool
    var answering: Bool
    /// A question of its answer waits for the person.
    var asks: Bool
    /// A message waits here until the answer in another conversation ends.
    var queued: Bool
    var unseen: Bool
    /// While searching: the words, and where the conversation has them.
    var words: String?
    var passage: SearchPassage?
    /// The title is a text field: Return or clicking elsewhere keeps the new name, Escape keeps the old one.
    var renaming: Bool
    var commitRename: (String) -> Void
    var cancelRename: () -> Void
    @ViewBuilder var menuItems: () -> MenuItems
    private let hoverState = State(initialValue: false)
    private let nameState = State(initialValue: "")
    private let finishedState = State(initialValue: false)
    @FocusState private var nameFocused: Bool

    private var hover: Bool { hoverState.wrappedValue }
    private var active: Bool { hover || selected }
    private var showsEnd: Bool { hover || answering || asks || queued || unseen || conversation.pinned == true }
    private var title: String { conversation.title.isEmpty ? T("New conversation", table: "App") : conversation.title }

    var body: some View {
        HStack(spacing: Space.xs) {
            label
            // Room only for what shows; the menu stays there for VoiceOver.
            trailing.frame(width: showsEnd ? 20 : 0, height: 20).opacity(renaming ? 0 : 1).allowsHitTesting(!renaming)
        }
        .padding(.leading, Space.m).padding(.trailing, Space.xs).padding(.vertical, passage == nil ? 0 : Space.s)
        .frame(minHeight: Space.x4)
        .background {
            let shape = RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
            if renaming {
                shape.fill(Theme.chatCard).overlay { shape.strokeBorder(Theme.accent.opacity(0.55), lineWidth: 1.5) }
            } else if selected {
                shape.fill(Theme.rowSelected).overlay { shape.strokeBorder(Theme.hairline, lineWidth: 1) }
                    .shadow(color: .black.opacity(0.04), radius: 1, y: 0.5)
            } else if hover {
                shape.fill(Theme.rowHover)
            }
        }
        .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering } }
        .help(conversation.preview)
    }

    private var label: some View {
        HStack(spacing: Space.m) {
            Image(systemName: conversation.symbol)
                .font(Typo.footnote).foregroundStyle(active ? Theme.ink2 : Theme.ink3)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                if renaming {
                    nameField
                } else {
                    titleText
                        .font(Typo.callout.weight(selected ? .medium : .regular))
                        .foregroundStyle(active ? Theme.ink : Theme.ink2)
                        .lineLimit(1)
                    if let passage {
                        PassageText(passage: passage.close()).font(Typo.caption).foregroundStyle(Theme.ink3).lineLimit(2)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    /// The title in place, ready to type over.
    private var nameField: some View {
        TextField(T("Rename Conversation", table: "App"), text: nameState.projectedValue)
            .textFieldStyle(.plain)
            .font(Typo.callout.weight(.medium)).foregroundStyle(Theme.ink)
            .focused($nameFocused)
            .onSubmit { finish(keep: true) }
            .onExitCommand { finish(keep: false) }
            .onAppear {
                finishedState.wrappedValue = false
                nameState.wrappedValue = conversation.title
                nameFocused = true
            }
            .onChange(of: nameFocused) { _, focused in
                // Clicking elsewhere keeps what was typed, like Finder.
                if !focused { finish(keep: true) }
            }
            .accessibilityLabel(T("Rename Conversation", table: "App"))
    }

    /// Ends editing once: Return, Escape and the focus leaving afterwards all land here.
    private func finish(keep: Bool) {
        guard !finishedState.wrappedValue else { return }
        finishedState.wrappedValue = true
        if keep { commitRename(nameState.wrappedValue) } else { cancelRename() }
    }

    /// What the row shows at its end: a question, answering, a waiting message, a new answer, pinned; on hover the menu instead.
    private var trailing: some View {
        ZStack {
            Group {
                if asks {
                    Image(systemName: "questionmark.circle.fill").font(Typo.footnote).foregroundStyle(Theme.accent)
                        .accessibilityLabel(T("Pippa has a question", table: "Island"))
                } else if answering {
                    SpinRing(size: 12, lineWidth: 1.6)
                        .accessibilityLabel(T("Answering…", table: "App"))
                } else if queued {
                    Image(systemName: "clock").font(Typo.caption).imageScale(.small).foregroundStyle(Theme.ink3)
                        .accessibilityLabel(T("Waiting", table: "Views"))
                } else if unseen {
                    Circle().fill(Theme.accent).frame(width: 7, height: 7)
                        .accessibilityLabel(T("New answer", table: "App"))
                } else if conversation.pinned == true {
                    Image(systemName: "pin.fill").font(Typo.caption).imageScale(.small).foregroundStyle(Theme.ink3)
                        .accessibilityLabel(T("Pinned", table: "App"))
                }
            }
            .opacity(hover ? 0 : 1)
            Menu { menuItems() } label: {
                Image(systemName: "ellipsis").font(Typo.footnote.weight(.semibold)).foregroundStyle(Theme.ink2)
                    .frame(width: 20, height: 20).contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .opacity(hover ? 1 : 0)
            .allowsHitTesting(hover)
            .help(T("More", table: "App"))
            .accessibilityLabel(T("More", table: "App"))
        }
    }

    /// The title, with the searched words marked when it has them.
    private var titleText: Text {
        guard let words, let found = SearchPassage.find(words, in: title, length: 200), found.position == 0 || title.count < 60 else { return Text(verbatim: title) }
        return found.text == title ? PassageText.marked(found) : Text(verbatim: title)
    }
}

/// Sidebar and Island describe the same selection, including a Mac that still needs setup.
@MainActor
enum AIBadge {
    /// A laptop for this Mac, a cloud for an online AI; the island's badge uses the same.
    static func symbol(_ setup: SetupModel) -> String { setup.usesOnlineAI ? "cloud" : "laptopcomputer" }

    /// Which AI answers: on this Mac, or the familiar online service name (ChatGPT, Claude, Google Gemini).
    static func label(_ setup: SetupModel) -> String {
        let settings = SettingsModel.shared.inferenceSettings
        if settings.usesOnlineAI { return OnlineServiceNames.activeLabel(for: settings) }
        switch setup.state {
        case .ready: return T("On this Mac", table: "App")
        case .preparing: return T("Getting ready…", table: "App")
        case .downloading: return T("Loading AI…", table: "App")
        default: return T("Not set up", table: "App")
        }
    }
}

/// Quiet sidebar footer: direct Settings access on the left and a subtle privacy/AI pill on the right.
private struct SidebarFooter: View {
    @ObservedObject var setup: SetupModel
    private let settingsHoverState = State(initialValue: false)
    private let aiHoverState = State(initialValue: false)

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(compactAI: false)
            row(compactAI: true)
        }
        .padding(.horizontal, Space.l)
        .padding(.vertical, Space.ml)
        .frame(maxWidth: .infinity)
        .background {
            if Theme.drawsGlass {
                Rectangle().fill(.bar).overlay(Theme.sideTint)
            } else {
                Rectangle().fill(Color(nsColor: Theme.chatTint)).overlay(Theme.sideTint)
            }
        }
        .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 1) }
    }

    /// When it gets tight the AI keeps its symbol only: "Settings…" stays a word.
    private func row(compactAI: Bool) -> some View {
        HStack(spacing: Space.s) {
            settingsButton
            Spacer(minLength: Space.xs)
            aiPill(compact: compactAI)
        }
    }

    private var settingsButton: some View {
        Button { SettingsWindow.shared.show(.general) } label: {
            HStack(spacing: Space.s) {
                Image(systemName: "gearshape")
                    .font(Typo.footnote.weight(.medium))
                Text(T("Settings…", table: "App"))
                    .font(Typo.footnote.weight(.medium))
                    .lineLimit(1)
            }
            .foregroundStyle(settingsHoverState.wrappedValue ? Theme.ink : Theme.ink2)
            .padding(.horizontal, Space.m)
            .frame(height: 26)
            .background(settingsHoverState.wrappedValue ? Theme.rowHover : .clear,
                        in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { hovering in withAnimation(Theme.quick) { settingsHoverState.wrappedValue = hovering } }
        .help(T("Settings…", table: "App") + " (⌘,)")
        .accessibilityLabel(T("Settings…", table: "App"))
    }

    private func aiPill(compact: Bool) -> some View {
        Button { SettingsWindow.shared.show(.ai) } label: {
            HStack(spacing: Space.xs) {
                if case .preparing = setup.state, !setup.usesOnlineAI {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: AIBadge.symbol(setup))
                        .font(Typo.caption.weight(.medium))
                }
                if !compact {
                    Text(AIBadge.label(setup))
                        .font(Typo.caption.weight(.medium))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(aiHoverState.wrappedValue ? Theme.ink : Theme.ink2)
            .padding(.horizontal, Space.m)
            .frame(height: 24)
            .background(aiHoverState.wrappedValue ? Theme.fill2 : Theme.fill, in: Capsule())
            .overlay { Capsule().strokeBorder(Theme.hairline, lineWidth: 1) }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Theme.quick) { aiHoverState.wrappedValue = hovering } }
        .help(AIBadge.label(setup) + "\n" + T("Change in Settings", table: "App"))
        .accessibilityLabel(AIBadge.label(setup))
        .accessibilityHint(T("Change in Settings", table: "App"))
    }
}
