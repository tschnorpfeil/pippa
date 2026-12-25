import AppKit
import PippaCore
import SwiftUI

/// "Details": what goes along with the next question, what the latest answer read, did and checked, and, folded, what the
/// conversation rests on: earlier files and sources, saved facts. Facts from tool calls and Pi, never from
/// the model's text. Which AI answers next and where the words go sits pinned at the bottom.
struct ContextPanel: View {
    @ObservedObject var chat: ChatModel
    @ObservedObject var setup: SetupModel
    @ObservedObject private var settings = SettingsModel.shared
    @ObservedObject private var saved = SavedFacts.shared
    private let showsAllState = State(initialValue: false)
    private let changesState = State<[RunChange]>(initialValue: [])
    private let conversationState = State(initialValue: Self.unfolded)
    /// For a snapshot of what is folded.
    static var unfolded = false

    private var answer: ChatMessage? { chat.current?.messages.last { $0.role == .assistant } }
    private var running: Bool { chat.isAnswering && chat.answeringID == chat.currentID }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xxl) {
                next
                VStack(alignment: .leading, spacing: Space.xxs) {
                    headline(T("About this answer", table: "App"))
                    if let author { Text(author).font(Typo.caption).foregroundStyle(Theme.ink3) }
                }
                if answer == nil {
                    intro
                } else {
                    facts
                }
                conversation
            }
            .padding(.horizontal, Space.xl).padding(.top, Space.l).padding(.bottom, Space.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(Theme.move, value: chat.along)
            .animation(Theme.move, value: chat.attachments)
        }
        .bottomBar { footer }
        .onAppear { saved.reload() }
        .task(id: answer?.run) {
            let run = answer?.run
            changesState.wrappedValue = if let run { await PippaMCPService.runChanges(run.run) } else { [] }
        }
        .onChange(of: chat.isAnswering) { _, answering in if !answering { saved.reload() } }
        .onChange(of: chat.currentID) { _, _ in showsAllState.wrappedValue = false }
    }

    private func headline(_ text: String) -> some View {
        Text(text).font(Typo.headline).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
    }

    // MARK: The next question

    /// What goes along when the person presses Send now; × takes it out.
    @ViewBuilder private var next: some View {
        let front = settings.isRestrictedOnline ? nil : chat.frontApp
        let skill = settings.isRestrictedOnline ? nil : chat.along.skill
        if !chat.attachments.isEmpty || chat.along.hasMacContent || front != nil || skill != nil {
            VStack(alignment: .leading, spacing: Space.m) {
                headline(T("Goes along with your next question", table: "Composer"))
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(chat.attachments, id: \.self) { file in
                        PanelRow(symbol: "doc", title: file.lastPathComponent, detail: file.deletingLastPathComponent().lastPathComponent,
                                 action: { NSWorkspace.shared.open(file) }, side: .remove { chat.attachments.removeAll { $0 == file } })
                    }
                    ForEach(chat.along.mentions) { mention in
                        PanelRow(symbol: mention.kind.symbol, title: mention.title, detail: mention.detail.isEmpty ? nil : mention.detail, action: mention.show,
                                 side: .remove { chat.along.mentions.removeAll { $0.id == mention.id } })
                    }
                    ForEach(chat.along.quotes, id: \.self) { quote in
                        PanelRow(symbol: "text.quote", title: Mention.line(quote), detail: T("Quoted passage", table: "Composer"),
                                 side: .remove { chat.along.quotes.removeAll { $0 == quote } })
                    }
                    if let skill { PanelRow(symbol: "wand.and.stars", title: skill.title, detail: T("Skill", table: "Composer"), side: .remove { chat.along.skill = nil }) }
                    if let front { PanelRow(symbol: "macwindow", title: T("You were in %@", table: "App", front), side: .remove { chat.frontApp = nil }) }
                }
                if settings.isRestrictedOnline { note(T("You check each part before it leaves this Mac.", table: "Composer")) }
            }
        }
    }

    // MARK: The conversation

    @ViewBuilder private var conversation: some View {
        if let current = chat.current {
            let earlier = Self.earlier(current, in: chat.nextSession)
            let usage = Self.usage(current, in: chat.nextSession)
            if !earlier.isEmpty || showsFacts(current) {
                DisclosureGroup(isExpanded: conversationState.projectedValue) {
                    VStack(alignment: .leading, spacing: Space.xxl) {
                        if !earlier.isEmpty { basis(earlier) }
                        factsSection(current)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, Space.l)
                } label: {
                    headline(T("In this conversation", table: "Composer"))
                }
                .padding(.top, Space.xs)
                .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 1).offset(y: -Space.l) }
            }
            // Only once it matters.
            if let usage, usage.fraction > 0.75 { fullness(usage) }
        }
    }

    /// Something the conversation had before the latest answer.
    struct Basis: Identifiable {
        var id: String
        var symbol: String
        var title: String
        var detail: String?
        var open: (() -> Void)?
        /// Went out with one checked question and is in no session after it (`PiSession.Outgoing.approved`).
        var once = false
    }

    /// Files, picked things and sources of the conversation, the latest first, without those the latest answer lists itself.
    /// The AI on this Mac and each online AI have a Pi session of their own here, and only what `session` holds is part of
    /// what comes next. What went out with one checked question is in none, and shows as that.
    /// How full `session` was after its latest answer here.
    static func usage(_ conversation: Conversation, in session: String?) -> ContextUsage? {
        session.flatMap { session in conversation.messages.last { $0.session == session && $0.context != nil }?.context }
    }

    static func earlier(_ conversation: Conversation, in session: String?) -> [Basis] {
        let latest = conversation.messages.last { $0.role == .assistant }
        var seen = Set((latest?.sources ?? []).map { $0.location.isEmpty ? $0.name : $0.location }), found: [Basis] = []
        func add(_ key: String, _ basis: @autoclosure () -> Basis) { if seen.insert(key).inserted { found.append(basis()) } }
        var answered: String?
        for message in conversation.messages.reversed() {
            // A question belongs to the session that answered it.
            if message.role == .assistant { answered = message.session }
            if let shared = message.shared, let recipient = message.destination {
                for title in shared {
                    add("shared|" + recipient + title, Basis(id: "shared|" + recipient + title, symbol: "cloud", title: title, detail: T("Sent to %@ with one question", table: "Composer", recipient), once: true))
                }
                continue
            }
            guard let session, answered == session else { continue }
            for source in message.id == latest?.id ? [] : (message.sources ?? []).reversed() {
                let key = source.location.isEmpty ? source.name : source.location
                add(key, Basis(id: key, symbol: SourceChips.symbol(source.kind), title: source.name, detail: source.detail,
                               open: source.location.isEmpty ? nil : { SourceChips.open(source) }))
            }
            for path in message.files.reversed() {
                add(path, Basis(id: path, symbol: "doc", title: (path as NSString).lastPathComponent, detail: T("You added it", table: "Composer"),
                                open: { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }))
            }
            if let selection = message.selection {
                let key = "selection|" + selection.app + selection.text
                add(key, Basis(id: key, symbol: "text.quote", title: Mention.line(selection.text), detail: T("Selected text from %@", table: "Island", selection.app)))
            }
            for mention in message.along?.mentions ?? [] {
                add(mention.id, Basis(id: mention.id, symbol: mention.kind.symbol, title: mention.title, detail: T("You added it", table: "Composer"), open: mention.show))
            }
        }
        return found
    }

    private func basis(_ all: [Basis]) -> some View {
        let shown = showsAllState.wrappedValue ? all : Array(all.prefix(6))
        return section(T("Read and added earlier", table: "Composer")) {
            ForEach(shown) { PanelRow(symbol: $0.symbol, title: $0.title, detail: $0.detail, action: $0.open) }
            if all.count > shown.count {
                Button(T("Show all %lld", table: "Composer", all.count)) { withAnimation(Theme.arrive) { showsAllState.wrappedValue = true } }
                    .pippa(.quiet).font(Typo.footnote.weight(.medium))
            }
            if all.contains(where: { !$0.once }) {
                note(T("What Pippa has read here stays part of this conversation and can’t be taken back from it. A new conversation starts without it.", table: "Composer"))
            }
        }
    }

    // MARK: Saved facts

    private func showsFacts(_ conversation: Conversation) -> Bool { !saved.facts.isEmpty }

    /// Each saved fact, whether it went along, and the switch to leave it out here. An online AI without Mac access
    /// never gets one.
    @ViewBuilder private func factsSection(_ conversation: Conversation) -> some View {
        if showsFacts(conversation) {
            section(T("What Pippa remembers about you", table: "Composer")) {
                if settings.isRestrictedOnline {
                    note(T("Saved facts stay on this Mac: this online AI never gets them.", table: "Composer"))
                } else if !settings.inferenceSettings.capabilities.local.memory {
                    note(T("Switched off in Settings, so no saved fact goes along.", table: "Composer"))
                } else {
                    let without = Set(conversation.withoutFacts ?? [])
                    ForEach(saved.facts, id: \.self) { fact in
                        let out = without.contains(PersonalMemoryStore.digest(fact))
                        PanelRow(symbol: out ? "circle.dashed" : "person.text.rectangle", title: fact, detail: Self.state(of: fact, out: out, went: answer?.facts), quiet: out,
                                 side: out ? .add(T("Take along again", table: "Composer")) { chat.leaveOut(fact, false, in: conversation.id) }
                                     : .remove(T("Leave out of this conversation", table: "Composer")) { chat.leaveOut(fact, true, in: conversation.id) })
                            .contextMenu {
                                Button(T("Forget for good", table: "Composer"), role: .destructive) { saved.forget(fact) }.disabled(chat.isAnswering)
                            }
                            .accessibilityAction(named: Text(T("Forget for good", table: "Composer"))) { if !chat.isAnswering { saved.forget(fact) } }
                    }
                    if !without.isEmpty {
                        note(T("What you leave out no longer goes along from the next question on. Earlier answers here may have used it.", table: "Composer"))
                    }
                }
            }
        }
    }

    static func state(of fact: String, out: Bool, went: [String]?) -> String? {
        if out { return T("Left out here, still saved", table: "Composer") }
        guard let went else { return nil }
        // Saved since then, or left out then and taken along again.
        return went.contains(PersonalMemoryStore.digest(fact)) ? T("Went along with this answer", table: "Composer") : T("Not with this answer, goes along later", table: "Composer")
    }

    // MARK: How full

    private func fullness(_ usage: ContextUsage) -> some View {
        let locale = Locale(identifier: Bundle.module.preferredLocalizations.first ?? "en")
        return section(T("Room in this conversation", table: "Composer")) {
            HStack(spacing: Space.m) {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.fill3)
                        Capsule().fill(Theme.need).frame(width: max(4, geometry.size.width * usage.fraction))
                    }
                }
                .frame(height: 5)
                Text(usage.fraction.formatted(.percent.precision(.fractionLength(0)).locale(locale))).font(Typo.figure).foregroundStyle(Theme.ink2)
            }
            .padding(.vertical, Space.xs)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(T("%@ full", table: "Composer", usage.fraction.formatted(.percent.precision(.fractionLength(0)).locale(locale))))
            longConversationHint
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(Typo.caption).foregroundStyle(Theme.ink3).lineSpacing(2).fixedSize(horizontal: false, vertical: true).padding(.top, Space.xxs)
    }

    /// Who wrote the answer; `nil` for older answers and PDF actions, which have no recorded recipient.
    private var author: String? {
        if let provider = answer?.destination { return T("AI for this answer · %@", table: "App", provider) }
        return answer?.provenance != nil ? T("AI for this answer · On this Mac", table: "App") : nil
    }

    /// No answer yet: what the panel will show, instead of empty sections.
    private var intro: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            Text(T("After each answer you see here what Pippa read, what she changed on your Mac and which dates she checked.", table: "App"))
                .font(Typo.footnote).foregroundStyle(Theme.ink2).lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: Space.s) {
                introRow("doc.text", T("Read", table: "App"))
                introRow("checklist", T("Changed", table: "App"))
                introRow("checkmark.circle", T("Dates checked", table: "App"))
            }
        }
    }

    private func introRow(_ symbol: String, _ title: String) -> some View {
        HStack(spacing: Space.m) {
            Image(systemName: symbol).font(Typo.caption).foregroundStyle(Theme.ink3).frame(width: 16).accessibilityHidden(true)
            Text(title).font(Typo.footnote).foregroundStyle(Theme.ink3)
        }
    }

    @ViewBuilder private var facts: some View {
        // A date to check comes before anything else.
        let unsupported = answer?.unsupportedDates ?? []
        if !unsupported.isEmpty { dates }
        let sources = answer?.sources ?? []
        // The journal knows every change of the answer; a receipt of its own only has what it has not.
        let changes = changesState.wrappedValue
        let receipts = (answer?.receipts ?? []).filter { changes.isEmpty || !["done", "unclear"].contains($0.outcome) }
        if sources.isEmpty && receipts.isEmpty && changes.isEmpty {
            HStack(alignment: .top, spacing: Space.m) {
                Image(systemName: running ? "ellipsis.circle" : "checkmark.circle")
                    .font(Typo.footnote)
                    .foregroundStyle(Theme.ink3)
                    .frame(width: 16)
                    .padding(.top, 1)
                    .accessibilityHidden(true)
                Text(running
                     ? T("Nothing read or changed yet.", table: "App")
                     : T("Answered directly — nothing was opened or changed on your Mac.", table: "App"))
                    .font(Typo.footnote)
                    .foregroundStyle(Theme.ink2)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            if !sources.isEmpty {
                section(T("Read", table: "App")) {
                    ForEach(sources, id: \.self) { source in
                        PanelRow(symbol: SourceChips.symbol(source.kind), title: source.name, detail: source.detail,
                                 action: source.location.isEmpty ? nil : { SourceChips.open(source) })
                        // A document too long to read at once: the answer rests on Pippa's notes, which open here.
                        if let notes = source.notes {
                            PanelRow(symbol: "note.text", title: T("Notes on %@", table: "App", source.name),
                                     detail: T("Long document, read in parts", table: "App"),
                                     action: { NSWorkspace.shared.open(URL(fileURLWithPath: notes)) })
                        }
                    }
                }
            }
            if !receipts.isEmpty || !changes.isEmpty {
                section(T("Changed", table: "App")) {
                    ForEach(changes) { change in
                        PanelRow(symbol: change.symbol, title: change.name, detail: change.words, tint: change.tint, action: change.open?.run)
                    }
                    ForEach(Array(receipts.enumerated()), id: \.offset) { _, receipt in
                        PanelRow(symbol: ReceiptRow.symbol(receipt), title: ReceiptRow.title(receipt),
                                 detail: receipt.name.isEmpty ? nil : receipt.name,
                                 tint: receipt.undo == "removed" ? Theme.ink3 : receipt.outcome == "done" ? Theme.ok : Theme.need,
                                 action: ReceiptRow.openAction(receipt))
                    }
                }
            }
        }
        if unsupported.isEmpty, answer?.checkedDates?.isEmpty == false { dates }
    }

    private var dates: some View {
        section(T("Dates checked", table: "App")) {
            ForEach(answer?.unsupportedDates ?? [], id: \.self) {
                PanelRow(symbol: "exclamationmark.triangle", title: $0, detail: T("Worked out, please check", table: "App"), tint: Theme.need)
            }
            ForEach(answer?.checkedDates ?? [], id: \.self) {
                PanelRow(symbol: "checkmark.circle", title: $0, detail: T("In what I read", table: "App"), tint: Theme.ok)
            }
        }
    }

    private var longConversationHint: some View {
        VStack(alignment: .leading, spacing: Space.ml) {
            Text(T("This conversation is getting long. Starting a fresh one keeps Pippa fast.", table: "App"))
                .font(Typo.footnote)
                .foregroundStyle(Theme.ink2)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            ActionPill(title: T("New Conversation", table: "App")) {
                chat.newConversation()
            }
        }
    }

    /// Who answers next and where the words go, with the way to change it.
    private var footer: some View {
        let online = setup.usesOnlineAI
        let name = OnlineServiceNames.activeLabel(for: settings.inferenceSettings)
        let web = settings.inferenceSettings.capabilities[online: online].web
        let title = online ? T("%@ answers your next question", table: "Composer", name) : T("The AI on this Mac answers your next question", table: "Composer")
        let detail = !online ? (web ? T("No online AI gets your words. Web searches and page visits go online.", table: "Composer") : T("No online AI gets your words.", table: "Composer"))
            : settings.hasMacAccess ? T("Your words and what Pippa reads for an answer go to %@.", table: "Composer", name)
            : T("Only the words you type go to %@. Files, quotes and anything from this Mac go only after you check them.", table: "Composer", name)
        return HStack(alignment: .top, spacing: Space.m) {
            Image(systemName: online ? "cloud" : "laptopcomputer").font(Typo.footnote).foregroundStyle(Theme.ink2).frame(width: 16).padding(.top, 1).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(title).font(Typo.footnote.weight(.medium)).foregroundStyle(Theme.ink)
                Text(detail).font(Typo.caption).foregroundStyle(Theme.ink2)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Space.s)
            Button(T("Change…", table: "Composer")) { SettingsWindow.shared.show(.ai) }
                .pippa(.quiet).font(Typo.footnote.weight(.medium))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Space.xl).padding(.vertical, Space.l)
        .barGround()
        .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 1) }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text(title)
                .font(Typo.caption.weight(.semibold)).tracking(0.5).textCase(.uppercase)
                .foregroundStyle(Theme.ink3)
                .padding(.bottom, Space.xxs)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }
}

/// One fact in the panel; with an action it highlights on hover and shows where the click leads. `side` takes it out or
/// brings it back.
private struct PanelRow: View {
    struct Side {
        var symbol: String
        var title: String
        var run: () -> Void
        static func remove(_ title: String = T("Remove", table: "App"), _ run: @escaping () -> Void) -> Side { Side(symbol: "xmark", title: title, run: run) }
        static func add(_ title: String, _ run: @escaping () -> Void) -> Side { Side(symbol: "plus", title: title, run: run) }
    }
    var symbol: String
    var title: String
    var detail: String?
    var tint: Color = Theme.ink3
    /// Left out: still there, but not going along.
    var quiet = false
    var action: (() -> Void)?
    var side: Side?
    private let hoverState = State(initialValue: false)

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if let action {
                Button(action: action) { content }
                    .buttonStyle(.plain)
                    .pointerStyle(.link)
                    .help(T("Open", table: "App"))
            } else {
                content
            }
            if let side {
                Button { withAnimation(Theme.move) { side.run() } } label: {
                    Image(systemName: side.symbol).font(Typo.caption.weight(.semibold)).imageScale(.small)
                        .foregroundStyle(hoverState.wrappedValue ? Theme.ink : Theme.ink3)
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(side.title)
                .accessibilityLabel(side.title + ": " + title)
            }
        }
        .padding(.horizontal, Space.s)
        .background(hoverState.wrappedValue && (action != nil || side != nil) ? Theme.rowHover : .clear,
                    in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
        .padding(.horizontal, -Space.s)
        .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering } }
    }

    private var content: some View {
        HStack(alignment: .top, spacing: Space.m) {
            Image(systemName: symbol).font(Typo.footnote).foregroundStyle(tint).frame(width: 16).padding(.top, 1).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(Typo.footnote).foregroundStyle(quiet ? Theme.ink3 : Theme.ink).lineLimit(2).truncationMode(.middle)
                if let detail { Text(detail).font(Typo.caption).foregroundStyle(Theme.ink3).lineLimit(2) }
            }
            Spacer(minLength: 0)
            if action != nil {
                Image(systemName: "arrow.up.forward").font(Typo.caption.weight(.semibold)).imageScale(.small).foregroundStyle(Theme.ink3)
                    .padding(.top, 2)
                    .opacity(hoverState.wrappedValue ? 1 : 0)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
    }
}

/// The saved facts (`memory.md`) for the panel, read again when Details opens and after each answer.
@MainActor
final class SavedFacts: ObservableObject {
    static let shared = SavedFacts()
    @Published private(set) var facts: [String] = []
    private var sample = false

    func reload() { if !sample { facts = PersonalMemoryStore.load(from: ChatModel.memoryFile) } }

    /// Everywhere, not only here.
    func forget(_ fact: String) {
        if sample { facts.removeAll { $0 == fact } } else if let left = try? PersonalMemoryStore.remove(fact: fact, in: ChatModel.memoryFile) { facts = left }
    }

    /// Snapshots and checks: nothing is read from this Mac.
    func showForSnapshot(_ facts: [String]) { sample = true; self.facts = facts }
}
