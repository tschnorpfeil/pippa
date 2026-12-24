import PippaCore
import SwiftUI

/// The Artifact tab: one chart, drawing, page, table or draft, as large as the panel, with its versions and everything
/// that can be done with it.
struct ArtifactWorkspace: View {
    @ObservedObject var chat: ChatModel
    var library: ArtifactLibrary
    var conversation: String
    var id: String
    private let readerState = State(initialValue: BlockReader())
    private let zoomState = State(initialValue: ArtifactZoom())
    private let sourceState = State(initialValue: false)
    private let copiedState = State(initialValue: false)
    private let stillState = State(initialValue: false)

    var body: some View {
        if let entry = library.entry(id, in: conversation),
           let version = Optional(library.shown(entry)),
           let message = chat.conversations.first(where: { $0.id == conversation })?.messages.first(where: { $0.id == version.message }) {
            let live = chat.isAnswering && chat.answeringID == conversation && message.id == chat.conversations.first { $0.id == conversation }?.messages.last?.id
            let answer = AnswerContext(chat: chat, message: message, live: live, undoing: chat.undoing)
            VStack(alignment: .leading, spacing: 0) {
                let block = readerState.wrappedValue.block(version.block, of: message.text, live: live)
                head(entry, version, block, answer)
                Rectangle().fill(Theme.hairline).frame(height: 1)
                content(block, version, answer)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    // Another version is another picture: nothing of the last one's zoom or scrolling stays.
                    .id(version)
            }
            .environment(\.answer, answer)
        }
    }

    // MARK: Head

    private func head(_ entry: ArtifactLibrary.Entry, _ version: ArtifactLibrary.Version, _ block: RenderedBlock.Content?, _ answer: AnswerContext) -> some View {
        let all = library.entries[conversation] ?? []
        return HStack(alignment: .center, spacing: Space.m) {
            VStack(alignment: .leading, spacing: 1) {
                if all.count > 1 {
                    Menu {
                        ForEach(all) { other in
                            Button(other.title, systemImage: other.symbol) { SidePanelModel.shared.show(.artifact(other.id)) }
                        }
                    } label: {
                        HStack(spacing: Space.xs) {
                            title(entry)
                            Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.ink3)
                        }
                        .contentShape(Rectangle())
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                    .help(T("Everything made in this conversation", table: "Artifacts"))
                } else {
                    title(entry)
                }
                if entry.versions.count > 1 { versions(entry, version) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !answer.live { tools(block, entry, version, answer) }
        }
        .padding(.leading, Space.card).padding(.trailing, Space.m).padding(.vertical, Space.m)
        .frame(minHeight: 44)
    }

    private func title(_ entry: ArtifactLibrary.Entry) -> some View {
        Text(entry.title).font(Typo.headline).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.tail)
    }

    private func versions(_ entry: ArtifactLibrary.Entry, _ version: ArtifactLibrary.Version) -> some View {
        let place = entry.versions.firstIndex(of: version) ?? 0
        return HStack(spacing: 0) {
            step("chevron.left", T("Earlier Version", table: "Artifacts"), entry, place - 1)
            Text(T("Version %lld of %lld", table: "Artifacts", place + 1, entry.versions.count))
                .font(Typo.footnote).foregroundStyle(Theme.ink2).monospacedDigit()
            step("chevron.right", T("Later Version", table: "Artifacts"), entry, place + 1)
        }
        .padding(.leading, -Space.xs)
    }

    private func step(_ symbol: String, _ title: String, _ entry: ArtifactLibrary.Entry, _ place: Int) -> some View {
        Button { library.choose(entry.versions[place], in: entry) } label: {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.ink2)
                .frame(width: 20, height: 18).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!entry.versions.indices.contains(place))
        .opacity(entry.versions.indices.contains(place) ? 1 : 0.35)
        .help(title).accessibilityLabel(title)
    }

    @ViewBuilder private func tools(_ block: RenderedBlock.Content?, _ entry: ArtifactLibrary.Entry, _ version: ArtifactLibrary.Version, _ answer: AnswerContext) -> some View {
        HStack(spacing: Space.xxs) {
            switch block {
            case .artifact(let artifact, let chart):
                if chart == nil || chart?.drawing != nil {
                    GhostButton(title: ArtifactSource.toggleTitle(chart: chart != nil, shown: sourceState.wrappedValue),
                                symbol: ArtifactSource.toggleSymbol(chart: chart != nil, shown: sourceState.wrappedValue), compact: true) {
                        sourceState.wrappedValue.toggle()
                    }
                }
                ArtifactCopyButton(artifact: artifact, chart: chart, copiedState: copiedState)
                ArtifactExportButton(kind: ArtifactExport.kind(artifact, chart)) {
                    ArtifactExport(picture: artifact, chart: chart, title: entry.title)
                }
            case .table(let table):
                let state = library.table(version)
                TableCopyButton(table: table, state: state)
                ArtifactExportButton(kind: .table) { ArtifactExport(table: table, sort: state.sort, title: entry.title) }
            case .draft(let artifact):
                ArtifactExportButton(kind: .draft) { ArtifactExport(draft: answer.draft(version.block, source: artifact.source)) }
            default: EmptyView()
            }
        }
    }

    // MARK: Content

    @ViewBuilder private func content(_ block: RenderedBlock.Content?, _ version: ArtifactLibrary.Version, _ answer: AnswerContext) -> some View {
        switch block {
        case .artifact(let artifact, let chart?):
            if let drawing = chart.drawing, !sourceState.wrappedValue {
                GeometryReader { geometry in
                    ScrollView(.vertical) {
                        ArtifactChart(spec: chart, drawing: drawing, room: CGSize(width: max(200, geometry.size.width - 2 * Space.xl),
                                                                                 height: min(geometry.size.height - 2 * Space.xl, 520)))
                            .padding(Space.xl)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
                .id(artifact.source)
            } else {
                PanelTable(table: readerState.wrappedValue.numbers(of: chart, source: artifact.source), state: library.table(version))
            }
        case .artifact(let artifact, nil):
            if sourceState.wrappedValue {
                ArtifactSource(artifact: artifact)
            } else {
                ArtifactWebView(artifact: artifact, height: .constant(0), zoom: zoomState.wrappedValue, isStill: stillState.projectedValue)
                    .id(artifact.source)
                    .onChange(of: artifact.source) { stillState.wrappedValue = false }
                    .safeAreaInset(edge: .top, spacing: 0) { if stillState.wrappedValue { StillNote() } }
                    .overlay(alignment: .bottom) { ZoomBar(zoom: zoomState.wrappedValue).padding(.bottom, Space.l) }
            }
        case .table(let table):
            PanelTable(table: table, state: library.table(version), live: answer.live)
        case .draft(let artifact):
            ScrollView(.vertical) {
                DraftCardView(artifact: artifact, block: version.block, large: true).padding(.top, Space.m)
                    .textSelection(.enabled)
            }
            .scrollBounceBehavior(.basedOnSize)
        case .drawing(let kind):
            ArtifactPlaceholder(kind: kind, style: .chat).padding(Space.xl)
        case .code(let text):
            // Numbers that did not add up in the end: as they came.
            ScrollView { Text(text).font(Typo.code).foregroundStyle(Theme.ink).textSelection(.enabled).padding(Space.xl).frame(maxWidth: .infinity, alignment: .leading) }
        default: EmptyView()
        }
    }
}

/// Reads one block of an answer: only what is new while it is written, nothing again when it is finished.
@MainActor
private final class BlockReader {
    private let render = MarkdownRender()
    private var numbers: (source: String, table: RenderedTable)?

    func block(_ index: Int, of text: String, live: Bool) -> RenderedBlock.Content? {
        let blocks = render.blocks(for: text, highlights: [], style: .chat, live: live)
        return blocks.indices.contains(index) ? blocks[index].content : nil
    }

    func numbers(of chart: ChartSpec, source: String) -> RenderedTable {
        if let numbers, numbers.source == source { return numbers.table }
        let table = RenderedTable(numbers: ChartNumbers.table(chart), island: false)
        numbers = (source, table)
        return table
    }
}

/// A table over the whole panel, with the sum of the selected column at its foot.
private struct PanelTable: View {
    var table: RenderedTable
    var state: TableState
    var live = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical) {
                TableView(table: table, state: state, large: true, live: live)
                    .textSelection(.enabled).padding(Space.l)
            }
            .scrollBounceBehavior(.basedOnSize)
            Rectangle().fill(Theme.hairline).frame(height: 1)
            HStack(spacing: Space.l) {
                let rows = table.rows.count - (live ? 0 : table.live.totals)
                Text(rows == 1 ? T("1 row", table: "Artifacts") : T("%lld rows", table: "Artifacts", rows))
                    .font(Typo.footnote).foregroundStyle(Theme.ink3).monospacedDigit().lineLimit(1)
                Spacer(minLength: 0)
                if !live { TableSummary(table: table, state: state).layoutPriority(1) }
            }
            .padding(.horizontal, Space.card).padding(.vertical, Space.s).frame(minHeight: 32)
        }
        .animation(Theme.move, value: state.column)
    }
}

/// Closer, farther, whole: over the lower edge of a drawing.
private struct ZoomBar: View {
    var zoom: ArtifactZoom

    var body: some View {
        HStack(spacing: 0) {
            button("minus", T("Zoom Out", table: "Artifacts"), "-", enabled: zoom.canZoomOut) { zoom.zoomOut() }
            Button { zoom.fit() } label: {
                Text(verbatim: zoom.level.formatted(.percent.precision(.fractionLength(0)))).font(Typo.figure).foregroundStyle(Theme.ink2)
                    .frame(minWidth: 44, minHeight: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain).keyboardShortcut("0", modifiers: .command)
            .help(T("Whole Picture", table: "Artifacts")).accessibilityLabel(T("Whole Picture", table: "Artifacts"))
            button("plus", T("Zoom In", table: "Artifacts"), "+", enabled: zoom.canZoomIn) { zoom.zoomIn() }
        }
        .padding(.horizontal, Space.xs)
        .glass(Radius.panel, interactive: true)
    }

    private func button(_ symbol: String, _ title: String, _ key: KeyEquivalent, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(enabled ? Theme.ink : Theme.ink3)
                .frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!enabled).keyboardShortcut(key, modifiers: .command)
        .help(title).accessibilityLabel(title)
    }
}
