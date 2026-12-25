import AppKit
import PDFKit
import PippaCore
import SwiftUI
import WebKit

/// What a person does with an artifact: looks at it in a dark window, zooms, exports, ticks, corrects and hands on. Through
/// the app's own views and models, with made-up data and stand-ins for the Mac's apps.
extension ArtifactChecks {
    typealias Check = (Bool, String) -> Void

    // MARK: Dark windows

    /// Drawings and pages the way models write them, and the ground each should stand on in a dark window.
    static let drawings: [(name: String, kind: Artifact.Kind, ground: String, source: String)] = {
        let text = "font-family='sans-serif' font-size='16'"
        func pixels(_ draw: (NSBitmapImageRep) -> Void) -> String {
            let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 60, pixelsHigh: 40, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                          colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            draw(bitmap)
            return "data:image/png;base64," + bitmap.representation(using: .png, properties: [:])!.base64EncodedString()
        }
        let photo = pixels { bitmap in
            for x in 0..<60 { for y in 0..<40 { bitmap.setColor(NSColor(deviceRed: CGFloat(x) / 60, green: 0.5, blue: CGFloat(y) / 40, alpha: 1), atX: x, y: y) } }
        }
        let logo = pixels { bitmap in for x in 10..<50 { for y in 18..<24 { bitmap.setColor(NSColor(deviceRed: 0, green: 0, blue: 0, alpha: 1), atX: x, y: y) } } }
        return [
            ("black lines without a background", .svg, "card",
             "<svg viewBox='0 0 400 160'><path d='M20 140 L200 20 L380 140 Z' fill='none' stroke='black' stroke-width='3'/><text x='160' y='110' \(text) fill='black'>Dach</text></svg>"),
            ("nothing coloured at all", .svg, "dark",
             "<svg viewBox='0 0 400 160'><circle cx='60' cy='80' r='40'/><text x='140' y='86' \(text)>Alles ohne Farbe</text></svg>"),
            ("text and lines in currentColor", .svg, "dark",
             "<svg viewBox='0 0 400 160' fill='none' stroke='currentColor'><rect x='10' y='10' width='380' height='140' stroke-width='2'/><text x='140' y='86' \(text) fill='currentColor' stroke='none'>Wohnzimmer</text></svg>"),
            ("a white background rectangle", .svg, "card",
             "<svg viewBox='0 0 400 160'><rect width='400' height='160' fill='#ffffff'/><text x='40' y='86' \(text) fill='#222'>Auf Weiß gezeichnet</text></svg>"),
            ("a dark background of its own", .svg, "dark",
             "<svg viewBox='0 0 400 160'><rect width='400' height='160' fill='#1e293b'/><text x='40' y='86' \(text) fill='#f8fafc'>Schon dunkel</text></svg>"),
            ("coloured boxes joined by grey arrows", .svg, "card",
             "<svg viewBox='0 0 400 160'><defs><marker id='a' markerWidth='10' markerHeight='10' refX='8' refY='3' orient='auto'><path d='M0,0 L8,3 L0,6 Z' fill='#444'/></marker></defs><rect x='10' y='50' width='130' height='60' rx='8' fill='#e8f0fe' stroke='#4285f4'/><text x='40' y='86' \(text) fill='#1a3d7c'>Start</text><line x1='140' y1='80' x2='250' y2='80' stroke='#444' stroke-width='2' marker-end='url(#a)'/><rect x='255' y='50' width='130' height='60' rx='8' fill='#e6f4ea' stroke='#34a853'/><text x='290' y='86' \(text) fill='#1e6b34'>Ziel</text></svg>"),
            ("boxes with uncoloured labels and arrows", .svg, "dark",
             "<svg viewBox='0 0 400 160'><defs><marker id='b' markerWidth='10' markerHeight='10' refX='8' refY='3' orient='auto'><path d='M0,0 L8,3 L0,6 Z'/></marker></defs><rect x='10' y='50' width='130' height='60' rx='8' fill='#ffe8b3'/><text x='40' y='86' \(text)>Hell</text><line x1='140' y1='80' x2='250' y2='80' stroke='currentColor' stroke-width='2' marker-end='url(#b)'/><rect x='255' y='50' width='130' height='60' rx='8' fill='#123a6b'/><text x='290' y='86' \(text)>Dunkel</text></svg>"),
            ("colours from a style sheet", .svg, "card",
             "<svg viewBox='0 0 400 160'><style>.t{font:16px sans-serif;fill:#333}.l{stroke:#333;stroke-width:2}</style><line class='l' x1='20' y1='120' x2='380' y2='120'/><text class='t' x='40' y='86'>Achse mit Beschriftung</text></svg>"),
            ("drawn in white for a dark page", .svg, "dark",
             "<svg viewBox='0 0 400 160'><text x='40' y='86' \(text) fill='white'>Weiß auf nichts</text><line x1='20' y1='120' x2='380' y2='120' stroke='#ddd' stroke-width='2'/></svg>"),
            ("uncoloured bars beside a key in a light box", .svg, "card",
             "<svg viewBox='0 0 400 160'><rect x='30' y='60' width='40' height='90'/><rect x='90' y='30' width='40' height='120'/><rect x='200' y='20' width='180' height='50' fill='#f4f4f4' stroke='#ccc'/><rect x='215' y='35' width='20' height='20'/><text x='245' y='51' \(text)>Umsatz</text></svg>"),
            ("a table with borders", .html, "dark",
             "<table border='1'><tr><th>Firma</th><th>Preis</th></tr><tr><td>Müller</td><td>1.240 €</td></tr></table>"),
            ("a table with light heads and grey text", .html, "card",
             "<style>table{border-collapse:collapse}td,th{border:1px solid #ddd;padding:8px;color:#444}th{background:#f2f2f2}</style><table><tr><th>Firma</th><th>Preis</th></tr><tr><td>Müller</td><td>1.240 €</td></tr></table>"),
            ("a whole page on white", .html, "card",
             "<!doctype html><html><head><style>body{background:#fff;color:#333;font-family:Arial}</style></head><body><h1>Umzug</h1><p>Alles auf einen Blick.</p></body></html>"),
            ("a photo in the text", .html, "dark",
             "<p>Das Foto von gestern:</p><img src='\(photo)' width='240' height='160'><p>Unser Balkon.</p>"),
            ("a black logo with a transparent ground", .html, "card", "<p>Das Zeichen:</p><img src='\(logo)' width='240' height='160'>"),
            ("cards on a colour gradient", .html, "dark",
             "<div style='background:linear-gradient(135deg,#1e3a8a,#312e81);color:white;padding:24px;border-radius:12px'><h2>42 Kisten</h2><p>3 Helfer</p></div><p>Stand heute</p>"),
        ]
    }()

    /// `PIPPA_ARTIFACT_PICTURES=<folder>` keeps the pictures and documents, to look at them.
    private static let pictures: URL? = {
        guard let folder = ProcessInfo.processInfo.environment["PIPPA_ARTIFACT_PICTURES"].map({ URL(fileURLWithPath: $0, isDirectory: true) }) else { return nil }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    /// A shut page off screen, in a light or a dark window, dressed and painted.
    @MainActor
    final class Bench {
        let page = ArtifactWebView.Page.make()
        private let guardian = ArtifactWebView.Coordinator()
        private let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 480, height: 320), styleMask: [.borderless], backing: .buffered, defer: false)

        init(_ artifact: Artifact, dark: Bool, zoom: ArtifactZoom? = nil) async {
            window.isReleasedWhenClosed = false
            // With the screen locked macOS never finishes a window's animation, and 64 of them stop every later list.
            window.animationBehavior = .none
            page.navigationDelegate = guardian
            page.uiDelegate = guardian
            page.dark = dark
            if let zoom { page.zooms(with: zoom, pans: artifact.kind == .svg) }
            var isReady = false
            page.measured = { _ in isReady = true }
            window.contentView = page
            window.orderFront(nil)
            guardian.show(ArtifactPage.html(artifact, large: zoom != nil), in: page)
            for _ in 0..<100 where !isReady { try? await Task.sleep(for: .milliseconds(50)) }
        }

        func picture() async -> NSBitmapImageRep? {
            let configuration = WKSnapshotConfiguration()
            configuration.afterScreenUpdates = true
            return try? await page.takeSnapshot(configuration: configuration).tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))
        }

        func read(_ script: String) async -> Any? { try? await page.callAsyncJavaScript("return \(script)", arguments: [:], in: nil, contentWorld: .defaultClient) }
        func close() { window.orderOut(nil); window.contentView = nil }
    }

    private static func light(_ colour: NSColor) -> Double {
        let c = colour.usingColorSpace(.sRGB) ?? .black
        func linear(_ v: CGFloat) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(c.redComponent) + 0.7152 * linear(c.greenComponent) + 0.0722 * linear(c.blueComponent)
    }

    /// The colour at the page's edge, and how many of its points stand out from it.
    private static func seen(_ picture: NSBitmapImageRep) -> (edge: Double, shown: Int) {
        let edge = picture.colorAt(x: 3, y: 3).map(light) ?? 0
        var shown = 0
        for x in stride(from: 0, to: picture.pixelsWide, by: 2) {
            for y in stride(from: 0, to: picture.pixelsHigh, by: 2) {
                guard let point = picture.colorAt(x: x, y: y).map(light) else { continue }
                if (max(point, edge) + 0.05) / (min(point, edge) + 0.05) >= 2.2 { shown += 1 }
            }
        }
        return (edge, shown)
    }

    static func dark(_ check: Check) async {
        let folder = pictures
        for (number, drawing) in drawings.enumerated() {
            let artifact = Artifact(kind: drawing.kind, source: drawing.source, complete: true)
            async let brightBench = Bench(artifact, dark: false)
            async let darkBench = Bench(artifact, dark: true)
            let (bright, dim) = await (brightBench, darkBench)
            defer { bright.close(); dim.close() }
            guard let inLight = await bright.picture(), let inDark = await dim.picture() else { check(false, "\(drawing.name): can be painted"); continue }
            if let folder { try? inDark.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("\(number + 1)-\(dim.page.ground ?? "none").png")) }
            let before = seen(inLight), after = seen(inDark)
            // Nothing is white, and what stood out in the light window stands out here.
            let isCalm = dim.page.ground == "card" ? (0.75...0.92).contains(after.edge) : after.edge < 0.03
            // Drawn for a dark ground, or bringing a dark one: in the light window something else stood out.
            let isDrawnForDark = ["fill='white'", "fill='#1e293b'", "color:white"].contains(where: drawing.source.contains)
            check(dim.page.ground == drawing.ground && bright.page.ground == "light" && isCalm && (isDrawnForDark ? after.shown > 200 : after.shown * 10 >= before.shown * 6 && after.shown > 50),
                  "in a dark window: \(drawing.name) → \(dim.page.ground ?? "–") (\(before.shown) points in light, \(after.shown) in dark)")
        }
        // The window changes while the drawing is on screen, both ways.
        let bench = await Bench(Artifact(kind: .svg, source: drawings[1].source, complete: true), dark: false)
        defer { bench.close() }
        let first = await bench.read("getComputedStyle(document.querySelector('text')).fill") as? String
        bench.page.dark = true
        for _ in 0..<60 where bench.page.ground != "dark" { try? await Task.sleep(for: .milliseconds(50)) }
        let second = await bench.read("getComputedStyle(document.querySelector('text')).fill") as? String
        bench.page.dark = false
        for _ in 0..<60 where bench.page.ground != "light" { try? await Task.sleep(for: .milliseconds(50)) }
        let third = await bench.read("getComputedStyle(document.querySelector('text')).fill") as? String
        check(first == third && first != second && second == "rgb(237, 241, 247)", "a drawing follows the window from light to dark and back")
        let own = await Bench(Artifact(kind: .svg, source: drawings[5].source, complete: true), dark: true)
        defer { own.close() }
        let kept = await own.read("getComputedStyle(document.querySelector('rect')).fill + getComputedStyle(document.querySelector('text')).fill") as? String
        check(kept == "rgb(232, 240, 254)rgb(26, 61, 124)", "the colours a drawing sets stay as they are")
    }

    // MARK: Zoom and export

    static func work(_ check: Check, trap: Trap, hostile: String) async {
        let before = trap.hits.count
        let zoom = ArtifactZoom()
        let bench = await Bench(Artifact(kind: .svg, source: hostile, complete: true), dark: true, zoom: zoom)
        defer { bench.close() }
        for _ in 0..<3 { zoom.zoomIn() }
        let level = zoom.level
        try? await Task.sleep(for: .milliseconds(200))
        bench.page.pan(by: CGSize(width: -80, height: -60))
        try? await Task.sleep(for: .milliseconds(300))
        let moved = await bench.read("window.scrollX + window.visualViewport.offsetLeft") as? Double ?? 0
        if let folder = pictures { try? await bench.picture()?.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("zoomed.png")) }
        for _ in 0..<9 { zoom.zoomIn() }
        let most = zoom.level, stops = !zoom.canZoomIn
        zoom.fit()
        check(level == 2 && moved > 20 && most == 8 && stops && zoom.level == 1 && !zoom.canZoomOut, "a drawing zooms in steps to eight times, moves with the hand and fits again (\(level)×, \(Int(moved)) pt)")
        _ = try? await bench.page.callAsyncJavaScript("document.getElementById('out')?.click(); document.getElementById('form')?.submit()", arguments: [:], in: nil, contentWorld: .defaultClient)
        try? await Task.sleep(for: .milliseconds(800))
        check(trap.hits.count == before && bench.page.title != "ran" && bench.page.url?.absoluteString == "about:blank",
              "large and zoomed, a hostile drawing still reaches nothing and runs nothing")

        // The same page in every format, and inside a whole answer.
        let table = "| Firma | Preis |\n|---|---:|\n| Müller | 1.240,00 € |\n| Blitz | 980,50 € |"
        let chart = "{\"type\":\"bar\",\"title\":\"Kosten\",\"unit\":\"€\",\"labels\":[\"A\",\"B\"],\"series\":[{\"name\":\"S\",\"values\":[1,2.5]}]}"
        let draft = "An: Anna <anna@example.org>\nBetreff: Hallo\n\nErster Text"
        var answer = ChatMessage(role: .assistant, text: "## Übersicht\n\n```html\n\(hostile)\n```\n\n\(table)\n\n```chart\n\(chart)\n```\n\n```draft\n\(draft)\n```\n\n- [x] fertig")
        let edit = DraftEdit(block: 4, source: draft, to: "Anna <anna@example.org>", subject: "Hallo", body: "Zweiter Text")
        answer.text = MarkdownBlock.replaceDraft(4, with: edit.written, in: answer.text)?.text ?? ""
        answer.drafts = [edit]
        NSApp.appearance = NSAppearance(named: .darkAqua)
        defer { NSApp.appearance = nil }
        let pdf = await attempt { try await ArtifactExport(answer: answer, title: "Test").data(.pdf) }
        let word = await attempt { try await ArtifactExport(answer: answer, title: "Test").data(.word) }
        let sheet = await attempt { try await ArtifactExport(answer: answer, title: "Test").data(.picture) }
        let page = Artifact(kind: .html, source: "<style>.g{display:grid;gap:12px}.g div:first-child{color:rgb(9, 9, 9)}</style><div class='g'><div>Kisten</div><div style='padding:4px'>42</div></div>", complete: true)
        let refused = await attempt { try await ArtifactExport(picture: Artifact(kind: .html, source: hostile, complete: true), chart: nil, title: "Test").data(.html) }
        var single: [String: Data] = [:]
        for format in ArtifactExport.formats(.html) { single[format.fileExtension] = await attempt { try await ArtifactExport(picture: page, chart: nil, title: "Test").data(format) } }
        if let folder = pictures {
            for (name, data) in single.map({ ("page.\($0)", $1) }) + [("answer.pdf", pdf), ("answer.docx", word), ("answer.png", sheet)] { try? data?.write(to: folder.appendingPathComponent(name)) }
        }
        try? await Task.sleep(for: .milliseconds(800))
        check(trap.hits.count == before, "no export fetches anything \(trap.hits.dropFirst(before))")
        let printed = pdf.flatMap { PDFDocument(data: $0) }?.string ?? ""
        check(["Übersicht", "Müller", "1.240,00 €", "Zweiter Text", "fertig"].allSatisfy(printed.contains) && !printed.contains("Erster Text") && !printed.contains("\"type\"") && !printed.contains("<svg"),
              "an answer as PDF: its tables as text, its drawings as pictures, the draft as it was corrected")
        check(word?.starts(with: Data("PK".utf8)) == true && single.values.allSatisfy { !$0.isEmpty } && single.count == 4 && sheet.flatMap { NSBitmapImageRep(data: $0) } != nil && refused == nil,
              "and as Word, as a picture, and a page alone in each of its formats; one with addresses in its styles not as a page")
        let bright = single["png"].flatMap { NSBitmapImageRep(data: $0) }
        check(bright?.pixelsWide == 1440 && bright?.colorAt(x: 4, y: 4).map(light).map { $0 > 0.98 } == true, "a picture for a document is light, also from a dark window")

        let fromDark = ChartSpec(json: chart).flatMap(ChartNumbers.picture)?.png
        NSApp.appearance = NSAppearance(named: .aqua)
        check(fromDark != nil && fromDark == ChartSpec(json: chart).flatMap(ChartNumbers.picture)?.png, "so is a chart's")

        let rendered = RenderedTable(header: ["Firma", "Preis"], rows: [["Müller", "1.240,00 €"], ["**Blitz**", "980,50 €"]], island: false)
        let sorted = ArtifactExport(table: rendered, sort: .init(column: 1, ascending: true), title: "a/b:c")
        let csv = await attempt { try await sorted.data(.csv) }.map { String(decoding: $0, as: UTF8.self) } ?? ""
        let excel = await attempt { try await sorted.data(.excel) }
        check((csv.range(of: "Blitz")?.lowerBound ?? csv.endIndex) < (csv.range(of: "Müller")?.lowerBound ?? csv.startIndex) && !csv.contains("*") && excel?.starts(with: Data("PK".utf8)) == true,
              "a table leaves in the order on screen, as CSV and as Excel")
        // A long page is cut into parts between its lines, none of them taller than a sheet.
        let lines = (1...120).map { "<p>Zeile \($0)</p>" }.joined()
        let parts = (try? await ArtifactPrinter.pictures(Artifact(kind: .html, source: lines, complete: true), slicing: true)) ?? []
        check(parts.count > 2 && parts.allSatisfy { $0.height <= 1100 && $0.height > 100 }, "a long page becomes several pictures (\(parts.map { Int($0.height) }))")

        let shared = try? ArtifactExport.sharedFile(Data("a".utf8), name: "A.pdf"), next = try? ArtifactExport.sharedFile(Data("b".utf8), name: "B.pdf")
        let isGone = shared.map { !FileManager.default.fileExists(atPath: $0.path) } ?? false, isThere = next.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        ArtifactExport.removeSharedFiles()
        check(isGone && isThere && next.map { !FileManager.default.fileExists(atPath: $0.path) } == true, "a file made for the Share menu does not stay behind")

        let pasteboard = NSPasteboard(name: .init("app.pippa.artifact-checks"))
        defer { pasteboard.releaseGlobally() }
        TableClipboard.copy(rendered.live.sorted(.init(column: 1, ascending: true)), to: pasteboard)
        check(pasteboard.string(forType: .tabularText) == "Firma\tPreis\nBlitz\t980,50 €\nMüller\t1.240,00 €" && pasteboard.string(forType: .html)?.contains("<td") == true
              && pasteboard.string(forType: .string)?.contains("\t") == true, "a copied table is one for Numbers, Excel and Mail, in the order on screen")
    }

    private static func attempt(_ make: @MainActor () async throws -> Data) async -> Data? {
        do { return try await make() } catch { print("  export failed: \(error)"); return nil }
    }

    // MARK: The panel, ticks and drafts

    static func panel(_ check: Check) async {
        Snapshots.reset()
        let chat = ChatModel.shared, panel = SidePanelModel.shared, library = ArtifactLibrary.shared, registry = ArtifactRegistry.shared
        let chart = { (title: String) in "```chart\n{\"type\":\"bar\",\"title\":\"\(title)\",\"labels\":[\"A\",\"B\"],\"series\":[{\"values\":[1,2]}]}\n```" }
        let draft = "Betreff: Hallo\n\nErster Text"
        let first = ChatMessage(role: .assistant, text: "Hier:\n\n\(chart("Kosten"))\n\n```draft\n\(draft)\n```\n\n- [ ] eins\n- [ ] zwei")
        var second = ChatMessage(role: .assistant, text: "Neu:")
        func show(answering: Bool) {
            chat.showSample([Conversation(id: "work", title: "Work", updated: Date(), messages: [ChatMessage(role: .user, text: "Frage"), first, ChatMessage(role: .user, text: "Neu"), second])],
                            current: "work", answering: answering, writing: answering)
        }
        show(answering: true)
        let stage = SidePanelChecks.Stage()
        defer { stage.close(); ChatView.redrawnForCheck = nil; Snapshots.reset() }
        _ = await stage.holds { registry.items.count == 2 }
        check(registry.items.map(\.title) == ["Kosten", "Hallo"] && !panel.isOpen, "an answer's chart and draft are there for the panel, and the panel stays closed")

        // The next answer comes in, with the same chart: nothing is registered until it is finished.
        var changes = 0
        let watched = registry.items.map(\.id)
        let whole = "Neu:\n\n" + chart("Kosten") + "\n\nund\n\n" + chart("Umsatz")
        for end in stride(from: 5, through: whole.count, by: 12) {
            chat.update(second.id, in: "work") { $0.text = String(whole.prefix(end)) }
            await Task.yield()
            if registry.items.map(\.id) != watched { changes += 1 }
        }
        check(changes == 0, "while an answer is written nothing is registered")
        // Still being written, it opens nowhere: it would stand still there, and may turn into something else.
        library.open(.init(message: second.id, block: 1), in: chat)
        check(!panel.isOpen && registry.items.map(\.id) == watched, "what is still being written does not open in the panel")
        second.text = whole
        show(answering: false)
        let settled = await stage.holds { library.entries["work"]?.count == 3 }
        let kosten = library.entries["work"]?.first { $0.title == "Kosten" }
        library.open(.init(message: second.id, block: 1), in: chat)
        let opened = await stage.holds { panel.shown(conversation: "work", showsTranscript: true) == .artifact && stage.columns.panel == PanelRoom.limit(window: 1300, list: PanelRoom.list) }
        check(opened, "Enlarge opens the panel, large, once the answer is finished")
        check(settled && kosten?.versions.count == 2 && library.entries["work"]?.contains { $0.title == "Umsatz" && $0.versions.count == 1 } == true && registry.items.count == 3
              && panel.artifactID == kosten?.id && kosten.map { library.shown($0).message } == second.id,
              "the finished answer's chart is the next version, another chart is not")
        if let kosten {
            library.choose(kosten.versions[0], in: kosten)
            check(library.shown(kosten).message == first.id, "the earlier version can be chosen")
        }
        panel.close()
        check(panel.width == SidePanelModel.idealWidth, "after closing, the panel is as wide as the person left it")

        // A tick and a correction are part of the conversation, not of the window.
        chat.tick(1, done: true, in: first.id)
        var text: String { chat.current?.messages[1].text ?? "" }
        check(text == first.text.replacingOccurrences(of: "- [ ] zwei", with: "- [x] zwei"), "a tick changes the answer's own text")
        let ticked = await stage.holds { stage.element("zwei")?.value == T("Done", table: "Artifacts") && stage.element("eins")?.value == T("Open", table: "Artifacts") }
        check(ticked, "and the box on screen shows it")
        library.open(.init(message: first.id, block: 2), in: chat)
        var editors: [NSTextView] { stage.views(NSTextView.self).filter { $0.string.contains("Text") } }
        _ = await stage.holds { editors.count == 2 }
        if let editor = editors.first {
            editor.insertText("Neuer Anfang. ", replacementRange: NSRange(location: 0, length: 0))
            let both = await stage.holds { editors.count == 2 && editors.allSatisfy { $0.string == "Neuer Anfang. Erster Text" } }
            check(both && chat.current?.messages[1].drafts?.first?.body == "Neuer Anfang. Erster Text" && text.contains("\n\nNeuer Anfang. Erster Text\n```")
                  && chat.current?.messages[1].drafts?.first?.source == draft, "a draft is corrected in place, in the answer and in the panel alike; its first wording is kept beside it")
        } else { check(false, "the draft has an editor in the answer and in the panel (\(editors.count))") }

        // What a restart finds.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pippa-artifact-checks-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ConversationStore(folder: folder, sessions: folder)
        if let current = chat.current { store.save(current) }
        store.flush()
        let again = store.load().conversations.first?.messages[1]
        check(again?.text == text && again?.drafts == chat.current?.messages[1].drafts && again?.drafts?.count == 1, "ticks and corrections are there again after a restart")

        // A long table coming in word by word: each new word costs the reading of the table's new part, not of all of it.
        let head = "| Monat | Verbrauch | Kosten | Notiz |\n|---|---:|---:|---|\n"
        let rows = (0..<400).map { "| Monat \($0) | \(180 + $0 % 90) kWh | \(1_000 + $0 * 7),\(10 + $0 % 89) € | **Notiz** zu Zeile \($0) |\n" }.joined()
        let render = MarkdownRender(), full = head + rows
        var slowest = 0.0, updates = 0, end = full.startIndex
        let begun = ContinuousClock.now
        while end < full.endIndex {
            end = full.index(end, offsetBy: 24, limitedBy: full.endIndex) ?? full.endIndex
            let from = ContinuousClock.now
            let blocks = render.blocks(for: String(full[..<end]), style: .chat, live: true)
            if case .table(let table) = blocks.last?.content { _ = table.widths(in: 736, sortable: true, growing: true) }
            let took = Double((ContinuousClock.now - from).components.attoseconds) / 1e15
            slowest = max(slowest, took); updates += 1
        }
        let mean = Double((ContinuousClock.now - begun).components.attoseconds) / 1e15 + Double((ContinuousClock.now - begun).components.seconds) * 1000
        // As it came in or at once: the finished table is the same.
        let whole400 = RenderedTable(header: ["Monat", "Verbrauch", "Kosten", "Notiz"], rows: (0..<400).map { ["Monat \($0)", "\(180 + $0 % 90) kWh", "\(1_000 + $0 * 7),\(10 + $0 % 89) €", "**Notiz** zu Zeile \($0)"] }, island: false)
        if case .table(let grown) = render.blocks(for: full + "\nEnde", style: .chat, live: false).first?.content {
            whole400.decimalComma = grown.decimalComma
            check(grown.widths(in: 736, sortable: true) == whole400.widths(in: 736, sortable: true) && grown.isNumeric(growing: false) == [false, true, true, false]
                  && grown.live == whole400.live, "a table that came in word by word ends up as the same table")
        } else { check(false, "the finished table is there") }
        print("  a table of 400 rows in \(updates) updates: \(String(format: "%.1f", mean / Double(updates))) ms each, at most \(String(format: "%.0f", slowest)) ms (debug build)")

        // The answer that is being written is left alone.
        show(answering: true)
        chat.tick(0, done: true, in: second.id)
        chat.edit(DraftEdit(block: 1, source: "a", to: "", subject: "", body: "b"), in: second.id)
        check(chat.current?.messages[3] == second, "nothing changes an answer that is still being written")
        // A long table shows its rows where it is.
        panel.close()
        let table = { (rows: Int) in "Neu:\n\n| Zeile | Wert |\n|---|---:|\n" + (1...rows).map { "| Nummer \($0) | \($0) |\n" }.joined() }
        chat.update(second.id, in: "work") { $0.text = table(40) }
        _ = await stage.holds { stage.element(T("Show all %lld rows", table: "Artifacts", 40)) != nil }
        let isCut = stage.reads("Nummer 1, 1") && !stage.reads("Nummer 40, 40"), isPressed = stage.press(T("Show all %lld rows", table: "Artifacts", 40))
        let isWhole = await stage.holds { stage.reads("Nummer 40, 40") }
        chat.update(second.id, in: "work") { $0.text = table(55) }
        let follows = await stage.holds { stage.reads("Nummer 55, 55") }
        check(isCut && isPressed && isWhole && follows && !panel.isOpen, "a table still being written shows all its rows in the answer and goes on there; the panel stays closed (\(isCut) \(isPressed) \(isWhole) \(follows) \(panel.isOpen))")
    }

    // MARK: Reminders

    /// Reminders as the Mac's own store answers, in the memory of the demo.
    private struct ReminderStand: HostWriting {
        let demo: DemoIntegrations
        /// What happens in the app while this item is being written.
        var meanwhile: (title: String, act: @MainActor @Sendable () -> Void)?
        func addEvent(_ event: NewCalendarEvent) async throws -> HostWrite { throw PippaError.notAvailable }
        func addReminder(_ reminder: NewReminder) async throws -> HostWrite { try await demo.addReminder(reminder) }
        func reminderTarget(for reminder: NewReminder) async throws -> NativeReminderTarget { NativeReminderTarget(identifier: "list", title: "List") }
        func addReminder(_ reminder: NewReminder, target: NativeReminderTarget, marker: URL) async throws -> HostWrite {
            try PippaMCPWriteLease.current?.beginDispatch()
            let added = try await demo.addReminder(reminder)
            if let meanwhile, meanwhile.title == reminder.title { await meanwhile.act() }
            return HostWrite(item: added.item, container: target.title, containerMatched: true, containerIdentifier: target.identifier)
        }
        func readBack(_ item: CreatedItem) async -> CreatedItemReadBack {
            guard case .found(let title, _, _, _, let fingerprint) = await demo.readBack(item) else { return .gone }
            return .found(title: title, start: nil, end: nil, container: "list", fingerprint: fingerprint)
        }
    }

    static func reminders(_ check: Check) async {
        Snapshots.reset()
        let demo = DemoIntegrations(granted: true), folder = FileManager.default.temporaryDirectory.appendingPathComponent("pippa-artifact-reminders-\(UUID().uuidString)")
        let base = PippaMCPService.baseHost
        defer { PippaMCPService.baseHost = base; try? FileManager.default.removeItem(at: folder); Snapshots.reset() }
        let journal = try? Executor(baseDirectory: folder)
        PippaMCPService.baseHost = {
            var host = PippaMCPHost(integrations: demo, sheets: DemoSheetReader(granted: true), hostData: DemoHostData(integrations: demo, now: Date()))
            // The conversation is deleted while the fifth of the thirty items below is being written.
            host.writer = ReminderStand(demo: demo, meanwhile: ("Punkt 5", { ChatModel.shared.delete("list") }))
            host.reminderJournal = journal
            return host
        }
        let chat = ChatModel.shared
        let answer = ChatMessage(role: .assistant, text: "- [x] fertig\n- [ ] **Post** umleiten\n- [ ] Zähler ablesen")
        chat.showSample([Conversation(id: "list", title: "List", updated: Date(), messages: [ChatMessage(role: .user, text: "Frage"), answer])], current: "list", answering: false)
        var now: ChatMessage { chat.current?.messages.last ?? answer }
        func wait(_ done: () -> Bool) async { for _ in 0..<100 where !done() { try? await Task.sleep(for: .milliseconds(50)) } }
        let open = ["**Post** umleiten", "Zähler ablesen"]
        check(now.receipts.isEmpty, "nothing goes to Reminders by itself")
        chat.addReminders(open, from: answer.id)
        // An impatient second click.
        chat.addReminders(open, from: answer.id)
        await wait { !chat.undoing.contains(ChatModel.remindersKey(answer.id)) }
        check(now.receipts.map(\.name) == ["Post umleiten", "Zähler ablesen"] && now.receipts.allSatisfy { $0.outcome == "done" && $0.canUndo },
              "the open items become reminders, each with its receipt, also after two clicks \(now.receipts.map { $0.name + " " + $0.outcome + " " + ($0.reason ?? "") })")
        check(now.run?.changes == 2 && now.run?.undoable == 2, "and the answer's journal has them (\(now.run?.changes ?? 0))")
        chat.addReminders(open, from: answer.id)
        try? await Task.sleep(for: .milliseconds(200))
        check(now.receipts.count == 2, "what is in Reminders is not added again")
        chat.undo(receiptAt: 0, in: answer.id)
        await wait { now.receipts[0].undo != nil }
        check(now.receipts[0].undo == "removed" && now.receipts[1].undo == nil, "Undo takes one of them back")
        chat.addReminders(open, from: answer.id)
        await wait { now.receipts.count == 3 && !chat.undoing.contains(ChatModel.remindersKey(answer.id)) }
        check(now.receipts.count == 3 && now.receipts.last?.name == "Post umleiten", "an item taken back can go again, the other one stays single")
        chat.undoRun(in: answer.id)
        await wait { now.run?.undoable == 0 }
        check(now.receipts.allSatisfy { $0.undo == "removed" }, "Undo for the whole answer takes back all of them \(now.receipts.map { $0.undo ?? "–" })")

        // The answer goes away while items are on their way.
        let many = (1...30).map { "Punkt \($0)" }
        let run = now.run?.run ?? UUID()
        chat.addReminders(many, from: answer.id)
        await wait { !chat.undoing.contains(ChatModel.remindersKey(answer.id)) }
        let added = (await PippaMCPService.runSummaries([run])[run]?.changes ?? 0) - 3
        check(chat.conversations.isEmpty && !chat.undoing.contains(ChatModel.remindersKey(answer.id)) && added == 5,
              "a conversation deleted during the fifth item adds no more (\(added) of 30)")
    }
}
