import AppKit
import PDFKit
import PippaCore
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// One artifact or a whole answer on its way out of Pippa: as a file, on paper or to another app. Charts and drawings go
/// as pictures, always on a light ground; tables stay tables. Nothing is fetched for it: drawings are painted by the
/// same shut web view that shows them (`ArtifactWebView.Page`).
@MainActor
struct ArtifactExport {
    /// `drawing`: one that cannot be made safe as a file of its own (`ArtifactPage.file(svg:)`), so it leaves as a picture.
    enum Kind { case answer, chart, numbers, svg, drawing, html, table, draft }

    static func kind(_ artifact: Artifact, _ chart: ChartSpec?) -> Kind {
        if let chart { return chart.drawing == nil ? .numbers : .chart }
        guard artifact.kind == .svg else { return .html }
        if let known = files.object(forKey: artifact.source as NSString) { return known.boolValue ? .svg : .drawing }
        let isFile = ArtifactPage.file(svg: artifact) != nil
        files.setObject(NSNumber(value: isFile), forKey: artifact.source as NSString)
        return isFile ? .svg : .drawing
    }
    private static let files: NSCache<NSString, NSNumber> = { let cache = NSCache<NSString, NSNumber>(); cache.countLimit = 100; return cache }()

    enum Format: Hashable {
        case pdf, word, picture, excel, csv, svg, html

        var type: UTType {
            switch self {
            case .pdf: .pdf
            case .word: UTType("org.openxmlformats.wordprocessingml.document") ?? .data
            case .picture: .png
            case .excel: UTType("org.openxmlformats.spreadsheetml.sheet") ?? .data
            case .csv: .commaSeparatedText
            case .svg: .svg
            case .html: .html
            }
        }

        var fileExtension: String {
            switch self {
            case .pdf: "pdf"; case .word: "docx"; case .picture: "png"; case .excel: "xlsx"; case .csv: "csv"; case .svg: "svg"; case .html: "html"
            }
        }

        var menuTitle: String {
            switch self {
            case .pdf: T("PDF…", table: "Artifacts")
            case .word: T("Word…", table: "Artifacts")
            case .picture: T("Picture…", table: "Artifacts")
            case .excel: T("Excel…", table: "Artifacts")
            case .csv: T("CSV…", table: "Artifacts")
            case .svg: T("SVG File…", table: "Artifacts")
            case .html: T("Web Page…", table: "Artifacts")
            }
        }
    }

    enum Failure: LocalizedError {
        case picture, tooLong, file
        var errorDescription: String? {
            switch self {
            case .picture: T("The picture couldn’t be made. Please try again.", table: "Artifacts")
            case .file: T("This can’t be saved in that format. Please choose PDF or Picture.", table: "Artifacts")
            case .tooLong: T("This is too long for one picture. Please choose PDF.", table: "Artifacts")
            }
        }
    }

    let kind: Kind
    var title: String
    private var blocks: [MarkdownBlock]
    private var table: DocumentTable?
    /// How the numbers in it are written.
    private var decimalComma: Bool? = CellValue.regionUsesDecimalComma
    private var artifact: Artifact?

    static func formats(_ kind: Kind) -> [Format] {
        switch kind {
        case .answer, .draft: [.pdf, .word, .picture]
        case .chart: [.picture, .pdf, .word, .excel, .csv]
        case .numbers, .table: [.excel, .csv, .pdf, .word, .picture]
        case .svg: [.picture, .pdf, .word, .svg]
        case .drawing: [.picture, .pdf, .word]
        case .html: [.picture, .pdf, .word, .html]
        }
    }

    /// The whole answer.
    init(answer message: ChatMessage, title: String) {
        kind = .answer
        self.title = title
        blocks = MarkdownBlock.parse(message.text)
    }

    /// `sort`: a table leaves in the order it is looked at.
    init(table: RenderedTable, sort: LiveTable.Sort?, title: String) {
        kind = .table
        self.title = title
        let order = table.order(sort)
        decimalComma = table.decimalComma
        blocks = [.table(table.source.header, order.map { table.source.rows[$0] })]
        self.table = table.live.sorted(sort)
    }

    init(draft: DraftEdit) {
        kind = .draft
        title = draft.subject.isEmpty ? T("Draft", table: "Artifacts") : draft.subject
        blocks = [.artifact(Artifact(kind: .draft, source: draft.written, complete: true))]
        text = draft.text.body
    }
    /// A draft goes to other apps as text, not as a file.
    private var text: String?

    init(picture artifact: Artifact, chart: ChartSpec?, title: String) {
        self.title = title
        self.artifact = artifact
        blocks = [.artifact(artifact)]
        kind = Self.kind(artifact, chart)
        if let chart {
            table = ChartNumbers.table(chart)
            decimalComma = ArtifactChart.writesDecimalComma
        }
    }

    // MARK: Data

    func data(_ format: Format) async throws -> Data {
        switch format {
        case .svg, .html:
            guard let artifact, let file = artifact.kind == .svg ? ArtifactPage.file(svg: artifact) : try await ArtifactPrinter.page(artifact) else { throw Failure.file }
            return Data(file.utf8)
        case .excel, .csv: return try DocumentExport.data(tables: table.map { [$0] } ?? [], format: format == .csv ? .csv : .xlsx, decimalComma: decimalComma)
        case .picture:
            // One drawing is its own picture; everything else is a sheet with it on.
            if let artifact, kind != .numbers { return try await Self.picture(artifact, slicing: false).first?.png ?? { throw Failure.picture }() }
            let (blocks, pictures) = try await printed()
            guard let data = try DocumentExport.picture(blocks: blocks, pictures: pictures) else { throw Failure.tooLong }
            return data
        case .pdf, .word:
            let (blocks, pictures) = try await printed()
            return try DocumentExport.data(blocks: blocks, pictures: pictures, format: format == .pdf ? .pdf : .docx, title: title)
        }
    }

    /// The blocks with every drawing made; a chart with too many numbers to draw is its table.
    private func printed() async throws -> ([MarkdownBlock], [Int: [DocumentPicture]]) {
        var blocks = blocks, pictures: [Int: [DocumentPicture]] = [:]
        for (index, block) in blocks.enumerated() {
            guard case .artifact(let artifact) = block, artifact.kind != .draft, artifact.complete else { continue }
            if artifact.kind == .chart {
                // Numbers that do not add up stand there as they came, as in the chat.
                guard let chart = ChartSpec(json: artifact.source) else { continue }
                if chart.drawing == nil {
                    let table = ChartNumbers.table(chart)
                    blocks[index] = .table(table.header, table.rows)
                    continue
                }
            }
            pictures[index] = try await Self.picture(artifact, slicing: true)
        }
        return (blocks, pictures)
    }

    static func picture(_ artifact: Artifact, slicing: Bool) async throws -> [DocumentPicture] {
        if artifact.kind == .chart {
            guard let chart = ChartSpec(json: artifact.source), let picture = ChartNumbers.picture(chart) else { throw Failure.picture }
            return [picture]
        }
        return try await ArtifactPrinter.pictures(artifact, slicing: slicing)
    }

    // MARK: Out

    private var fileName: String {
        let name = title.components(separatedBy: CharacterSet(charactersIn: "/:\n\r\t")).joined(separator: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: " .-"))
        return name.isEmpty ? "Pippa" : String(name.prefix(80))
    }

    /// Asks where, then writes there.
    func save(as format: Format) async {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.type]
        panel.nameFieldStringValue = fileName
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try await data(format).write(to: url, options: .atomic) } catch { Self.say(error) }
    }

    func print(in window: NSWindow?) async {
        do {
            guard let document = PDFDocument(data: try await data(.pdf)),
                  let operation = document.printOperation(for: .shared, scalingMode: .pageScaleDownToFit, autoRotate: true) else { throw Failure.picture }
            operation.jobTitle = title
            if let window { operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil) } else { operation.run() }
        } catch { Self.say(error) }
    }

    /// The system's Share menu, at `view`.
    func share(from view: NSView) async {
        do {
            let item: Any = if let text { text } else { try await Self.sharedFile(data(sharedFormat), name: fileName + "." + sharedFormat.fileExtension) }
            guard view.window != nil else { return }
            NSSharingServicePicker(items: [item]).show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
        } catch { Self.say(error) }
    }

    var sharedFormat: Format { [.chart, .svg, .drawing, .html].contains(kind) ? .picture : .pdf }

    private static let shareFolder = FileManager.default.temporaryDirectory.appendingPathComponent("Pippa-Share", isDirectory: true)
    private static var cleansUp = false

    /// Another app reads the file after the menu closed, so it stays until the next one is shared or Pippa quits.
    static func sharedFile(_ data: Data, name: String) throws -> URL {
        if !cleansUp {
            cleansUp = true
            NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { removeSharedFiles() }
            }
        }
        removeSharedFiles()
        let folder = shareFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = folder.appendingPathComponent(name)
        try data.write(to: url, options: .atomic)
        return url
    }

    static func removeSharedFiles() { try? FileManager.default.removeItem(at: shareFolder) }

    private static func say(_ error: any Error) { NSAlert(error: error).runModal() }
}

/// A chart's numbers as a table and its picture for a document.
@MainActor
enum ChartNumbers {
    static func table(_ chart: ChartSpec) -> DocumentTable {
        let head = [""] + chart.series.enumerated().map { index, row in
            row.name.isEmpty ? (chart.series.count == 1 ? T("Value", table: "App") : T("Series %lld", table: "App", index + 1)) : row.name
        }
        return DocumentTable(title: chart.title.isEmpty ? nil : chart.title, header: head, rows: chart.labels.indices.map { index in
            [chart.labels[index]] + chart.series.map { $0.values[index].map { ArtifactChart.number($0, in: chart) } ?? "–" }
        })
    }

    /// Always light, twice the size of the screen.
    static func picture(_ chart: ChartSpec) -> DocumentPicture? {
        guard let drawing = chart.drawing else { return nil }
        let picture = VStack(alignment: .leading, spacing: Space.xl) {
            if !chart.title.isEmpty { Text(chart.title).font(Typo.headline).foregroundStyle(Theme.ink) }
            ArtifactChart(spec: chart, drawing: drawing)
        }
        .padding(Space.x3).frame(width: 720).background(.white).environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: picture)
        renderer.scale = 2
        var image: CGImage?
        (NSAppearance(named: .aqua) ?? NSApp.effectiveAppearance).performAsCurrentDrawingAppearance { image = renderer.cgImage }
        guard let image, let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return nil }
        return DocumentPicture(png: png, width: Double(image.width) / 2, height: Double(image.height) / 2, alt: chart.title.isEmpty ? T("Chart", table: "Artifacts") : chart.title)
    }
}

/// Paints a drawing or page for a document: the web view of the chat, out of sight, with the same blocks on scripts and
/// addresses and always on its light ground.
@MainActor
enum ArtifactPrinter {
    static let width: CGFloat = 720
    /// About one page of a document; a taller page is cut where nothing stands.
    private static let slice: CGFloat = 1000
    private static let tallest: CGFloat = 12_000

    static func pictures(_ artifact: Artifact, slicing: Bool) async throws -> [DocumentPicture] {
        let press = try await Press(artifact)
        defer { press.close() }
        let page = press.page
        let height = min(max(page.contentHeight.rounded(.up), 40), tallest)
        if !slicing, page.contentHeight > tallest { throw ArtifactExport.Failure.tooLong }
        page.setFrameSize(NSSize(width: width, height: height))
        let configuration = WKPDFConfiguration()
        configuration.rect = CGRect(x: 0, y: 0, width: width, height: height)
        let data = try await page.pdf(configuration: configuration)
        guard let sheet = CGDataProvider(data: data as CFData).flatMap({ CGPDFDocument($0) })?.page(at: 1) else { throw ArtifactExport.Failure.picture }
        let name = AnswerArtifact.all(in: [.artifact(artifact)]).first.map(ArtifactLibrary.title) ?? ""
        let cuts = slicing && height > slice * 1.1 ? cuts(sheet, height: height) : [0, height]
        return try zip(cuts, cuts.dropFirst()).map { top, bottom in
            guard let image = paint(sheet, top: top, height: bottom - top, scale: 2),
                  let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw ArtifactExport.Failure.picture }
            return DocumentPicture(png: png, width: width, height: bottom - top, alt: name)
        }
    }

    /// A page as a file of its own, written anew from what the shut web view read (`CleanMarkup`).
    static func page(_ artifact: Artifact) async throws -> String? {
        let press = try await Press(artifact)
        defer { press.close() }
        return (try? await press.page.callAsyncJavaScript(ArtifactPage.tree, arguments: [:], in: nil, contentWorld: .defaultClient) as? String).flatMap(ArtifactPage.file(tree:))
    }

    /// The page in a window nobody sees, laid out and dressed for a light ground. It holds what the page itself does not
    /// keep: its window and the guard over what it loads.
    @MainActor
    private final class Press {
        let page = ArtifactWebView.Page.make()
        private let guardian = ArtifactWebView.Coordinator()
        private let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: ArtifactPrinter.width, height: 600), styleMask: [.borderless],
                                      backing: .buffered, defer: false)

        init(_ artifact: Artifact) async throws {
            window.isReleasedWhenClosed = false
            page.navigationDelegate = guardian
            page.uiDelegate = guardian
            page.setFrameSize(NSSize(width: ArtifactPrinter.width, height: 600))
            window.contentView = page
            var isReady = false
            page.measured = { _ in isReady = true }
            guardian.show(ArtifactPage.html(artifact), in: page)
            let end = Date().addingTimeInterval(10)
            while !isReady, Date() < end { try await Task.sleep(for: .milliseconds(20)) }
            guard isReady else { close(); throw ArtifactExport.Failure.picture }
        }

        func close() {
            page.measured = nil
            page.stopLoading()
            window.contentView = nil
        }
    }

    private static func paint(_ sheet: CGPDFPage, top: CGFloat, height: CGFloat, scale: CGFloat) -> CGImage? {
        guard let context = CGContext(data: nil, width: Int(width * scale), height: Int((height * scale).rounded()), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: 0, y: top + height - sheet.getBoxRect(.mediaBox).height)
        context.drawPDFPage(sheet)
        return context.makeImage()
    }

    /// Where to cut a tall page: at the last row before a page is full on which nothing changes from left to right.
    private static func cuts(_ sheet: CGPDFPage, height: CGFloat) -> [CGFloat] {
        var cuts: [CGFloat] = [0]
        while let last = cuts.last, height - last > slice * 1.1 {
            guard let image = paint(sheet, top: last, height: slice, scale: 1), let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { break }
            func isBlank(_ row: Int) -> Bool {
                let start = bytes + row * image.bytesPerRow
                return (1..<image.width).allSatisfy { x in (0..<3).allSatisfy { abs(Int(start[x * 4 + $0]) - Int(start[$0])) < 3 } }
            }
            let found = stride(from: Int(slice) - 1, to: Int(slice / 2), by: -1).first(where: isBlank)
            cuts.append(last + CGFloat(found ?? Int(slice)))
        }
        return cuts + [height]
    }
}

/// The formats this can leave in, Print and Share.
struct ArtifactExportButton: View {
    var kind: ArtifactExport.Kind
    /// Only the symbol.
    var compact = true
    var make: () -> ArtifactExport
    private let busyState = State(initialValue: false)
    private let hoverState = State(initialValue: false)
    private let anchorState = State(initialValue: Anchor())

    @MainActor final class Anchor { weak var view: NSView? }

    var body: some View {
        Menu {
            Section(T("Save as", table: "Artifacts")) {
                ForEach(ArtifactExport.formats(kind), id: \.self) { format in
                    Button(format.menuTitle) { run { await $0.save(as: format) } }
                }
            }
            Divider()
            Button(T("Print…", table: "Artifacts"), systemImage: "printer") { run { await $0.print(in: anchorState.wrappedValue.view?.window) } }
            Button(T("Share…", table: "Artifacts"), systemImage: "square.and.arrow.up") {
                run { if let view = anchorState.wrappedValue.view { await $0.share(from: view) } }
            }
        } label: {
            HStack(spacing: Space.xs) {
                if busyState.wrappedValue { SpinRing(size: 11) } else { Image(systemName: "square.and.arrow.up").font(Typo.caption.weight(.medium)) }
                if !compact { Text(T("Export", table: "Artifacts")) }
            }
            .font(Typo.footnote)
            .foregroundStyle(hoverState.wrappedValue ? Theme.ink2 : Theme.ink3)
            .padding(.horizontal, compact ? 0 : 7)
            .frame(minWidth: 24, minHeight: 24)
            .background(hoverState.wrappedValue ? Theme.rowHover : .clear, in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
            .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .fixedSize()
        .disabled(busyState.wrappedValue)
        .background(AnchorView(anchor: anchorState.wrappedValue))
        .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering } }
        .help(T("Export", table: "Artifacts"))
        .accessibilityLabel(T("Export", table: "Artifacts"))
    }

    private func run(_ action: @escaping @MainActor (ArtifactExport) async -> Void) {
        let export = make()
        busyState.wrappedValue = true
        Task {
            await action(export)
            busyState.wrappedValue = false
        }
    }

    private struct AnchorView: NSViewRepresentable {
        var anchor: Anchor
        func makeNSView(context: Context) -> NSView { let view = NSView(); anchor.view = view; return view }
        func updateNSView(_ view: NSView, context: Context) { anchor.view = view }
    }
}
