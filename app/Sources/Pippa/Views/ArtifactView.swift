import AppKit
import PippaCore
import SwiftUI
import UniformTypeIdentifiers

/// A picture inside an answer: a chart, an SVG drawing or HTML. Its buttons (code or table, copy, save) show on hover.
struct ArtifactView: View {
    var artifact: Artifact
    var style: MarkdownStyle
    /// A chart is read once, when its block is styled (`MarkdownRender`).
    var chart: ChartSpec?
    private let hoverState = State(initialValue: false)
    private let sourceState = State(initialValue: false)
    private let copiedState = State(initialValue: false)
    private let heightState: State<CGFloat>
    @Environment(\.colorScheme) private var scheme

    init(artifact: Artifact, chart: ChartSpec?, style: MarkdownStyle) {
        self.artifact = artifact; self.chart = chart; self.style = style
        heightState = State(initialValue: ArtifactWebView.heights.object(forKey: artifact.source as NSString).map { CGFloat($0.doubleValue) } ?? 200)
    }

    var body: some View {
        if style.island && chart == nil {
            // Too narrow for a drawing: the window has it.
            Button { Island.shared.openChat() } label: {
                Label(T("Picture – open in Pippa", table: "App"), systemImage: symbol)
                    .font(style.body).padding(.horizontal, Space.l).padding(.vertical, Space.m)
                    .background(Theme.fill2, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            card
        }
    }

    private var symbol: String { artifact.kind == .chart ? "chart.bar" : artifact.kind == .svg ? "scribble.variable" : "macwindow" }

    private var card: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            if let chart {
                // The table comes without a frame of its own inside the card.
                VStack(alignment: .leading, spacing: Space.l) {
                    if !chart.title.isEmpty { Text(chart.title).font(style.island ? style.heading(3) : Typo.headline).padding(.trailing, 90) }
                    if let drawing = chart.drawing, !sourceState.wrappedValue {
                        ArtifactChart(spec: chart, drawing: drawing, island: style.island)
                    } else {
                        table(chart)
                    }
                }
                .padding(style.island ? Space.l : Space.xl)
            } else if sourceState.wrappedValue {
                ScrollView([.horizontal, .vertical]) {
                    Text(artifact.source).font(style.code).lineSpacing(3)
                        .padding(Space.l).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: min(max(heightState.wrappedValue, 160), 400))
            } else {
                ArtifactWebView(artifact: artifact, height: heightState.projectedValue)
                    .frame(height: heightState.wrappedValue)
                    .background(.white)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.chatCard, in: shape)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Theme.hairline, lineWidth: 1).allowsHitTesting(false) }
        .overlay(alignment: .topTrailing) { if !style.island { buttons } }
        .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering } }
    }

    private var buttons: some View {
        let shown = hoverState.wrappedValue || copiedState.wrappedValue || sourceState.wrappedValue
        return HStack(spacing: 0) {
            if chart?.drawing != nil || chart == nil {
                let title = !sourceState.wrappedValue ? (chart == nil ? T("Show Code", table: "App") : T("Show Table", table: "App"))
                    : T("Show Picture", table: "App")
                button(sourceState.wrappedValue ? "eye" : chart == nil ? "chevron.left.forwardslash.chevron.right" : "tablecells", title) {
                    sourceState.wrappedValue.toggle()
                }
            }
            button(copiedState.wrappedValue ? "checkmark" : "doc.on.doc", T("Copy", table: "App")) {
                CopyButton.copy(chart.map(Self.tabbed) ?? artifact.source, flag: copiedState)
            }
            button("square.and.arrow.down", T("Save…", table: "App"), action: save)
        }
        .glass(Radius.row, interactive: true)
        .padding(Space.s)
        .opacity(shown ? 1 : 0)
    }

    private func button(_ symbol: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(Typo.caption.weight(.medium)).foregroundStyle(Theme.ink2)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 28, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(title).accessibilityLabel(title)
    }

    // MARK: The numbers

    private func table(_ chart: ChartSpec) -> some View {
        // Every cell is laid out at once: a long table shows its beginning, Copy and Save have all of it.
        let shown = max(20, 1000 / (chart.series.count + 1)), more = chart.labels.count - shown
        let text = Self.cells(chart, rows: shown)
        return ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: Space.m) {
                MarkdownTable(header: text[0].map { AttributedString($0) }, rows: text.dropFirst().map { $0.map { AttributedString($0) } },
                              numeric: text[0].indices.map { $0 > 0 }, font: style.cell)
                if more > 0 { Text(T("%lld more rows – Copy has them all", table: "App", more)).font(Typo.footnote).foregroundStyle(Theme.ink3) }
            }
        }
        .frame(maxHeight: 400).fixedSize(horizontal: false, vertical: true)
    }

    private static func cells(_ chart: ChartSpec, rows: Int = .max) -> [[String]] {
        let head = [""] + chart.series.enumerated().map { index, row in
            row.name.isEmpty ? (chart.series.count == 1 ? T("Value", table: "App") : T("Series %lld", table: "App", index + 1)) : row.name
        }
        return [head] + chart.labels.indices.prefix(rows).map { index in
            [chart.labels[index]] + chart.series.map { $0.values[index].map { ArtifactChart.number($0, in: chart) } ?? "–" }
        }
    }

    /// Copied as a spreadsheet takes it.
    private static func tabbed(_ chart: ChartSpec) -> String { cells(chart).map { $0.joined(separator: "\t") }.joined(separator: "\n") }

    // MARK: Save

    private func save() {
        // A chart too large for a picture saves its numbers.
        let numbers = chart.flatMap { $0.drawing == nil ? Self.tabbed($0) : nil }
        let type: UTType = numbers != nil ? .tabSeparatedText : artifact.kind == .chart ? .png : artifact.kind == .svg ? .svg : .html
        let title = (chart?.title ?? "").components(separatedBy: CharacterSet(charactersIn: "/:\n")).joined(separator: "-")
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = title.isEmpty ? T("Picture", table: "App") : String(title.prefix(80))
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            guard let data = numbers.map({ Data($0.utf8) }) ?? (chart == nil ? Data(ArtifactPage.file(artifact).utf8) : png()) else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: url, options: .atomic)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    /// The chart as a picture for a document or an email: always light, twice the size of the screen.
    func png() -> Data? {
        guard let chart, let drawing = chart.drawing else { return nil }
        let picture = VStack(alignment: .leading, spacing: Space.xl) {
            if !chart.title.isEmpty { Text(chart.title).font(Typo.headline).foregroundStyle(Theme.ink) }
            ArtifactChart(spec: chart, drawing: drawing)
        }
        .padding(Space.x3).frame(width: 720).background(.white).environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: picture)
        renderer.scale = 2
        var image: CGImage?
        (NSAppearance(named: .aqua) ?? NSApp.effectiveAppearance).performAsCurrentDrawingAppearance { image = renderer.cgImage }
        return image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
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
