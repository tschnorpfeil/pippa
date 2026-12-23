import Foundation

/// Something the answer shows instead of describing it: a fenced block marked `chart`, `svg`, `html`
/// or `draft` (`DraftText`).
public struct Artifact: Equatable, Sendable {
    public enum Kind: String, Sendable { case chart, svg, html, draft }

    public var kind: Kind
    public var source: String
    /// The closing fence is there. While the answer streams in, the last one is not complete yet.
    public var complete: Bool

    public init(kind: Kind, source: String, complete: Bool) {
        self.kind = kind; self.source = source; self.complete = complete
    }

    /// The kind a fence line ("```chart", "```HTML title") asks for; `nil` for ordinary code.
    static func kind(fence line: Substring) -> Kind? {
        let info = line.drop { $0 == "`" }.drop { $0 == " " }
        return Kind(rawValue: info.prefix { $0.isLetter }.lowercased())
    }
}

/// A chart as the model writes it: labels and one or more rows of numbers, as JSON. Anything that does not add up
/// (a row with more or fewer values than labels) is refused, so a number never stands under the wrong label.
public struct ChartSpec: Equatable, Sendable {
    public enum Kind: String, Sendable { case bar, line, area, pie }

    public struct Series: Equatable, Sendable {
        public var name: String
        /// `nil` where the answer has no number: a gap, never a zero.
        public var values: [Double?]
        public init(name: String, values: [Double?]) { self.name = name; self.values = values }
    }

    public var kind: Kind
    public var title: String
    public var unit: String
    public var labels: [String]
    public var series: [Series]
    /// Digits after the decimal point, the same for every number of the chart; money has two or none.
    public let decimals: Int

    public static let maxSeries = 8, maxBars = 40, maxPoints = 1000, maxSlices = 6

    public init?(json: String) {
        guard let raw = try? JSONDecoder().decode(Raw.self, from: Data(json.utf8)),
              let kind = Kind(rawValue: raw.type.lowercased()) else { return nil }
        let labels = raw.labels.map(\.text)
        let rows = raw.series ?? raw.values.map { [Raw.Row(name: nil, values: $0)] } ?? []
        guard !labels.isEmpty, labels.count <= Self.maxPoints, !rows.isEmpty, rows.count <= 20,
              rows.allSatisfy({ $0.values.count == labels.count }),
              rows.contains(where: { $0.values.contains { $0 != nil } }) else { return nil }
        self.kind = kind
        self.title = (raw.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        self.unit = (raw.unit ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        self.labels = labels
        series = rows.map { Series(name: $0.name ?? "", values: $0.values) }
        decimals = Self.decimals(series.flatMap(\.values).compactMap { $0 }, unit: unit)
    }

    /// How it is drawn. Slices only for a few shares of one whole; `nil` when a picture would be unreadable and the
    /// numbers go into a table instead.
    public var drawing: Kind? {
        guard series.count <= Self.maxSeries else { return nil }
        switch kind {
        case .pie:
            let values = series[0].values
            let whole = series.count == 1 && values.count <= Self.maxSlices && values.allSatisfy { ($0 ?? -1) >= 0 }
                && values.contains { ($0 ?? 0) > 0 }
            return whole ? .pie : labels.count <= Self.maxBars ? .bar : nil
        case .bar: return labels.count <= Self.maxBars ? .bar : nil
        // One point makes no line.
        case .line, .area: return labels.count > 1 ? kind : .bar
        }
    }

    private static func decimals(_ values: [Double], unit: String) -> Int {
        let largest = values.map(abs).max() ?? 0
        // Two digits are enough from 1 up; smaller numbers get as many as it takes to tell them apart.
        let most = largest >= 1 || largest == 0 ? 2 : min(8, 2 + Int(-log10(largest).rounded(.down)))
        let needed = (0..<most).first { digits in
            let scale = pow(10, Double(digits))
            return values.allSatisfy { abs($0 - ($0 * scale).rounded() / scale) < pow(10, -Double(most)) / 2 }
        } ?? most
        return needed == 1 && ["€", "$", "£", "EUR", "USD", "CHF", "GBP"].contains(unit) ? 2 : needed
    }

    /// The JSON, read forgivingly where the meaning is clear: years as numbers, `values` without `series`.
    private struct Raw: Decodable {
        struct Label: Decodable {
            var text: String
            init(from decoder: Decoder) throws {
                let box = try decoder.singleValueContainer()
                if let text = try? box.decode(String.self) { self.text = text }
                else if let number = try? box.decode(Int.self) { text = String(number) }
                else { text = String(try box.decode(Double.self)) }
            }
        }
        struct Row: Decodable { var name: String?; var values: [Double?] }

        var type: String
        var title: String?
        var unit: String?
        var labels: [Label]
        var series: [Row]?
        var values: [Double?]?
    }
}

/// The page an SVG drawing or HTML from an answer is shown in. The answer may carry text from an email or a website, so
/// the page gets nothing to act with: no scripts, no network, no forms, no links out. The web view that shows it blocks
/// the same things a second time.
public enum ArtifactPage {
    public static let rootID = "pippa-artifact"

    static let policy = "default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; "
        + "form-action 'none'; base-uri 'none'"

    public static func html(_ artifact: Artifact) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(policy)">
        <meta http-equiv="x-dns-prefetch-control" content="off">
        <style>
        :root { color-scheme: light; }
        body { margin: 0; background: #fff; color: #202735; font: 14px/1.5 -apple-system, system-ui, sans-serif; }
        #\(rootID) { padding: 16px; display: flow-root; overflow-wrap: break-word; }
        svg, img { max-width: 100%; height: auto; }
        #\(rootID) > svg { display: block; margin: 0 auto; }
        table { border-collapse: collapse; } th, td { padding: 6px 10px; border-bottom: 1px solid #e4e4e4; text-align: left; }
        </style></head><body><div id="\(rootID)">
        \(inert(artifact.source))
        </div></body></html>
        """
    }

    /// Tags that load, embed, redirect or run something, renamed so the parser sees unknown elements. `<link>` matters
    /// most: a content security policy does not stop its DNS lookups and early connections.
    static func inert(_ source: String) -> String {
        source.replacingOccurrences(of: #"<(/?)(?=(?:link|meta|base|script|iframe|frame|frameset|object|embed|portal)(?![a-z0-9-]))"#,
                                    with: "<$1x-", options: [.regularExpression, .caseInsensitive])
    }

    /// The drawing as a file of its own: other apps need the namespace a browser does without.
    public static func file(_ artifact: Artifact) -> String {
        guard artifact.kind == .svg, !artifact.source.contains("http://www.w3.org/2000/svg"),
              let tag = artifact.source.range(of: "<svg", options: .caseInsensitive) else { return artifact.source }
        return artifact.source.replacingCharacters(in: tag, with: #"<svg xmlns="http://www.w3.org/2000/svg""#)
    }
}
