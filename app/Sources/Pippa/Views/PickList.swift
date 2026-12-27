import AppKit
import PippaCore
import SwiftUI
import UniformTypeIdentifiers

/// One row in a list that is searched while typing: ⌘K, @ and /.
struct PickRow: Identifiable {
    enum Icon: Equatable {
        case symbol(String)
        /// A file's own icon, by its kind: nothing is read from the disk.
        case file(String)
        /// Under a title that says it all: the room stays, so the words line up.
        case none
    }
    let id: String
    var icon: Icon
    var title: String
    /// Where the searched words are, marked.
    var passage: SearchPassage?
    /// Quiet, behind the title.
    var detail = ""
    /// The shortcut that does the same.
    var keys: String?
    /// Something the person has to allow or open first.
    var locked = false
    /// The one in use, in a list that chooses one of several.
    var checked = false
    /// Says something about the list instead of offering a thing.
    var quiet = false
    /// ⌘Return does this instead, and what it is called.
    var other: (title: String, run: @MainActor () -> Void)?
    var run: @MainActor () -> Void
}

struct PickSection: Identifiable {
    /// Without one the rows stand under a line.
    var title: String
    var rows: [PickRow]
    /// Tells two sections without a title apart.
    var key = ""
    var id: String { title + key }
}

extension [PickSection] {
    var rows: [PickRow] { flatMap(\.rows) }

    /// The row after (or before) the chosen one; it stops at the ends.
    func step(from id: String?, _ by: Int) -> String? {
        let rows = rows
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return rows.first?.id }
        return rows[Swift.max(0, Swift.min(rows.count - 1, index + by))].id
    }
}

/// The sections with the chosen row marked and in view. The pointer chooses by moving, never by lying where a row appears.
struct PickList: View {
    var sections: [PickSection]
    var chosen: String?
    var choose: (String) -> Void
    var run: (PickRow) -> Void
    private let pointerState = State<CGPoint?>(initialValue: nil)

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // Not lazy: at most a few dozen rows, and the panel takes its height from them.
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(sections) { section in
                        if !section.title.isEmpty {
                            Text(section.title)
                                .font(Typo.caption.weight(.semibold)).foregroundStyle(Theme.ink3)
                                .padding(.horizontal, Space.ml).padding(.top, Space.m).padding(.bottom, Space.xs)
                                .accessibilityAddTraits(.isHeader)
                        } else if section.id != sections.first?.id {
                            Rectangle().fill(Theme.hairline).frame(height: 1).padding(.horizontal, Space.ml).padding(.vertical, Space.xs)
                        }
                        ForEach(section.rows) { row in
                            PickRowView(row: row, chosen: row.id == chosen)
                                .id(row.id)
                                .onTapGesture { run(row) }
                                .onContinuousHover(coordinateSpace: .global) { phase in
                                    guard case .active(let point) = phase else { return }
                                    // Rows that move under a resting pointer do not change the choice.
                                    if let last = pointerState.wrappedValue, last != point { choose(row.id) }
                                    pointerState.wrappedValue = point
                                }
                                .accessibilityElement(children: .combine)
                                .accessibilityAddTraits(row.id == chosen ? [.isButton, .isSelected] : .isButton)
                                .accessibilityAction { run(row) }
                                .accessibilityAction(named: Text(row.other?.title ?? row.title)) { (row.other?.run ?? row.run)() }
                        }
                    }
                }
                .padding(Space.s)
            }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: chosen) { _, id in
                guard let id else { return }
                // The first row brings its section's title along.
                if id == sections.rows.first?.id, let first = sections.first?.rows.first { proxy.scrollTo(first.id, anchor: .bottom) }
                else { proxy.scrollTo(id) }
            }
        }
    }
}

private struct PickRowView: View {
    var row: PickRow
    var chosen: Bool

    var body: some View {
        HStack(spacing: Space.ml) {
            icon.frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: Space.m) {
                    Text(row.title).font(row.quiet ? Typo.footnote : Typo.callout).foregroundStyle(row.locked ? Theme.ink2 : Theme.ink)
                        .lineLimit(1).truncationMode(.middle).layoutPriority(1)
                    if !row.detail.isEmpty {
                        Text(row.detail).font(Typo.footnote).foregroundStyle(Theme.ink3).lineLimit(1).truncationMode(.tail)
                    }
                }
                if let passage = row.passage {
                    PassageText(passage: passage).font(Typo.footnote).foregroundStyle(Theme.ink3).lineLimit(1)
                }
            }
            Spacer(minLength: Space.s)
            if row.checked {
                Image(systemName: "checkmark").font(Typo.footnote.weight(.semibold)).foregroundStyle(Theme.accent)
                    .accessibilityLabel(T("In use", table: "Composer"))
            }
            if let keys = row.keys {
                Text(verbatim: keys).font(Typo.footnote).foregroundStyle(Theme.ink3)
                    .accessibilityLabel(T("Shortcut %@", table: "Composer", keys))
            }
        }
        .padding(.horizontal, Space.ml)
        .frame(minHeight: row.passage == nil ? 32 : 44)
        .background(chosen ? Theme.accentTint : .clear, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        .contentShape(Rectangle())
    }

    @ViewBuilder private var icon: some View {
        switch row.icon {
        case .symbol(let name): Image(systemName: name).font(Typo.callout).foregroundStyle(chosen ? Theme.accent : Theme.ink2).accessibilityHidden(true)
        case .none: Color.clear.frame(height: 1).accessibilityHidden(true)
        case .file(let name):
            Image(nsImage: NSWorkspace.shared.icon(for: UTType(filenameExtension: (name as NSString).pathExtension.lowercased()) ?? .data))
                .resizable().frame(width: 18, height: 18).accessibilityHidden(true)
        }
    }
}

/// A passage with the found words in the ink of the text, semibold; colour stays for what can be pressed.
struct PassageText: View {
    var passage: SearchPassage

    var body: some View {
        Self.marked(passage, ink: Theme.ink)
    }

    /// One text with the found words semibold, and in `ink` when there is one.
    static func marked(_ passage: SearchPassage, ink: Color? = nil) -> Text {
        var text = AttributedString()
        for part in passage.parts {
            var run = AttributedString(part.text)
            if part.found {
                run.inlinePresentationIntent = .stronglyEmphasized
                if let ink { run.foregroundColor = ink }
            }
            text += run
        }
        return Text(text)
    }
}
