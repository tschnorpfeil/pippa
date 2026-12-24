import AppKit
import PippaCore
import SwiftUI

/// What goes along with the next question beside the words: the app in front, a skill, quotes and things picked with @.
/// Each can be removed.
struct ComposerChips: View {
    @ObservedObject var chat: ChatModel
    /// The app in front, when it goes along.
    var frontApp: String?
    /// An online AI without Mac access has no skills.
    var showsSkill: Bool

    private var skill: SkillUse? { showsSkill ? chat.along.skill : nil }

    var body: some View {
        if frontApp != nil || skill != nil || chat.along.hasMacContent {
            FlowRow(spacing: Space.s, maxItemWidth: 300) {
                if let frontApp {
                    ContextChip(symbol: "macwindow", text: T("You were in %@", table: "App", frontApp)) { chat.frontApp = nil }
                }
                if let skill { ContextChip(symbol: "wand.and.stars", text: skill.title) { chat.along.skill = nil } }
                ForEach(chat.along.quotes, id: \.self) { quote in
                    ContextChip(symbol: "text.quote", text: Mention.line(quote), help: quote) { chat.along.quotes.removeAll { $0 == quote } }
                }
                ForEach(chat.along.mentions) { mention in
                    ContextChip(symbol: mention.kind.symbol, text: mention.title, help: [mention.title, mention.detail].filter { !$0.isEmpty }.joined(separator: " · ")) {
                        chat.along.mentions.removeAll { $0.id == mention.id }
                    }
                }
            }
            .padding(.horizontal, Space.xs)
        }
    }
}

/// One of them. Without `remove` it only says what went along (in the question's bubble).
struct ContextChip: View {
    var symbol: String
    var text: String
    var help: String?
    var remove: (() -> Void)?

    var body: some View {
        HStack(spacing: Space.xs) {
            Image(systemName: symbol).font(Typo.caption).foregroundStyle(Theme.ink3).accessibilityHidden(true)
            Text(text).font(Typo.caption.weight(.medium)).foregroundStyle(Theme.ink2).lineLimit(1).truncationMode(.tail)
            if let remove {
                Button { withAnimation(Theme.leave) { remove() } } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.ink3)
                        .frame(width: 18, height: 18).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(T("Remove", table: "App"))
                .accessibilityLabel(T("Remove", table: "App") + ": " + text)
            }
        }
        .padding(.leading, Space.m).padding(.trailing, remove == nil ? Space.m : Space.xxs)
        .frame(height: 24)
        .background(Theme.fill2, in: Capsule())
        .help(help ?? text)
    }
}

/// Over a question that was sent: what went along with it.
struct SentContext: View {
    var along: QuestionContext

    var body: some View {
        FlowRow(spacing: Space.s, maxItemWidth: 240, trailing: true) {
            if let skill = along.skill { ContextChip(symbol: "wand.and.stars", text: skill.title) }
            ForEach(along.quotes, id: \.self) { ContextChip(symbol: "text.quote", text: Mention.line($0), help: $0) }
            ForEach(along.mentions) { ContextChip(symbol: $0.kind.symbol, text: $0.title, help: $0.detail) }
        }
        .padding(.leading, 64)
    }
}

/// The list for "@" and "/" over (or, near the window's top, under) the question field. It lies on top of the
/// conversation and moves nothing.
struct ComposerMenuView: View {
    @ObservedObject var menu: ComposerMenu
    var room: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if menu.sections.isEmpty {
                HStack(spacing: Space.m) {
                    ProgressView().controlSize(.mini)
                    Text(T("Looking on this Mac…", table: "Composer")).font(Typo.footnote).foregroundStyle(Theme.ink2)
                }
                .padding(Space.l)
            } else {
                PickList(sections: menu.sections, chosen: menu.chosen, choose: { menu.chosen = $0 }, run: { menu.run($0) })
            }
            if let note = menu.note {
                Rectangle().fill(Theme.hairline).frame(height: 1)
                Text(note).font(Typo.caption).foregroundStyle(Theme.ink3).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Space.xl).padding(.vertical, Space.m)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(maxHeight: max(120, min(320, room)), alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
        .raised(Radius.panel, lifted: true)
        .shadow(color: .black.opacity(0.12), radius: 20, y: 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(menu.trigger?.kind == .skill ? T("What Pippa Can Do", table: "Composer") : T("From this Mac", table: "Composer"))
    }
}
