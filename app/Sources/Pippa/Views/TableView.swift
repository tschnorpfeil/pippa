import AppKit
import PippaCore
import SwiftUI

/// A table with its cells styled and measured once: while an answer streams in, only new rows cost anything.
@MainActor
final class RenderedTable {
    struct Cell {
        var text: AttributedString
        var plain: String
        /// On one line, and its longest word: between the two a column may shrink.
        var width: CGFloat, word: CGFloat
    }

    let header: [Cell]
    let rows: [[Cell]]
    /// As written, with inline Markdown.
    let source: (header: [String], rows: [[String]])
    private(set) lazy var live = LiveTable(DocumentTable(header: header.map(\.plain), rows: rows.map { $0.map(\.plain) }))
    var columns: Int { header.count }

    /// What the rows before the last one say about each column. The last one is still being written while an answer comes
    /// in: until the next begins this holds, so a word costs a word and not the whole table.
    private struct Column { var width: CGFloat = 0, word: CGFloat = 0, isNumeric = false }
    private var settled: [Column]?

    private func settledColumns() -> [Column] {
        if let settled { return settled }
        let done = rows.dropLast(), read = LiveTable(DocumentTable(header: header.map(\.plain), rows: done.map { $0.map(\.plain) }))
        let columns = (0..<columns).map { column in
            Column(width: done.map { $0[column].width }.max() ?? 0, word: done.map { $0[column].word }.max() ?? 0,
                   isNumeric: read.isNumeric.indices.contains(column) && read.isNumeric[column])
        }
        settled = columns
        return columns
    }

    /// Per column: numbers, flush right. `growing`: as far as the finished rows say.
    func isNumeric(growing: Bool) -> [Bool] { growing && rows.count > 1 ? settledColumns().map(\.isNumeric) : live.isNumeric }

    /// The numbers of a chart: plain text, whatever signs it holds.
    init(numbers table: DocumentTable, island: Bool) {
        header = table.header.map { Self.measured(AttributedString($0), $0, island: island) }
        rows = table.rows.map { $0.map { Self.measured(AttributedString($0), $0, island: island) } }
        source = (table.header, table.rows)
    }

    init(header: [String], rows: [[String]], island: Bool, reusing old: RenderedTable? = nil) {
        let columns = header.count
        let kept = old.flatMap { $0.source.header == header ? $0 : nil }
        self.header = kept?.header ?? header.map { Self.cell($0, island: island) }
        self.rows = rows.indices.map { index in
            if let kept, index < kept.rows.count, kept.source.rows[index] == rows[index] { return kept.rows[index] }
            let row = rows[index]
            return (0..<columns).map { Self.cell($0 < row.count ? row[$0] : "", island: island) }
        }
        source = (header, rows)
        if let kept, kept.rows.count == rows.count { settled = kept.settled }
    }

    private static func cell(_ raw: String, island: Bool) -> Cell {
        // Most cells are plain words or numbers: only markup needs the parser.
        guard raw.contains(where: { "*_`[<\\&~!".contains($0) }) else { return measured(AttributedString(raw), raw, island: island) }
        let text = raw.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: [.regularExpression, .caseInsensitive])
        let styled = MarkdownRender.plainCode(MarkdownText.inline(text), font: font(bold: true, island: island))
        return measured(styled, String(styled.characters), island: island)
    }

    static func font(bold: Bool, island: Bool) -> Font {
        let font: Font = island ? .system(size: 12, design: .rounded) : Typo.callout
        return bold ? font.weight(.medium) : font
    }

    private static let sizes = (chat: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold),
                                island: NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold))

    private static func measured(_ text: AttributedString, _ plain: String, island: Bool) -> Cell {
        // As if in bold: a row that turns out to be the total is, and an amount never breaks for it.
        let attributes: [NSAttributedString.Key: Any] = [.font: island ? sizes.island : sizes.chat]
        func width(_ text: some StringProtocol) -> CGFloat { (String(text) as NSString).size(withAttributes: attributes).width.rounded(.up) + 1 }
        let lines = plain.split(whereSeparator: \.isNewline)
        let whole = lines.map(width).max() ?? 0
        // A long cell wraps anyway: only then does its longest word matter.
        let word = whole <= 60 ? whole : plain.split(whereSeparator: \.isWhitespace).max { $0.count < $1.count }.map(width) ?? 0
        return Cell(text: text, plain: plain, width: whole, word: min(word, whole))
    }

    // MARK: Columns

    static let padding: CGFloat = Space.l
    /// Room for the arrow of the sorted column, kept free so sorting moves nothing.
    private static let arrow: CGFloat = 13
    /// Text wider than this wraps rather than pushing the next column out of sight.
    private static let widest: CGFloat = 300

    /// Column widths that fill `available`; wider than that only where the longest words need it.
    func widths(in available: CGFloat, sortable: Bool, growing: Bool = false) -> [CGFloat] {
        guard columns > 0 else { return [] }
        let settled = settledColumns(), numeric = isNumeric(growing: growing)
        var natural = [CGFloat](), least = [CGFloat]()
        for column in 0..<columns {
            let head = header[column].word + (sortable ? Self.arrow : 0)
            let last = rows.last?[column]
            let widest = max(settled[column].width, last?.width ?? 0, header[column].width + (sortable ? Self.arrow : 0), 24)
            let word = max(settled[column].word, last?.word ?? 0, head, 24)
            // A number never breaks; neither does what is short.
            let whole = numeric[column] || widest <= 90
            natural.append(min(widest, max(Self.widest, word)) + 2 * Self.padding)
            least.append((whole ? widest : min(max(word, 60), 200)) + 2 * Self.padding)
        }
        let sum = natural.reduce(0, +), floor = least.reduce(0, +)
        if sum <= available {
            // The room left over goes to all, by how much they hold: the table ends where the text ends.
            return natural.map { $0 + (available - sum) * $0 / sum }
        }
        guard floor < available else { return least }
        // Too wide: the widest columns give way first, down to one common width, so a short one never breaks for a long one.
        func cut(_ level: CGFloat) -> [CGFloat] { zip(natural, least).map { max(min($0, level), $1) } }
        var low: CGFloat = 0, high = natural.max() ?? 0
        for _ in 0..<30 {
            let middle = (low + high) / 2
            if cut(middle).reduce(0, +) > available { high = middle } else { low = middle }
        }
        let widths = cut(low), rest = available - widths.reduce(0, +)
        return widths.enumerated().map { $1 + ($0 == widths.count - 1 ? rest : 0) }
    }
}

/// How the person left a table: shared by its place in the answer and the panel, and kept while the app runs.
@MainActor @Observable
final class TableState {
    var sort: LiveTable.Sort?
    /// The column whose sum shows below.
    var column: Int?

    func click(_ column: Int) {
        sort = LiveTable.Sort.next(sort, click: column)
        self.column = column
    }
}

/// A table to work with: as wide as the text, sorted by a click on a heading, with the sum of the selected column below.
/// The heading stays in view while the table scrolls through; a table too wide for the column scrolls sideways.
struct TableView: View {
    var table: RenderedTable
    var state: TableState
    /// In the panel: every row, and the panel's own scrolling around it.
    var large = false
    var island = false
    /// More rows are still coming: they are read, not worked with.
    var live = false
    /// Opens the whole table where an answer shows only its beginning.
    var enlarge: (() -> Void)?

    private let widthState = State<CGFloat?>(initialValue: nil)
    private let expandedState = State(initialValue: false)
    /// Too wide, and not scrolled to its last column.
    private let hasMoreState = State(initialValue: true)

    static let shownRows = 25
    private var width: CGFloat { widthState.wrappedValue ?? (island ? 340 : large ? 600 : Layout.column) }
    private var isCut: Bool { !large && !expandedState.wrappedValue && table.rows.count > Self.shownRows + 5 }

    var body: some View {
        let widths = table.widths(in: width, sortable: !island, growing: live), whole = widths.reduce(0, +)
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if whole > width + 1 {
                    ScrollView(.horizontal) { content(widths, width: whole) }.scrollIndicators(.automatic)
                        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.x + $0.containerSize.width < $0.contentSize.width - 4 }
                            action: { _, more in hasMoreState.wrappedValue = more }
                        // Fades out where more columns follow: the edge may fall exactly between two of them.
                        .mask {
                            HStack(spacing: 0) {
                                Rectangle()
                                LinearGradient(colors: [.black, .black.opacity(0.1)], startPoint: .leading, endPoint: .trailing)
                                    .frame(width: hasMoreState.wrappedValue ? 36 : 0)
                            }
                        }
                } else {
                    content(widths, width: whole)
                }
            }
            // As wide as it may be, never as its content wants: that is what the columns are fitted to.
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .clipShape(shape)
            .overlay { shape.strokeBorder(Theme.hairline, lineWidth: 1).allowsHitTesting(false) }
            if isCut { more }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { widthState.wrappedValue = $0 }
        .accessibilityElement(children: .contain)
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Radius.control, style: .continuous) }

    private var more: some View {
        Button { if let enlarge { enlarge() } else { expandedState.wrappedValue = true } } label: {
            Text(T("Show all %lld rows", table: "Artifacts", table.rows.count)).font(Typo.footnote.weight(.medium)).foregroundStyle(Theme.ink2)
                .padding(.vertical, Space.m).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
    }

    private static let space = "pippa.table"

    private func content(_ widths: [CGFloat], width: CGFloat) -> some View {
        let order = live ? Array(table.rows.indices) : table.live.order(state.sort), totals = live ? 0 : table.live.totals
        let numeric = table.isNumeric(growing: live)
        let shown = isCut ? Array(order.prefix(Self.shownRows)) : order
        return VStack(alignment: .leading, spacing: 0) {
            head(widths, numeric)
                .background(Theme.chatInset)
                .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 1) }
                // Rows that have passed under the heading do not come out again above it. At rest the table's edge cuts this off.
                .background(alignment: .top) {
                    Rectangle().fill(Color(nsColor: Theme.chatTint)).frame(height: Self.fade * 2).offset(y: -Self.fade * 2)
                }
                .zIndex(1)
                // Follows the window's edge while its rows scroll by. Moved while drawing, so nothing is laid out again.
                .visualEffect { [island, large] content, proxy in content.offset(y: island ? 0 : Self.stick(proxy, below: large ? 0 : Self.fade)) }
            // Lazy only where there is much: rows out of sight would otherwise change the height while scrolling.
            if large && shown.count > 60 { LazyVStack(alignment: .leading, spacing: 0) { rows(shown, widths, numeric, totals: totals) } }
            else { rows(shown, widths, numeric, totals: totals) }
        }
        .frame(width: width, alignment: .leading)
        .coordinateSpace(.named(Self.space))
        .animation(shown.count <= 60 ? Theme.move : nil, value: state.sort)
    }

    /// The conversation fades out under the window's bar: the heading stops where it can still be read.
    nonisolated private static let fade: CGFloat = 16

    /// How far the heading has to move to stay in view, never past the table's last row.
    nonisolated private static func stick(_ proxy: GeometryProxy, below top: CGFloat) -> CGFloat {
        let place = proxy.frame(in: .scrollView(axis: .vertical))
        guard place.minY < top, let table = proxy.bounds(of: .named(space)) else { return 0 }
        return min(top - place.minY, max(0, table.height - proxy.size.height * 2))
    }

    private func head(_ widths: [CGFloat], _ numeric: [Bool]) -> some View {
        HStack(alignment: .bottom, spacing: 0) {
            ForEach(0..<table.columns, id: \.self) { column in
                let trailing = numeric[column]
                if island || live {
                    cell(table.header[column].text, head: true, trailing: trailing).frame(width: widths[column], alignment: trailing ? .trailing : .leading)
                } else {
                    HeadButton(title: table.header[column].text, plain: table.header[column].plain, trailing: trailing,
                               sort: state.sort?.column == column ? state.sort : nil, selected: state.column == column) { state.click(column) }
                        .frame(width: widths[column], alignment: trailing ? .trailing : .leading)
                        .contextMenu {
                            Button(T("Sort Ascending", table: "Artifacts")) { sort(column, true) }
                            Button(T("Sort Descending", table: "Artifacts")) { sort(column, false) }
                            Button(T("Original Order", table: "Artifacts")) { state.sort = nil }
                            Divider()
                            // The sum without changing the order.
                            Button(state.column == column ? T("Deselect Column", table: "Artifacts") : T("Select Column", table: "Artifacts")) {
                                state.column = state.column == column ? nil : column
                            }
                            Button(T("Copy Column", table: "Artifacts")) { TableClipboard.copy(column: column, of: table.live, sort: state.sort) }
                        }
                }
            }
        }
    }

    private func sort(_ column: Int, _ ascending: Bool) {
        state.sort = .init(column: column, ascending: ascending)
        state.column = column
    }

    private func rows(_ order: [Int], _ widths: [CGFloat], _ numeric: [Bool], totals: Int) -> some View {
        ForEach(Array(order.enumerated()), id: \.element) { place, row in
            let isTotal = row >= table.rows.count - totals
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                ForEach(0..<table.columns, id: \.self) { column in
                    let trailing = numeric[column]
                    cell(table.rows[row][column].text, head: false, trailing: trailing, strong: isTotal)
                        .frame(width: widths[column], alignment: trailing ? .trailing : .leading)
                }
            }
            .background(place % 2 == 1 ? Theme.chatInset.opacity(0.5) : .clear)
            .background(alignment: .leading) {
                if let selected = state.column, !live, !island, widths.indices.contains(selected) {
                    Rectangle().fill(Theme.accentTint.opacity(0.6)).frame(width: widths[selected])
                        .offset(x: widths[..<selected].reduce(0, +))
                }
            }
            .overlay(alignment: .top) { if place > 0 { Rectangle().fill(isTotal && place == order.count - totals ? Theme.hairlineLifted : Theme.hairline).frame(height: 1) } }
            .accessibilityElement(children: .combine)
        }
    }

    /// The head is quieter than the cells: medium weight in the secondary ink.
    private func cell(_ text: AttributedString, head: Bool, trailing: Bool, strong: Bool = false) -> some View {
        Text(text).font(RenderedTable.font(bold: head || strong, island: island))
            .foregroundStyle(head ? Theme.ink2 : Theme.ink)
            .monospacedDigit()
            .multilineTextAlignment(trailing ? .trailing : .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, RenderedTable.padding).padding(.vertical, 7)
    }
}

/// A heading that sorts: up, down, back. The arrow says which way.
private struct HeadButton: View {
    var title: AttributedString
    var plain: String
    var trailing: Bool
    var sort: LiveTable.Sort?
    var selected: Bool
    var action: () -> Void
    private let hoverState = State(initialValue: false)

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                if trailing { arrow }
                Text(title).font(RenderedTable.font(bold: true, island: false))
                    .foregroundStyle(selected || hoverState.wrappedValue ? Theme.ink : Theme.ink2)
                    .multilineTextAlignment(trailing ? .trailing : .leading)
                    .fixedSize(horizontal: false, vertical: true)
                if !trailing { arrow }
            }
            .padding(.leading, trailing ? 0 : RenderedTable.padding).padding(.trailing, trailing ? RenderedTable.padding : 0).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: trailing ? .trailing : .leading)
            .background(hoverState.wrappedValue ? Theme.rowHover : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .textSelection(.disabled)
        .onHover { hovering in withAnimation(Theme.press) { hoverState.wrappedValue = hovering } }
        .help(T("Sort by “%@”", table: "Artifacts", plain))
        .accessibilityLabel(T("Sort by “%@”", table: "Artifacts", plain))
        .accessibilityValue(sort.map { $0.ascending ? T("Ascending", table: "Artifacts") : T("Descending", table: "Artifacts") } ?? "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var arrow: some View {
        Image(systemName: sort?.ascending == false ? "chevron.down" : "chevron.up")
            .font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.accent)
            .opacity(sort == nil ? 0 : 1)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 10)
    }
}

/// A table in an answer: the table, and under it the sum of the selected column and what can be done with it.
struct AnswerTable: View {
    var table: RenderedTable
    var block: Int
    var island = false
    @Environment(\.answer) private var answer
    private let localState = State(initialValue: TableState())
    private let hoverState = State(initialValue: false)

    var body: some View {
        if island {
            TableView(table: table, state: localState.wrappedValue, island: true)
        } else {
            let state = answer.map { ArtifactLibrary.shared.table($0.version(block)) } ?? localState.wrappedValue
            VStack(alignment: .leading, spacing: Space.xxs) {
                TableView(table: table, state: state, live: answer?.live == true, enlarge: answer.map { answer in { open(answer) } })
                if let answer {
                    HStack(spacing: Space.xxs) {
                        if !answer.live { TableSummary(table: table, state: state) }
                        Spacer(minLength: Space.m)
                        if !answer.live {
                            Group {
                                TableCopyButton(table: table, state: state)
                                ArtifactExportButton(kind: .table) { [title = ArtifactLibrary.shared.title(answer.version(block), in: answer.chat)] in
                                    ArtifactExport(table: table, sort: state.sort, title: title)
                                }
                                GhostButton(title: T("Enlarge", table: "Artifacts"), symbol: "arrow.up.left.and.arrow.down.right", compact: true) { open(answer) }
                            }
                            .opacity(hoverState.wrappedValue ? 1 : 0)
                        }
                    }
                    // The room is there from the first row on, so nothing moves when the answer is finished.
                    .frame(height: 24).padding(.bottom, -Space.m)
                }
            }
            .animation(Theme.move, value: state.column)
            .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering } }
        }
    }

    private func open(_ answer: AnswerContext) { ArtifactLibrary.shared.open(answer.version(block), in: answer.chat) }
}

/// Copies the table in the order on screen.
struct TableCopyButton: View {
    var table: RenderedTable
    var state: TableState
    private let copiedState = State(initialValue: false)

    var body: some View {
        GhostButton(title: copiedState.wrappedValue ? T("Copied", table: "App") : T("Copy Table", table: "Artifacts"),
                    symbol: copiedState.wrappedValue ? "checkmark" : "doc.on.doc", compact: true) {
            TableClipboard.copy(table.live.sorted(state.sort))
            CopyButton.confirm(copiedState)
        }
    }
}

/// Sum, average and count of the selected column, where they mean something.
struct TableSummary: View {
    var table: RenderedTable
    var state: TableState

    var body: some View {
        if let column = state.column, column < table.columns {
            let summary = table.live.summary(of: column)
            HStack(spacing: Space.l) {
                if let sum = summary.sum { fact(T("Sum", table: "Artifacts"), sum, strong: true) }
                if let average = summary.average { fact(T("Average", table: "Artifacts"), average) }
                fact(T("Count", table: "Artifacts"), "\(summary.count)")
            }
            .fixedSize()
            .textSelection(.enabled)
            .transition(.opacity)
            .accessibilityElement(children: .combine)
        }
    }

    private func fact(_ name: String, _ value: String, strong: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
            Text(name).font(Typo.footnote).foregroundStyle(Theme.ink3)
            Text(value).font(Typo.footnote.weight(strong ? .semibold : .medium)).foregroundStyle(Theme.ink).monospacedDigit()
        }
    }
}

/// A table on the pasteboard: as a table for Mail, Word and Excel, as cells for Numbers, and as text for everything else.
@MainActor
enum TableClipboard {
    static func copy(_ table: DocumentTable, to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        let text = table.tabSeparated
        pasteboard.setString(table.html, forType: .html)
        pasteboard.setString(text, forType: .tabularText)
        pasteboard.setString(text, forType: .string)
    }

    static func copy(column: Int, of table: LiveTable, sort: LiveTable.Sort?, to pasteboard: NSPasteboard = .general) {
        let sorted = table.sorted(sort)
        copy(DocumentTable(header: sorted.header.indices.contains(column) ? [sorted.header[column]] : [],
                           rows: sorted.rows.map { [column < $0.count ? $0[column] : ""] }), to: pasteboard)
    }
}
