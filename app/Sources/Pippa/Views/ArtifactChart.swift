import Charts
import PippaCore
import SwiftUI

/// A chart from an answer, drawn with Swift Charts. Values under the pointer show in a small label; every number is
/// also in the table behind the card's table button.
struct ArtifactChart: View {
    var spec: ChartSpec
    var drawing: ChartSpec.Kind
    var island = false
    /// The room it has, in the panel; in an answer it is as wide as the text and of one height.
    var room: CGSize?
    private let hoverState = State<Int?>(initialValue: nil)
    /// The width it was given: in a narrow window an answer's chart has less than the usual column.
    private let widthState = State<CGFloat?>(initialValue: nil)

    /// Fixed order, checked for colour blindness between neighbours on Pippa's card surfaces, light and dark.
    static let colors: [Color] = [
        (0x257DE0, 0x338CED), (0xF47230, 0xE76624), (0x00B894, 0x00A888), (0xF2A600, 0xD28E05),
        (0xEE7FAC, 0xE24D8B), (0x008A17, 0x0AAC23), (0x6A4CE2, 0x9887EF), (0xEC4647, 0xEB6263),
    ].map { Theme.dynamic(light: Theme.hex($0.0), dark: Theme.hex($0.1)) }

    private static var locale: Locale { Locale(identifier: Bundle.module.preferredLocalizations.first ?? "en") }
    static var writesDecimalComma: Bool { locale.decimalSeparator == "," }

    static func number(_ value: Double, in spec: ChartSpec) -> String {
        let text = value.formatted(.number.precision(.fractionLength(spec.decimals)).locale(locale))
        return spec.unit.isEmpty ? text : text + "\u{00A0}" + spec.unit
    }

    /// Axis numbers: short ("12K") only when the values spread far enough that no two ticks read the same.
    private var tick: (Double) -> String {
        let all = spec.series.flatMap(\.values).compactMap { $0 }
        let largest = all.map(abs).max() ?? 0
        let low = drawing == .line ? all.min() ?? 0 : min(0, all.min() ?? 0)
        let spread = (drawing == .line ? all.max() ?? 0 : max(0, all.max() ?? 0)) - low
        // One value throughout: its own size decides.
        let scale = spread > 0 ? spread : largest
        if largest >= 10_000, spread >= largest / 10 {
            return { $0.formatted(.number.notation(.compactName).precision(.fractionLength(0...2)).locale(Self.locale)) }
        }
        let digits = scale > 0 && scale < 1 ? min(8, 2 + Int(-log10(scale).rounded(.down))) : 2
        return { $0.formatted(.number.precision(.fractionLength(0...digits)).locale(Self.locale)) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            if drawing == .pie { pie } else {
                if spec.series.count > 1 { legend }
                if drawing == .bar && lyingBars { bars(lying: true) } else if drawing == .bar { bars(lying: false) } else { lines }
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { widthState.wrappedValue = $0 }
        .accessibilityElement(children: .contain)
    }

    private var legend: some View {
        FlowRow(spacing: Space.l, maxItemWidth: 220) {
            ForEach(spec.series.indices, id: \.self) { index in
                HStack(spacing: Space.s) {
                    Circle().fill(Self.colors[index]).frame(width: 8, height: 8)
                    Text(name(index)).font(Typo.footnote).foregroundStyle(Theme.ink2).lineLimit(1)
                }
            }
        }
    }

    private func name(_ index: Int) -> String {
        spec.series[index].name.isEmpty ? T("Series %lld", table: "App", index + 1) : spec.series[index].name
    }

    // MARK: Bars

    /// Long or many names need a line each: the bars lie down.
    private var lyingBars: Bool {
        let letters = Int(width / 8.6)
        return spec.labels.reduce(0) { $0 + max($1.count, 3) } > letters || spec.labels.count > 16
            || spec.labels.count * spec.series.count > (island ? 24 : letters * 2 / 3)
    }

    private var width: CGFloat { room?.width ?? widthState.wrappedValue ?? (island ? 280 : 620) }
    private var height: CGFloat { room.map { max(200, $0.height - (spec.series.count > 1 ? 32 : 0)) } ?? (island ? 160 : 240) }

    private func bars(lying: Bool) -> some View {
        let several = spec.series.count > 1
        // A single row of a few bars carries its values; otherwise the axis and the pointer do.
        let labelled = !several && spec.labels.count <= 12
        // Given more height, lying bars grow with it, up to twice as thick.
        let least: CGFloat = several ? 10 : 20, count = CGFloat(spec.series.count)
        let given = room.map { (($0.height - 40) / CGFloat(spec.labels.count) - 10) / count - 2 } ?? least
        let thickness = min(max(least, given), least * 2)
        let row = count * (thickness + 2) + 10
        // At most 32 points (56 in the panel), less when many stand side by side.
        let upright = min(room == nil ? 32 : 56, (width - (labelled ? 0 : 40)) / CGFloat(spec.labels.count * spec.series.count) * 0.7)
        // Bars of one label touch but for a small gap, whatever room the label has.
        let group = CGFloat(spec.series.count) * (upright + 2)
        let all = spec.series.flatMap(\.values).compactMap { $0 }
        // The bars use the whole width; the padding is for the numbers at their ends.
        let low = min(0, all.min() ?? 0), high = max(0, all.max() ?? 0)
        return Chart {
            ForEach(spec.labels.indices, id: \.self) { index in
                ForEach(spec.series.indices, id: \.self) { series in
                    // A missing number keeps its place, empty: without a mark the label would vanish and the order change.
                    if let given = Optional(spec.series[series].values[index]) {
                        let value = given ?? 0
                        let number = PlottableValue.value("Value", value), place = PlottableValue.value("Label", String(index))
                        let beside = PlottableValue.value("Series", String(series))
                        (lying ? BarMark(x: number, y: place, height: .fixed(thickness))
                               : BarMark(x: place, y: number, width: .fixed(upright)))
                            .position(by: beside, axis: lying ? .vertical : .horizontal, span: lying ? .automatic : .fixed(group))
                            .foregroundStyle(Self.colors[series])
                            .clipShape(Self.barShape(lying: lying, negative: value < 0))
                            .opacity(hoverState.wrappedValue.map { $0 == index } ?? true ? 1 : 0.45)
                            .annotation(position: lying ? (value < 0 ? .leading : .trailing) : (value < 0 ? .bottom : .top), spacing: 4) {
                                if labelled, given != nil {
                                    Text(Self.number(value, in: spec)).font(Typo.caption).foregroundStyle(Theme.ink2).monospacedDigit()
                                }
                            }
                            .accessibilityLabel(several ? "\(spec.labels[index]), \(name(series))" : spec.labels[index])
                            .accessibilityValue(Self.number(value, in: spec))
                            .accessibilityHidden(given == nil)
                    }
                }
            }
        }
        .modifier(BarScale(domain: lying && high > low ? low...high : nil, room: labelled ? (low: low < 0 ? 70 : 0, high: 70) : (0, 8)))
        .modifier(BarAxes(lying: lying, labels: spec.labels, showsValues: !labelled, tick: tick))
        .chartOverlay { proxy in
            pointer(proxy) { point in
                (lying ? proxy.value(atY: point.y, as: String.self) : proxy.value(atX: point.x, as: String.self)).flatMap(Int.init)
            }
        }
        .frame(height: lying ? CGFloat(spec.labels.count) * row + (labelled ? 8 : 28) : height)
        .overlay(alignment: readoutSide) { if !labelled { readout } }
    }

    /// Round at the end of the value, square where the bar starts.
    private static func barShape(lying: Bool, negative: Bool) -> UnevenRoundedRectangle {
        let top: CGFloat = !lying && !negative ? 4 : 0, bottom: CGFloat = !lying && negative ? 4 : 0
        let right: CGFloat = lying && !negative ? 4 : 0, left: CGFloat = lying && negative ? 4 : 0
        return UnevenRoundedRectangle(topLeadingRadius: max(top, left), bottomLeadingRadius: max(bottom, left),
                                      bottomTrailingRadius: max(bottom, right), topTrailingRadius: max(top, right))
    }

    // MARK: Lines

    private struct Run: Identifiable { var id: String; var series: Int; var points: [(index: Int, value: Double)] }

    /// Every series in stretches without gaps: a missing number interrupts the line.
    private var runs: [Run] {
        spec.series.indices.flatMap { series -> [Run] in
            var runs: [Run] = [], points: [(index: Int, value: Double)] = []
            func close() { if !points.isEmpty { runs.append(Run(id: "\(series)-\(runs.count)", series: series, points: points)); points = [] } }
            for (index, value) in spec.series[series].values.enumerated() {
                if let value { points.append((index, value)) } else { close() }
            }
            close()
            return runs
        }
    }

    private var lines: some View {
        let few = spec.labels.count <= 12
        return Chart {
            if let hovered = hoverState.wrappedValue {
                RuleMark(x: .value("Label", hovered)).foregroundStyle(Theme.fill3).lineStyle(StrokeStyle(lineWidth: 1))
            }
            ForEach(runs) { run in
                ForEach(run.points, id: \.index) { point in
                    if drawing == .area {
                        AreaMark(x: .value("Label", point.index), y: .value("Value", point.value), series: .value("Series", run.id),
                                 stacking: .unstacked)
                            .foregroundStyle(Self.colors[run.series].opacity(0.12))
                            .accessibilityHidden(true)
                    }
                    LineMark(x: .value("Label", point.index), y: .value("Value", point.value), series: .value("Series", run.id))
                        .foregroundStyle(Self.colors[run.series])
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                        .accessibilityLabel("\(spec.labels[point.index]), \(name(run.series))")
                        .accessibilityValue(Self.number(point.value, in: spec))
                    if few || run.points.count == 1 || hoverState.wrappedValue == point.index {
                        PointMark(x: .value("Label", point.index), y: .value("Value", point.value))
                            .foregroundStyle(Self.colors[run.series])
                            .symbolSize(50)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .chartXScale(domain: 0...(spec.labels.count - 1), range: .plotDimension(padding: 16))
        .chartYScale(domain: .automatic(includesZero: drawing == .area))
        .chartXAxis {
            AxisMarks(values: ticks) { mark in
                AxisValueLabel(anchor: .top) {
                    if let index = mark.as(Int.self), spec.labels.indices.contains(index) { axisText(spec.labels[index]) }
                }
            }
        }
        .chartYAxis { valueAxis(tick: tick) }
        .chartOverlay { proxy in
            pointer(proxy) { point in
                proxy.value(atX: point.x, as: Double.self).map { min(max(Int($0.rounded()), 0), spec.labels.count - 1) }
            }
        }
        .frame(height: height)
        .overlay(alignment: readoutSide) { readout }
    }

    /// As many labels as fit side by side, evenly spaced from the first.
    private var ticks: [Int] {
        let longest = CGFloat(min(spec.labels.map(\.count).max() ?? 1, 18)) * 6.5 + 14
        let room = max(2, Int((island ? width : width - 20) / longest))
        return Array(stride(from: 0, to: spec.labels.count, by: max(1, Int((Double(spec.labels.count) / Double(room)).rounded(.up)))))
    }

    // MARK: Shares

    /// The ring with its legend, which has every value and share: nothing to look up with the pointer.
    private var pie: some View {
        let values = spec.series[0].values.map { $0 ?? 0 }
        let sum = values.reduce(0, +)
        // Beside the ring where there is room, else below it.
        let stacked = !island && width < (room == nil ? 340 : 440)
        let ring = room.map { min(stacked ? $0.width * 0.7 : $0.width * 0.45, max(170, $0.height), 340) } ?? (island ? 110 : 170)
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.x3)) : AnyLayout(HStackLayout(spacing: Space.x3))
        return layout {
            Chart(values.indices, id: \.self) { index in
                SectorMark(angle: .value("Value", values[index]), innerRadius: .ratio(0.6), angularInset: 1)
                    .cornerRadius(3)
                    .foregroundStyle(Self.colors[index])
                    .accessibilityLabel(spec.labels[index])
                    .accessibilityValue(Self.number(values[index], in: spec))
            }
            .frame(width: ring, height: ring)
            Grid(alignment: .leading, horizontalSpacing: Space.l, verticalSpacing: Space.m) {
                ForEach(values.indices, id: \.self) { index in
                    GridRow {
                        HStack(spacing: Space.s) {
                            Circle().fill(Self.colors[index]).frame(width: 8, height: 8)
                            Text(spec.labels[index]).foregroundStyle(Theme.ink).lineLimit(2)
                        }
                        // The share only where the values are not shares already.
                        Text(Self.number(values[index], in: spec)).foregroundStyle(Theme.ink2).gridColumnAlignment(.trailing)
                        if spec.unit != "%" && !island {
                            Text((values[index] / sum).formatted(.percent.precision(.fractionLength(0)).locale(Self.locale)))
                                .foregroundStyle(Theme.ink3).gridColumnAlignment(.trailing)
                        }
                    }
                }
            }
            .font(island ? Typo.footnote : Typo.callout).monospacedDigit()
            if !stacked { Spacer(minLength: 0) }
        }
    }

    // MARK: Pointer

    private func pointer(_ proxy: ChartProxy, index: @escaping (CGPoint) -> Int?) -> some View {
        GeometryReader { geometry in
            Color.clear.contentShape(Rectangle()).onContinuousHover { phase in
                var hovered: Int?
                if case .active(let location) = phase, let plot = proxy.plotFrame.map({ geometry[$0] }), plot.contains(location) {
                    hovered = index(CGPoint(x: location.x - plot.minX, y: location.y - plot.minY))
                }
                if hovered != hoverState.wrappedValue { hoverState.wrappedValue = hovered }
            }
        }
    }

    /// Away from the pointer; beside lying bars above or below it, because their names stand on the left.
    private var readoutSide: Alignment {
        let early = (hoverState.wrappedValue ?? 0) * 2 < spec.labels.count
        if drawing == .bar && lyingBars { return early ? .bottomTrailing : .topTrailing }
        return early ? .topTrailing : .topLeading
    }

    /// What the pointer is on: the label and each series' number.
    @ViewBuilder private var readout: some View {
        if let index = hoverState.wrappedValue, spec.labels.indices.contains(index) {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(spec.labels[index]).foregroundStyle(Theme.ink2)
                ForEach(spec.series.indices, id: \.self) { series in
                    HStack(spacing: Space.s) {
                        if spec.series.count > 1 {
                            Circle().fill(Self.colors[series]).frame(width: 7, height: 7)
                            Text(name(series)).foregroundStyle(Theme.ink2).lineLimit(1)
                        }
                        Text(spec.series[series].values[index].map { Self.number($0, in: spec) } ?? "–")
                            .foregroundStyle(Theme.ink).fontWeight(.medium).monospacedDigit()
                    }
                }
            }
            .font(Typo.caption)
            .padding(.horizontal, Space.ml).padding(.vertical, Space.m)
            .raised(Radius.control)
            .frame(maxWidth: 260, alignment: readoutSide == .topLeading ? .leading : .trailing)
            // Clear of the axis numbers, and of the card's buttons when no title or legend stands above the plot.
            .padding(.leading, readoutSide == .topLeading ? 48 : 0)
            .padding(.top, spec.title.isEmpty && spec.series.count == 1 ? 28 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

private func axisText(_ text: String) -> some View {
    Text(text).font(Typo.caption).foregroundStyle(Theme.ink3).lineLimit(1).truncationMode(.tail).frame(maxWidth: 150)
}

private func valueAxis(tick: @escaping (Double) -> String) -> some AxisContent {
    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { mark in
        AxisGridLine(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(Theme.hair)
        AxisValueLabel { if let value = mark.as(Double.self) { axisText(tick(value)).monospacedDigit() } }
    }
}

/// Lying bars from the smallest to the largest value, with room at both ends.
private struct BarScale: ViewModifier {
    var domain: ClosedRange<Double>?
    var room: (low: CGFloat, high: CGFloat)

    func body(content: Content) -> some View {
        if let domain {
            content.chartXScale(domain: domain, range: .plotDimension(startPadding: room.low, endPadding: room.high))
        } else {
            content
        }
    }
}

/// Names on one axis, round numbers with hairlines on the other (left out when every bar carries its value).
private struct BarAxes: ViewModifier {
    var lying: Bool
    var labels: [String]
    var showsValues: Bool
    var tick: (Double) -> String

    func body(content: Content) -> some View {
        if lying {
            content.chartYAxis { names(.leading) }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { mark in
                        if showsValues {
                            AxisGridLine(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(Theme.hair)
                            AxisValueLabel { if let value = mark.as(Double.self) { axisText(tick(value)).monospacedDigit() } }
                        }
                    }
                }
        } else {
            content.chartXAxis { names(.bottom) }.chartYAxis { if showsValues { valueAxis(tick: tick) } }
        }
    }

    private func names(_ position: AxisMarkPosition) -> some AxisContent {
        AxisMarks(preset: .aligned, position: position) { mark in
            AxisValueLabel {
                if let index = mark.as(String.self).flatMap(Int.init), labels.indices.contains(index) {
                    // Under standing bars the names are short enough to show whole.
                    axisText(labels[index]).fixedSize(horizontal: !lying, vertical: false)
                }
            }
        }
    }
}
