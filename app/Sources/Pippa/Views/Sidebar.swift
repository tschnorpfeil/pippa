import AppKit
import PippaCore
import SwiftUI

/// The conversations: "New Conversation" on top, then pinned and by day. One line per conversation; a running answer,
/// an unseen answer or a pin shows at the end of its row, and on hover the row's menu takes that place.
struct Sidebar: View {
    @ObservedObject var chat: ChatModel
    @ObservedObject var setup: SetupModel = .shared
    var search: Binding<String>
    /// "For You" shows in the middle instead of a conversation.
    var showingForYou: Binding<Bool>
    @ObservedObject private var proactivity = ProactivityCoordinator.shared
    /// The conversation whose title is being edited right in its row.
    private let renamingState = State<String?>(initialValue: nil)
    @Environment(\.colorScheme) private var colorScheme

    private var query: String { search.wrappedValue.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        let groups = self.groups
        let query = self.query
        List {
            NewConversationRow { newConversation() }
                .listRowInsets(EdgeInsets(top: Space.xxs, leading: 0, bottom: 0, trailing: 0))
            ForYouRow(selected: showingForYou.wrappedValue,
                      count: proactivity.settings.enabled ? proactivity.openMatters.count : 0) {
                showingForYou.wrappedValue = true
            }
            .listRowInsets(EdgeInsets(top: Space.xxs, leading: 0, bottom: Space.s, trailing: 0))
            if groups.isEmpty && chat.isLoaded {
                emptyState
                    .listRowInsets(EdgeInsets(top: Space.x3, leading: Space.m, bottom: Space.l, trailing: Space.m))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } else {
                ForEach(groups, id: \.title) { group in
                    Section {
                        ForEach(group.items) { conversation in
                            ConversationRow(conversation: conversation,
                                            selected: !showingForYou.wrappedValue && conversation.id == chat.currentID,
                                            answering: (chat.isAnswering && chat.answeringID == conversation.id)
                                                || (chat.isMakingPDF && chat.pdfConversationID == conversation.id),
                                            queued: chat.queuedSends[conversation.id] != nil,
                                            unseen: chat.unseenIDs.contains(conversation.id),
                                            snippet: query.isEmpty ? nil : Self.snippet(conversation, query: query),
                                            canDelete: !(chat.isAnswering && chat.answeringID == conversation.id),
                                            renaming: renamingState.wrappedValue == conversation.id,
                                            open: {
                                                showingForYou.wrappedValue = false
                                                chat.select(conversation.id)
                                            },
                                            rename: { renamingState.wrappedValue = conversation.id },
                                            commitRename: { name in
                                                let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                                                if !name.isEmpty, name != conversation.title { chat.rename(conversation.id, to: name) }
                                                renamingState.wrappedValue = nil
                                            },
                                            cancelRename: { renamingState.wrappedValue = nil },
                                            togglePin: { chat.togglePin(conversation.id) },
                                            delete: { chat.delete(conversation.id) })
                                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: Space.xxs, trailing: 0))
                        }
                    } header: {
                        // The system's own grey for these is 2:1 on the list; a day is there to be read.
                        Text(group.title).font(Typo.caption.weight(.semibold)).foregroundStyle(Theme.ink3)
                    }
                }
            }
        }
        // Dark only: light keeps the system's own list background.
        .scrollContentBackground(colorScheme == .dark ? .hidden : .automatic)
        .background(Theme.sideTint)
        .searchable(text: search, placement: .sidebar, prompt: T("Search", table: "App"))
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SidebarFooter(setup: setup)
        }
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
                Button(T("Clear Search", table: "App")) { search.wrappedValue = "" }.controlSize(.small)
            }
        }
        .padding(.horizontal, Space.m)
        .padding(.vertical, Space.xl)
        .frame(maxWidth: .infinity)
    }

    /// Pinned first, then by day. Worked out once per redraw (`body`), not once per use.
    private var groups: [(title: String, items: [Conversation])] {
        let query = query
        let found = query.isEmpty ? chat.conversations : chat.conversations.filter { conversation in
            conversation.title.localizedCaseInsensitiveContains(query)
                || conversation.messages.contains { $0.text.localizedCaseInsensitiveContains(query) }
        }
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

    /// While searching: the words around the first match in the conversation, on one line.
    static func snippet(_ conversation: Conversation, query: String) -> String? {
        for message in conversation.messages {
            guard let range = message.text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else { continue }
            let start = message.text.index(range.lowerBound, offsetBy: -24, limitedBy: message.text.startIndex) ?? message.text.startIndex
            // One line, without Markdown marks.
            var text = message.text[start...].prefix(120)
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
                .filter { !"*_`#".contains($0) }
                .trimmingCharacters(in: .whitespaces)
            if start != message.text.startIndex { text = "…" + text }
            return text
        }
        let preview = conversation.preview
        return preview.isEmpty ? nil : preview
    }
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
private struct ConversationRow: View {
    var conversation: Conversation
    var selected: Bool
    var answering: Bool
    /// A message waits here until the answer in another conversation ends.
    var queued: Bool
    var unseen: Bool
    /// While searching: where the words were found.
    var snippet: String?
    var canDelete: Bool
    /// The title is a text field: Return or clicking elsewhere keeps the new name, Escape keeps the old one.
    var renaming: Bool
    var open: () -> Void
    var rename: () -> Void
    var commitRename: (String) -> Void
    var cancelRename: () -> Void
    var togglePin: () -> Void
    var delete: () -> Void
    private let hoverState = State(initialValue: false)
    private let nameState = State(initialValue: "")
    private let finishedState = State(initialValue: false)
    @FocusState private var nameFocused: Bool

    private var hover: Bool { hoverState.wrappedValue }
    private var active: Bool { hover || selected }
    private var title: String { conversation.title.isEmpty ? T("New conversation", table: "App") : conversation.title }

    var body: some View {
        HStack(spacing: Space.xs) {
            if renaming {
                label
            } else {
                Button(action: open) { label }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
            }
            trailing.frame(width: 20, height: 20).opacity(renaming ? 0 : 1).allowsHitTesting(!renaming)
        }
        .padding(.leading, Space.m).padding(.trailing, Space.xs)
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
        .contextMenu { menuItems }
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
                    Text(title)
                        .font(Typo.callout.weight(selected ? .medium : .regular))
                        .foregroundStyle(active ? Theme.ink : Theme.ink2)
                        .lineLimit(1)
                    if let snippet {
                        Text(snippet).font(Typo.caption).foregroundStyle(Theme.ink3).lineLimit(1)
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

    /// What the row shows at its end: answering, a waiting message, a new answer, pinned; on hover the menu instead.
    private var trailing: some View {
        ZStack {
            Group {
                if answering {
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
            Menu { menuItems } label: {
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

    @ViewBuilder private var menuItems: some View {
        Button(T("Rename…", table: "App"), action: rename)
        Button(conversation.pinned == true ? T("Unpin", table: "App") : T("Pin", table: "App"), action: togglePin)
        Divider()
        Button(T("Delete", table: "App"), role: .destructive, action: delete).disabled(!canDelete)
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
            HStack(spacing: Space.s) {
                settingsButton(compact: false)
                Spacer(minLength: Space.xs)
                aiPill
            }
            HStack(spacing: Space.s) {
                settingsButton(compact: true)
                Spacer(minLength: Space.xs)
                aiPill
            }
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

    private func settingsButton(compact: Bool) -> some View {
        Button { SettingsWindow.shared.show(.general) } label: {
            HStack(spacing: Space.s) {
                Image(systemName: "gearshape")
                    .font(Typo.footnote.weight(.medium))
                if !compact {
                    Text(T("Settings…", table: "App"))
                        .font(Typo.footnote.weight(.medium))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(settingsHoverState.wrappedValue ? Theme.ink : Theme.ink2)
            .padding(.horizontal, compact ? Space.s : Space.m)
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

    private var aiPill: some View {
        Button { SettingsWindow.shared.show(.ai) } label: {
            HStack(spacing: Space.xs) {
                if case .preparing = setup.state, !setup.usesOnlineAI {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: AIBadge.symbol(setup))
                        .font(Typo.caption.weight(.medium))
                }
                Text(AIBadge.label(setup))
                    .font(Typo.caption.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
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
        .help(T("Change in Settings", table: "App"))
        .accessibilityLabel(AIBadge.label(setup))
        .accessibilityHint(T("Change in Settings", table: "App"))
    }
}
