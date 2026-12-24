import AppKit
import PippaCore
import SwiftUI

/// A table with its cells styled and measured once. While an answer streams in, one more word costs the cell it is in and
/// not the table, whatever its size.
@MainActor
final class RenderedTable {
    struct Cell: Sendable {
        var text: AttributedString
        var plain: String
        /// On one line, and its longest word: between the two a column may shrink.
        var width: CGFloat, word: CGFloat
    }

    /// Never changes: the same row is the same picture.
    final class Row: Sendable {
        let cells: [Cell]
        private let hasBreaks: Bool
        init(_ cells: [Cell]) { self.cells = cells; hasBreaks = cells.contains { $0.plain.contains(where: \.isNewline) } }
        subscript(column: Int) -> Cell { cells[column] }
        /// Every cell fits on one line in columns this wide.
        func isOneLine(in widths: [CGFloat]) -> Bool { !hasBreaks && zip(cells, widths).allSatisfy { $0.width + 2 * RenderedTable.padding <= $1 } }
    }

    let head: Row
    var header: [Cell] { head.cells }
    let rows: [Row]
    /// More of it is still coming.
    let isGrowing: Bool
    /// As written, with inline Markdown.
    let source: (header: [String], rows: [[String]])
    /// How the answer writes its numbers, for what a column of its leaves open (`NumberConvention`).
    var decimalComma: Bool? = nil { didSet { if decimalComma != oldValue { reading = nil; ordered = nil; summaries = [:] } } }
    var columns: Int { header.count }

    /// Checks count how often numbers are read.
    static var readForCheck: (() -> Void)?

    private var reading: LiveTable?
    /// The whole table read, column by column. Not while it grows: then `isNumeric(growing:)` is enough.
    var live: LiveTable {
        if let reading { return reading }
        Self.readForCheck?()
        let table = LiveTable(DocumentTable(header: header.map(\.plain), rows: rows.map { $0.cells.map(\.plain) }), decimalComma: decimalComma)
        reading = table
        return table
    }

    private var summaries: [Int: LiveTable.Summary] = [:]
    func summary(of column: Int) -> LiveTable.Summary {
        if let known = summaries[column] { return known }
        Self.readForCheck?()
        let summary = live.summary(of: column)
        summaries[column] = summary
        return summary
    }

    private var ordered: (sort: LiveTable.Sort?, rows: [Int])?
    func order(_ sort: LiveTable.Sort?) -> [Int] {
        if let ordered, ordered.sort == sort { return ordered.rows }
        let rows = live.order(sort)
        ordered = (sort, rows)
        return rows
    }

    /// What the rows before the last one say about a column. Each row is added once, when the next one begins.
    private struct Column {
        var width: CGFloat = 0, word: CGFloat = 0, filled = 0, isNumeric = true
        mutating func add(_ cell: Cell) {
            width = max(width, cell.width); word = max(word, cell.word)
            guard isNumeric, !ColumnReader.isBlank(cell.plain) else { return }
            filled += 1
            isNumeric = CellValue.isNumber(cell.plain)
        }
    }
    private var settled: (rows: Int, columns: [Column]) = (0, [])

    private func settle() {
        if settled.columns.isEmpty { settled.columns = Array(repeating: Column(), count: columns) }
        while settled.rows < rows.count - 1 {
            let row = rows[settled.rows]
            for column in 0..<columns { settled.columns[column].add(row[column]) }
            settled.rows += 1
        }
    }

    /// Per column: numbers, flush right. `growing`: as far as the finished rows say, each cell for itself.
    func isNumeric(growing: Bool) -> [Bool] {
        var numeric: [Bool]
        if growing, rows.count > 1 {
            settle()
            numeric = settled.columns.map { $0.isNumeric && $0.filled > 0 }
        } else { numeric = live.isNumeric }
        // Years in front name their rows: they stand on the left like any name. They still sort and sum as numbers.
        if numeric.first == true, source.rows.allSatisfy({ $0.first.map(Self.isYear) ?? true }) { numeric[0] = false }
        return numeric
    }

    private static func isYear(_ cell: String) -> Bool {
        let cell = cell.trimmingCharacters(in: CharacterSet(charactersIn: " *"))
        return cell.isEmpty || cell.count == 4 && (cell.hasPrefix("19") || cell.hasPrefix("20")) && cell.allSatisfy { ("0"..."9").contains($0) }
    }

    /// The numbers of a chart: plain text, whatever signs it holds.
    init(numbers table: DocumentTable, island: Bool) {
        head = Row(table.header.map { Self.measured(AttributedString($0), $0, island: island) })
        rows = table.rows.map { Row($0.map { Self.measured(AttributedString($0), $0, island: island) }) }
        source = (table.header, table.rows)
        isGrowing = false
        // Pippa wrote them herself.
        decimalComma = ArtifactChart.writesDecimalComma
    }

    /// `old` is the same table a moment ago, so only its last row may be different.
    init(header: [String], rows: [[String]], island: Bool, reusing old: RenderedTable? = nil, isGrowing: Bool = false) {
        self.isGrowing = isGrowing
        let columns = header.count, old = old.flatMap { $0.source.header == header ? $0 : nil }
        head = old?.head ?? Row(header.map { Self.cell($0, island: island) })
        var made = old?.rows ?? []
        let known = made.count
        var start = 0
        if let old, known > 0, known <= rows.count {
            start = known - 1
            settled = old.settled
        }
        for index in start..<max(start, rows.count) {
            let row = rows[index]
            if index < known, old?.source.rows[index] == row { continue }
            // Of the row that is being written only the last cell is new.
            let before = index < known ? old?.source.rows[index] : nil, kept = index < known ? made[index] : nil
            let cells = (0..<columns).map { column -> Cell in
                let raw = column < row.count ? row[column] : ""
                if let before, let kept, (column < before.count ? before[column] : "") == raw { return kept[column] }
                return Self.cell(raw, island: island)
            }
            if index < known { made[index] = Row(cells) } else { made.append(Row(cells)) }
        }
        if made.count > rows.count { made.removeLast(made.count - rows.count) }
        self.rows = made
        source = (header, rows)
    }

    private static func cell(_ raw: String, island: Bool) -> Cell {
        if raw.isEmpty { return Cell(text: "", plain: "", width: 1, word: 1) }
        // Most cells are plain words or numbers: only markup needs the parser.
        guard raw.contains(where: { "*_`[<\\&~!".contains($0) }) else { return measured(AttributedString(raw), raw, island: island) }
        let text = raw.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: [.regularExpression, .caseInsensitive])
        let styled = MarkdownRender.plainCode(MarkdownText.inline(text), font: font(bold: true, island: island))
        return measured(styled, InlineText.plain(styled), island: island)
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

    nonisolated static let padding: CGFloat = Space.l
    /// Room for the arrow of the sorted column, kept free so sorting moves nothing.
    private static let arrow: CGFloat = 13
    /// Text wider than this wraps rather than pushing the next column out of sight.
    private static let widest: CGFloat = 300

    /// Column widths that fill `available`; wider than that only where the longest words need it.
    func widths(in available: CGFloat, sortable: Bool, growing: Bool = false) -> [CGFloat] {
        guard columns > 0 else { return [] }
        settle()
        let settled = settled.columns, numeric = isNumeric(growing: growing)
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
    /// How far it is scrolled sideways, in halves of its width.
    private let placeState = State(initialValue: 0)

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
                        .onScrollGeometryChange(for: Int.self) { [width] in Int($0.contentOffset.x / max(1, width / 2)) } action: { placeState.wrappedValue = $1 }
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

    nonisolated private static let space = "pippa.table"

    private func content(_ widths: [CGFloat], width: CGFloat) -> some View {
        let count = isCut ? Self.shownRows : table.rows.count, totals = live ? 0 : table.live.totals
        let shown = live ? Array(0..<count) : Array(table.order(state.sort).prefix(count))
        let numeric = table.isNumeric(growing: live)
        return VStack(alignment: .leading, spacing: 0) {
            head(widths, numeric)
                .background(Theme.chatInset)
                .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 1) }
                // Rows that have passed under the heading do not come out again above it. At rest the table's edge cuts this off.
                .background(alignment: .top) {
                    Rectangle().fill(Color(nsColor: Theme.chatTint)).frame(height: Self.fade * 2).offset(y: -Self.fade * 2)
                }
                .zIndex(1)
                .modifier(StaysInView(top: island ? nil : large ? 0 : Self.fade, table: Self.space))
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

    @ViewBuilder private func head(_ widths: [CGFloat], _ numeric: [Bool]) -> some View {
        if island || live { TableRow(row: table.head, widths: widths, numeric: numeric, island: island, isHead: true, isLive: live).equatable() } else { buttons(widths, numeric) }
    }

    private func buttons(_ widths: [CGFloat], _ numeric: [Bool]) -> some View {
        HStack(alignment: .bottom, spacing: 0) {
            ForEach(0..<table.columns, id: \.self) { column in
                let trailing = numeric[column]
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

    private func sort(_ column: Int, _ ascending: Bool) {
        state.sort = .init(column: column, ascending: ascending)
        state.column = column
    }

    private func rows(_ order: [Int], _ widths: [CGFloat], _ numeric: [Bool], totals: Int) -> some View {
        let selected = state.column.flatMap { !live && !island && widths.indices.contains($0) ? $0 : nil }
        // While it grows, only the columns in sight and half a width to each side: each new word lays all of this out again.
        let half = width / 2, sight = live ? CGFloat(placeState.wrappedValue - 1) * half...CGFloat(placeState.wrappedValue + 3) * half : nil
        var start: CGFloat = 0, near = 0..<widths.count
        if let sight {
            let inside = widths.indices.filter { column in
                defer { start += widths[column] }
                return start <= sight.upperBound && start + widths[column] >= sight.lowerBound
            }
            near = (inside.first ?? 0)..<((inside.last ?? -1) + 1)
        }
        return ForEach(Array(order.enumerated()), id: \.element) { [near] place, row in
            let isTotal = row >= table.rows.count - totals
            TableRow(row: table.rows[row], widths: widths, numeric: numeric, isOdd: place % 2 == 1, isTotal: isTotal, selected: selected, island: island, isLive: live,
                     drawn: near.count < widths.count && table.rows[row].isOneLine(in: widths) ? near : nil, line: place == 0 ? .none : isTotal && place == order.count - totals ? .strong : .plain).equatable()
        }
    }
}

/// The heading follows the window's edge while its rows scroll by. Moved while drawing, so nothing is laid out again.
private struct StaysInView: ViewModifier {
    /// This far below the edge; `nil`: it scrolls along.
    var top: CGFloat?
    var table: String
    /// In an answer the scroll view is outside this graph.
    @Environment(\.visibleEdge) private var edge

    func body(content: Content) -> some View {
        content.visualEffect { [top, table, edge = edge?.y] content, proxy in content.offset(y: top.map { Self.stick(proxy, below: $0, edge: edge, of: table) } ?? 0) }
    }

    /// How far the heading has to move to stay in view, never past the table's last row.
    nonisolated private static func stick(_ proxy: GeometryProxy, below top: CGFloat, edge: CGFloat?, of table: String) -> CGFloat {
        let y = edge.map { proxy.frame(in: .named(VisibleEdge.space)).minY - $0 } ?? proxy.frame(in: .scrollView(axis: .vertical)).minY
        guard y < top, let table = proxy.bounds(of: .named(table)) else { return 0 }
        return min(top - y, max(0, table.height - proxy.size.height * 2))
    }
}

/// One row of a table. Drawn again only when something about it changed: a table that grows, or one the pointer moves over,
/// leaves the others alone.
private struct TableRow: View, Equatable {
    enum Line { case none, plain, strong }
    var row: RenderedTable.Row
    var widths: [CGFloat]
    var numeric: [Bool]
    var isOdd = false, isTotal = false
    var selected: Int?
    var island: Bool
    var isHead = false
    /// Its text can be selected once the table is finished.
    var isLive: Bool
    /// The columns to draw; the others keep their room. `nil`: all.
    var drawn: Range<Int>?
    var line = Line.none

    nonisolated static func == (a: TableRow, b: TableRow) -> Bool {
        a.row === b.row && a.widths == b.widths && a.numeric == b.numeric && a.isOdd == b.isOdd && a.isTotal == b.isTotal && a.selected == b.selected && a.line == b.line
            && a.island == b.island && a.isHead == b.isHead && a.isLive == b.isLive && a.drawn == b.drawn
    }

    var body: some View {
        let columns = drawn ?? 0..<widths.count
        HStack(alignment: isHead ? .bottom : .firstTextBaseline, spacing: 0) {
            ForEach(columns, id: \.self) { column in
                let cell = Self.cell(row[column].text, head: isHead, trailing: numeric[column], strong: isTotal, island: island)
                    .frame(width: widths[column], alignment: numeric[column] ? .trailing : .leading)
                if isLive { cell.textSelection(.disabled) } else { cell }
            }
        }
        .padding(.leading, widths[..<columns.lowerBound].reduce(0, +))
        .frame(width: widths.reduce(0, +), alignment: .leading)
        .background(isOdd ? Theme.chatInset.opacity(0.5) : .clear)
        .background(alignment: .leading) {
            if let selected { Rectangle().fill(Theme.accentTint.opacity(0.6)).frame(width: widths[selected]).offset(x: widths[..<selected].reduce(0, +)) }
        }
        .overlay(alignment: .top) { if line != .none { Rectangle().fill(line == .strong ? Theme.hairlineLifted : Theme.hairline).frame(height: 1) } }
        .accessibilityElement(children: .combine)
    }

    /// The head is quieter than the cells: medium weight in the secondary ink.
    static func cell(_ text: AttributedString, head: Bool, trailing: Bool, strong: Bool, island: Bool) -> some View {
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
            TableView(table: table, state: localState.wrappedValue, island: true, live: table.isGrowing)
        } else {
            let state = answer.map { ArtifactLibrary.shared.table($0.version(block)) } ?? localState.wrappedValue
            VStack(alignment: .leading, spacing: Space.xxs) {
                TableView(table: table, state: state, live: answer?.live == true, enlarge: answer?.enlarge(block))
                if let answer {
                    HStack(spacing: Space.xxs) {
                        if !answer.live { TableSummary(table: table, state: state).layoutPriority(1) }
                        Spacer(minLength: Space.m)
                        if !answer.live {
                            Group {
                                TableCopyButton(table: table, state: state)
                                ArtifactExportButton(kind: .table) { [title = ArtifactLibrary.shared.title(answer.version(block), in: answer.chat)] in
                                    ArtifactExport(table: table, sort: state.sort, title: title)
                                }
                                GhostButton(title: T("Enlarge", table: "Artifacts"), symbol: "arrow.up.left.and.arrow.down.right", compact: true) { answer.enlarge(block)?() }
                            }
                            .opacity(hoverState.wrappedValue ? 1 : 0)
                        }
                    }
                    // The room is there from the first row on, so nothing moves when the answer is finished.
                    .frame(minHeight: 24).padding(.bottom, -Space.m)
                }
            }
            .animation(Theme.move, value: state.column)
            .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering } }
        }
    }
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
            let summary = table.summary(of: column)
            // On one line, or on as many as it takes: never wider than the table it belongs to.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.l) { facts(summary); note(summary) }
                VStack(alignment: .leading, spacing: Space.xxs) {
                    HStack(spacing: Space.l) { facts(summary) }
                    note(summary)
                }
                VStack(alignment: .leading, spacing: Space.xxs) { facts(summary); note(summary) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .transition(.opacity)
            .accessibilityElement(children: .combine)
        }
    }

    /// "Sum 1.320,50 € · 3 rows": what was added is part of it.
    @ViewBuilder private func facts(_ summary: LiveTable.Summary) -> some View {
        if let sum = summary.sum { fact(T("Sum", table: "Artifacts"), sum + " · " + T("%lld rows", table: "Artifacts", summary.count), strong: true) }
        if let average = summary.average { fact(T("Average", table: "Artifacts"), average) }
        if summary.sum == nil { fact(T("Count", table: "Artifacts"), "\(summary.count)") }
    }

    private func fact(_ name: String, _ value: String, strong: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
            Text(name).font(Typo.footnote).foregroundStyle(Theme.ink3)
            Text(value).font(Typo.footnote.weight(strong ? .semibold : .medium)).foregroundStyle(Theme.ink).monospacedDigit()
        }
    }

    @ViewBuilder private func note(_ summary: LiveTable.Summary) -> some View {
        if let note = summary.note { Text(Self.text(note)).font(Typo.footnote).foregroundStyle(Theme.ink3) }
    }

    static func text(_ note: LiveTable.Note) -> String {
        switch note {
        case .withoutTotals(1): T("without 1 total row", table: "Artifacts")
        case .withoutTotals(let rows): T("without %lld total rows", table: "Artifacts", rows)
        case .maybeTotal: T("No sum: one row may be a total", table: "Artifacts")
        case .unclear(let cell): T("No sum: “%@” can’t be added", table: "Artifacts", cell)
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
