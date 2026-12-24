import AppKit
import PippaCore
import SwiftUI

/// A picture inside an answer: a chart, an SVG drawing or HTML. Its buttons (code or table, copy, export, enlarge) show
/// on hover.
struct ArtifactView: View {
    var artifact: Artifact
    var style: MarkdownStyle
    /// A chart is read once, when its block is styled (`MarkdownRender`).
    var chart: ChartSpec?
    /// Its place in the answer.
    var block: Int
    @Environment(\.answer) private var answer
    private let hoverState = State(initialValue: false)
    private let sourceState = State(initialValue: false)
    private let copiedState = State(initialValue: false)
    private let tableState = State(initialValue: TableState())
    private let heightState: State<CGFloat>
    private let stillState = State(initialValue: false)

    init(artifact: Artifact, chart: ChartSpec?, style: MarkdownStyle, block: Int = 0) {
        self.artifact = artifact; self.chart = chart; self.style = style; self.block = block
        heightState = State(initialValue: ArtifactWebView.heights.object(forKey: artifact.source as NSString).map { CGFloat($0.doubleValue) } ?? 200)
    }

    var body: some View {
        if style.island && chart == nil {
            // Too narrow for a drawing: the window has it.
            Button { Island.shared.openChat() } label: {
                Label(T("Picture – open in Pippa", table: "App"), systemImage: ArtifactLibrary.symbol(.picture(artifact)))
                    .font(style.body).padding(.horizontal, Space.l).padding(.vertical, Space.m)
                    .background(Theme.fill2, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            card
        }
    }

    private var card: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            if let chart {
                VStack(alignment: .leading, spacing: Space.l) {
                    if !chart.title.isEmpty { Text(chart.title).font(style.island ? style.heading(3) : Typo.headline) }
                    if let drawing = chart.drawing, !sourceState.wrappedValue {
                        ArtifactChart(spec: chart, drawing: drawing, island: style.island)
                    } else {
                        TableView(table: RenderedTable(numbers: ChartNumbers.table(chart), island: style.island), state: tableState.wrappedValue,
                                  island: style.island, enlarge: enlarge)
                    }
                }
                .padding(style.island ? Space.l : Space.xl)
            } else if sourceState.wrappedValue {
                ArtifactSource(artifact: artifact).frame(height: min(max(heightState.wrappedValue, 160), 400))
            } else {
                ArtifactWebView(artifact: artifact, height: heightState.projectedValue, isStill: stillState.projectedValue).frame(height: heightState.wrappedValue)
                if stillState.wrappedValue { StillNote() }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.chatCard, in: shape)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Theme.hairline, lineWidth: 1).allowsHitTesting(false) }
        .overlay(alignment: .topTrailing) { if !style.island { buttons } }
        .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering } }
    }

    private var enlarge: (() -> Void)? {
        answer.map { answer in { ArtifactLibrary.shared.open(answer.version(block), in: answer.chat) } }
    }

    private var buttons: some View {
        let shown = hoverState.wrappedValue || copiedState.wrappedValue || sourceState.wrappedValue
        return HStack(spacing: 0) {
            if chart?.drawing != nil || chart == nil {
                GhostButton(title: ArtifactSource.toggleTitle(chart: chart != nil, shown: sourceState.wrappedValue),
                            symbol: ArtifactSource.toggleSymbol(chart: chart != nil, shown: sourceState.wrappedValue), compact: true) {
                    sourceState.wrappedValue.toggle()
                }
            }
            ArtifactCopyButton(artifact: artifact, chart: chart, copiedState: copiedState)
            ArtifactExportButton(kind: ArtifactExport.kind(artifact, chart)) {
                ArtifactExport(picture: artifact, chart: chart, title: AnswerArtifact.all(in: [.artifact(artifact)]).first.map(ArtifactLibrary.title) ?? "")
            }
            if let enlarge { GhostButton(title: T("Enlarge", table: "Artifacts"), symbol: "arrow.up.left.and.arrow.down.right", compact: true, action: enlarge) }
        }
        .padding(.horizontal, Space.xxs)
        .glass(Radius.row, interactive: true)
        .padding(Space.s)
        .opacity(shown ? 1 : 0)
    }
}

/// Under a page that could not be made safe to press, where its picture stands (`ShutPage`).
struct StillNote: View {
    var body: some View {
        Text(T("Shown as a picture: this page couldn’t be made safe to click.", table: "Artifacts"))
            .font(Typo.footnote).foregroundStyle(Theme.ink3).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Space.l).padding(.vertical, Space.s)
    }
}

/// Copies a drawing's code, or a chart's numbers as a table for a spreadsheet.
struct ArtifactCopyButton: View {
    var artifact: Artifact
    var chart: ChartSpec?
    var copiedState: State<Bool>

    var body: some View {
        GhostButton(title: copiedState.wrappedValue ? T("Copied", table: "App") : chart == nil ? T("Copy Code", table: "Artifacts") : T("Copy Table", table: "Artifacts"),
                    symbol: copiedState.wrappedValue ? "checkmark" : "doc.on.doc", compact: true) {
            if let chart {
                TableClipboard.copy(ChartNumbers.table(chart))
                CopyButton.confirm(copiedState)
            } else {
                CopyButton.copy(artifact.source, flag: copiedState)
            }
        }
    }
}

/// The code behind a drawing.
struct ArtifactSource: View {
    var artifact: Artifact

    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            Text(artifact.source).font(Typo.code).lineSpacing(3).foregroundStyle(Theme.ink).textSelection(.enabled)
                .padding(Space.l).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    static func toggleTitle(chart: Bool, shown: Bool) -> String {
        shown ? T("Show Picture", table: "App") : chart ? T("Show Table", table: "App") : T("Show Code", table: "App")
    }

    static func toggleSymbol(chart: Bool, shown: Bool) -> String {
        shown ? "eye" : chart ? "tablecells" : "chevron.left.forwardslash.chevron.right"
    }
}

/// While the block is still being written: what is coming, so half a drawing never flickers.
struct ArtifactPlaceholder: View {
    var kind: Artifact.Kind
    var style: MarkdownStyle

    var body: some View {
        Label(kind == .chart ? T("Drawing a chart …", table: "App") : T("Drawing a picture …", table: "App"),
              systemImage: kind == .chart ? "chart.bar" : "scribble.variable")
            .font(style.cell).foregroundStyle(Theme.ink3).shimmers(true)
            .frame(maxWidth: .infinity, minHeight: style.island ? 48 : 96)
            .background(Theme.chatInset, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
    }
}
