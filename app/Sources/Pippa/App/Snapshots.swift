import AppKit
import PDFKit
import PippaCore
import ScreenCaptureKit
import SwiftUI

/// One picture, in light and dark. A scene starts from a clean app (`Snapshots.reset`), so its place in the list does
/// not matter: `prepare` sets up only what it shows.
@MainActor
struct SnapshotScene {
    enum Mode: String { case light, dark }

    let name: String
    var size: NSSize
    var modes: [Mode]
    /// A titled window with its buttons (the chat); without, just the view (a settings page).
    var chrome: Bool
    /// The height follows the view once it has loaded.
    var fits: Bool
    /// The side panel in the chat window.
    var panel: SidePanelContent?
    var prepare: @MainActor () -> Void
    /// After `prepare`: what takes a moment to be there, such as a page.
    var settle: (@MainActor () async -> Void)?
    var view: @MainActor () -> AnyView

    init<V: View>(_ name: String, size: NSSize, modes: [Mode] = [.light, .dark], chrome: Bool = true, fits: Bool = false,
                  panel: SidePanelContent? = nil, prepare: @escaping @MainActor () -> Void = {}, @ViewBuilder view: @escaping @MainActor () -> V) {
        self.name = name; self.size = size; self.modes = modes; self.chrome = chrome; self.fits = fits
        self.panel = panel; self.prepare = prepare; self.view = { AnyView(view()) }
    }

    /// The chat window. `expandsWork`: "Worked for …" starts open.
    static func chat(_ name: String, width: CGFloat = 1240, height: CGFloat = 760, modes: [Mode] = [.light, .dark],
                     expandsWork: Bool = false, panel: SidePanelContent? = nil, _ prepare: @escaping @MainActor () -> Void = {}) -> SnapshotScene {
        SnapshotScene(name, size: NSSize(width: width, height: height), modes: modes, panel: panel, prepare: prepare) {
            ChatView(chat: .shared, setup: .shared).environment(\.expandsWork, expandsWork)
        }
    }
}

/// The scenes of one part of Pippa, in a file of their own: `Snapshots+<Area>.swift`.
@MainActor
struct SnapshotArea {
    let name: String
    let scenes: @MainActor () -> [SnapshotScene]

    init(_ name: String, _ scenes: @escaping @MainActor () -> [SnapshotScene]) { self.name = name; self.scenes = scenes }
}

/// `Pippa --snapshot <folder>`: renders the app with made-up conversations, light and dark, as PNGs. For checking the
/// layout without screen access; nothing is read from or written to the person's conversations.
/// `PIPPA_SNAPSHOT_ONLY=answers,panel` draws just these areas; a scene's name, or how it begins, works too.
/// With `PIPPA_SNAPSHOT_LIVE=1` the window server draws each window, Liquid Glass included, and ScreenCaptureKit takes
/// it from Pippa's own windows, which needs no Screen Recording permission. Only a 2-point edge of each window shows.
/// Run one live run at a time; offscreen runs of different areas can go side by side.
@MainActor
enum Snapshots {
    /// Every area. A new one is its own file and one line here.
    static let areas: [SnapshotArea] = [
        .answers,
        .artifacts,
        .browser,
        .composer,
        .computer,
        .files,
        .keyboard,
        .panel,
        .settings,
        .island,
        .setup,
        .today,
        .vault,
    ]

    static let live = ProcessInfo.processInfo.environment["PIPPA_SNAPSHOT_LIVE"] == "1"
    /// Live captures that failed: the run then ends with 1, and no older PNG stands in for them.
    private static var failed: [String] = []
    private static var fixtures = FileManager.default.temporaryDirectory

    static func run(into folder: URL) async -> Int32 {
        let only = (ProcessInfo.processInfo.environment["PIPPA_SNAPSHOT_ONLY"] ?? "")
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        makeFixtures(in: folder)
        let all = areas.map { area in (area: area.name, scenes: area.scenes()) }
        let names = all.flatMap { $0.scenes.map(\.name) }
        if let twice = Dictionary(grouping: names, by: { $0 }).first(where: { $0.value.count > 1 })?.key {
            print("two scenes are called “\(twice)”: the second would overwrite the first"); return 1
        }
        if let unknown = only.first(where: { word in !areas.contains { $0.name == word } && !names.contains { $0.hasPrefix(word) } }) {
            print("PIPPA_SNAPSHOT_ONLY: no area or scene “\(unknown)”. Areas: \(areas.map(\.name).joined(separator: ", "))"); return 1
        }
        if live, CGDisplayIsAsleep(CGMainDisplayID()) != 0 {
            print("PIPPA_SNAPSHOT_LIVE: the display is off, so macOS draws no windows. Wake it, or run without it."); return 1
        }
        Theme.drawsGlass = live
        let originalInference = SettingsModel.shared.inferenceSettings
        defer { SettingsModel.shared.showForSnapshot(originalInference) }
        for (area, scenes) in all {
            for scene in scenes where only.isEmpty || only.contains(area) || only.contains(where: scene.name.hasPrefix) {
                reset()
                scene.prepare()
                if let panel = scene.panel { SidePanelModel.shared.showForSnapshot(panel) }
                await scene.settle?()
                // Let a question asked in `prepare` reach the list before drawing.
                for _ in 0..<5 { await Task.yield() }
                for mode in scene.modes {
                    await render(scene.view(), size: scene.size, dark: mode == .dark, chrome: scene.chrome, fits: scene.fits,
                                 to: folder.appendingPathComponent("\(scene.name)-\(mode.rawValue).png"))
                }
            }
        }
        reset()
        print(folder.path)
        guard failed.isEmpty else {
            print("live snapshot failed: \(failed.joined(separator: ", "))")
            return 1
        }
        return 0
    }

    /// A ready app on this Mac's AI, without a conversation. In memory only: nothing touches the disk.
    static func reset() {
        let chat = ChatModel.shared
        Approvals.shared.cancelAll()
        ReadAloud.shared.stop()
        AnswerSelectionBar.shared.hide()
        chat.showSample([], current: nil, answering: false)
        chat.composer = ShareComposer()
        chat.frontApp = nil
        chat.review = nil
        SetupModel.shared.showForSnapshot(.ready(adoptedFrom: nil))
        SettingsModel.shared.showForSnapshot(InferenceSettings())
        // Calm notices off in every scene but the ones made for them: nothing from this Mac's routines shows.
        ProactivityCoordinator.shared.configureForSnapshot(enabled: false)
        TodayModel.shared.day.show(.off)
        TodayModel.shared.showForSnapshot()
        for item in ArtifactRegistry.shared.items { ArtifactRegistry.shared.remove(item.id) }
        for tab in WKBrowserSession.shared.tabs.keys { WKBrowserSession.shared.forgetConversation(tab) }
        WKBrowserSession.shared.still = nil
        SidePanelModel.shared.showForSnapshot(nil)
        PaletteModel.shared.close(focus: false)
        ComposerMenu.shared.closeForSnapshot()
        ComposerMenu.shared.sources.showForSnapshot([:])
        SidebarModel.shared.search = ""
        SidebarModel.shared.selection = []
        SidebarModel.shared.renaming = nil
        SavedFacts.shared.showForSnapshot([])
        ContextPanel.unfolded = false
        chat.deletions = []
        chat.deletionProblem = nil
    }

    /// A made-up file for a scene: `IMG-2041.png` or `Rechnung-Oktober.pdf`.
    static func fixture(_ name: String) -> URL { fixtures.appendingPathComponent(name) }

    private static func makeFixtures(in folder: URL) {
        fixtures = folder.appendingPathComponent("fixtures", isDirectory: true)
        try? FileManager.default.createDirectory(at: fixtures, withIntermediateDirectories: true)
        let image = NSImage(size: NSSize(width: 480, height: 320))
        image.lockFocus()
        NSColor(calibratedRed: 0.82, green: 0.90, blue: 0.96, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 480, height: 320).fill()
        ("Pippa · Preview" as NSString).draw(at: NSPoint(x: 40, y: 145), withAttributes: [.font: NSFont.systemFont(ofSize: 30), .foregroundColor: NSColor.black])
        image.unlockFocus()
        if let data = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: data) {
            try? bitmap.representation(using: .png, properties: [:])?.write(to: fixture("IMG-2041.png"))
        }
        let pdf = PDFDocument()
        if let page = PDFPage(image: image) { pdf.insert(page, at: 0) }
        pdf.write(to: fixture("Rechnung-Oktober.pdf"))
    }

    /// `chrome`: a titled window with its buttons (the chat); without, just the view (a settings page). `fits`: the
    /// height follows the view once it has loaded (a settings page, as tall as its window).
    static func render<V: View>(_ view: V, size: NSSize, dark: Bool, chrome: Bool = true, fits: Bool = false, to file: URL) async {
        // Never the active app and never the keyboard: whoever works on this Mac keeps typing where they are.
        NSApp.setActivationPolicy(.accessory)
        let window = SnapshotWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: chrome ? [.titled, .closable, .resizable, .fullSizeContentView] : [.borderless],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: view.environment(\.controlActiveState, .key))
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -4000, y: -4000))
        window.orderFrontRegardless()
        // Let SwiftUI lay out, load images and run onAppear before drawing.
        for _ in 0..<6 { try? await Task.sleep(for: .milliseconds(120)); host.layoutSubtreeIfNeeded() }
        if fits {
            window.setContentSize(NSSize(width: size.width, height: host.fittingSize.height))
            host.layoutSubtreeIfNeeded()
        }
        if live {
            // ScreenCaptureKit needs a visible edge: two points of the window on the leftmost display. A view narrower
            // than the window (`site-stack`) used to shrink it after it was placed, and then no edge was left.
            let content = host.frame.size
            host.sizingOptions = []
            window.setContentSize(content)
            let left = NSScreen.screens.min { $0.frame.minX < $1.frame.minX }?.frame ?? .zero
            window.setFrameOrigin(NSPoint(x: left.minX - window.frame.width + 2, y: left.minY + 80))
            try? FileManager.default.removeItem(at: file)
            try? await Task.sleep(for: .milliseconds(400))   // the window server's first frame, glass included
            var image: CGImage?
            for _ in 0..<2 where image == nil { image = await capture(window, within: .seconds(8)) }
            let png = image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
            if (try? png?.write(to: file)) == nil { failed.append(file.lastPathComponent) }
            window.orderOut(nil)
            return
        }
        guard let frameView = window.contentView?.superview,
              let rep = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) else { return }
        hideScrollPockets(in: frameView)
        frameView.cacheDisplay(in: frameView.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: file)
        window.orderOut(nil)
    }

    /// The blur where a list scrolls under the window's bar. Drawn into an image it cuts the whole list out: the
    /// conversations and the side panel were a hole.
    private static func hideScrollPockets(in view: NSView) {
        for child in view.subviews {
            if view is NSScrollView, String(describing: type(of: child)) == "NSScrollPocket" { child.isHidden = true }
            hideScrollPockets(in: child)
        }
    }

    /// ScreenCaptureKit sometimes never answers (several live runs at the same time are enough): the picture then counts
    /// as failed instead of holding the run forever.
    private static func capture(_ window: NSWindow, within limit: Duration) async -> CGImage? {
        var waiting: CheckedContinuation<CGImage?, Never>?
        func finish(_ image: CGImage?) { waiting?.resume(returning: image); waiting = nil }
        return await withCheckedContinuation { continuation in
            waiting = continuation
            Task { finish(await capture(window)) }
            Task {
                try? await Task.sleep(for: limit)
                if waiting != nil { print("live snapshot: macOS did not answer in time") }
                finish(nil)
            }
        }
    }

    /// The window as the window server composites it, at its backing scale.
    private static func capture(_ window: NSWindow) async -> CGImage? {
        do {
            let content = try await SCShareableContent.currentProcess
            guard let target = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else {
                print("live snapshot: window \(window.windowNumber) not shareable"); return nil
            }
            let config = SCStreamConfiguration()
            config.width = Int(target.frame.width * window.backingScaleFactor)
            config.height = Int(target.frame.height * window.backingScaleFactor)
            config.showsCursor = false
            return try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: target),
                                                              configuration: config)
        } catch {
            print("live snapshot failed: \(error.localizedDescription) (window \(window.frame), on screen \(window.isVisible))"); return nil
        }
    }

    /// Keeps the size it is given, also taller than the screen (a normal window is clamped to it), and draws as key
    /// so controls keep their active tint in snapshots.
    private final class SnapshotWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var isKeyWindow: Bool { true }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    // MARK: Conversations several areas share

    static func sampleWeb() -> [Conversation] {
        let pages = ["https://www.wetter.com/deutschland/koeln/morgen", "https://www.dwd.de/DE/wetter/vorhersage_aktuell/nordrhein-westfalen/vhs_nrw_node.html",
                     "https://www.kvb.koeln/fahrtinfo/betriebslage", "https://www.stadt-koeln.de/leben-in-koeln/verkehr/",
                     "https://www.wdr.de/nachrichten/rheinland/wetter-koeln-100.html", "https://www.ksta.de/koeln"]
        let card = WebSourcesCard(queries: ["Wetter Köln morgen", "KVB Störungen"], pagesRead: Array(pages.prefix(3)),
                                  searchResults: [pages.dropFirst(3).joined(separator: "\n")], now: Date(timeIntervalSinceReferenceDate: 815_904_000),
                                  calendar: .current)
        var answer = ChatMessage(role: .assistant, text: "Morgen wird es in Köln trocken, 6 bis 11 °C, am Nachmittag etwas Sonne. Bei der KVB ist für morgen keine Störung gemeldet.")
        answer.cards = [card.map(ResultCard.web)].compactMap { $0 }
        answer.steps = [step("w1", "web_search", ["query": "Wetter Köln morgen"]), step("w2", "fetch_content")]
        answer.duration = 9
        return [Conversation(id: "web", title: "Wetter und KVB morgen", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Wie wird das Wetter morgen in Köln, und fährt die KVB normal?"), answer,
        ])]
    }

    static func sampleDraftText() -> [Conversation] {
        [Conversation(id: "text", title: "Mail an Anna", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Schreib mir eine Mail an Anna wegen Freitag."),
            ChatMessage(role: .assistant, text: """
            Hier ist der Entwurf:

            ```draft
            An: Anna Weber <anna@example.org>
            Betreff: Wohnungsübergabe am Freitag

            Hallo Anna,

            passt dir Freitag um 10 Uhr für die Übergabe der Wohnung? Ich bringe beide Schlüssel und das Protokoll mit.

            Viele Grüße
            [Dein Name]
            ```

            Setz noch deinen Namen ein.
            """),
        ])]
    }

    static func sampleMailDraft() -> [Conversation] {
        let saved = MailDraftCard(
            recipient: "Anna Weber", recipientAddress: "anna@example.org",
            subject: "Wohnungsübergabe am Freitag",
            body: "Hallo Anna,\n\npasst dir Freitag um 10 Uhr für die Übergabe der Wohnung? Ich bringe beide Schlüssel und das Protokoll mit.\n\nViele Grüße\nTobias",
            status: .saved, isReply: false, draftID: "42", footer: "Mail auf diesem Mac")
        let paste = MailDraftCard(
            recipient: "Hausverwaltung Berger", recipientAddress: "service@berger.example",
            subject: "Re: Nebenkostenabrechnung 2025",
            body: "Sehr geehrte Damen und Herren,\n\nvielen Dank für die Abrechnung. Bitte bestätigen Sie kurz die neue Vorauszahlung ab Dezember.\n\nMit freundlichen Grüßen",
            status: .needsPaste, isReply: true, draftID: nil, footer: "Mail auf diesem Mac")
        var answer = ChatMessage(role: .assistant, text: "Ich habe beide Entwürfe vorbereitet. Nichts wurde gesendet.")
        answer.cards = [.mailDraft(saved), .mailDraft(paste)]
        answer.duration = 7
        return [Conversation(id: "draft", title: "Mail-Entwürfe", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Schreib Anna wegen Freitag und antworte der Hausverwaltung."), answer,
        ])]
    }

    /// Every kind of chart; `island`: only the ones for its small panel.
    static func sampleCharts(island: Bool) -> [Conversation] {
        let bars = #"{"type":"bar","title":"Nebenkosten pro Jahr","unit":"€","labels":[2021,2022,2023,2024,2025],"series":[{"name":"Kosten","values":[1640.5,1712,1874.12,2010.55,2224.37]}]}"#
        let rest = [
            #"{"type":"bar","title":"Strom und Gas","unit":"€","labels":["Q1","Q2","Q3","Q4"],"series":[{"name":"Strom","values":[210,180,175,230]},{"name":"Gas","values":[420,190,90,380]}]}"#,
            #"{"type":"bar","title":"Ausgaben im November","unit":"€","labels":["Miete und Nebenkosten","Lebensmittel","Versicherungen","Mobilität","Freizeit und Kultur","Erstattung Krankenkasse"],"values":[1240,512.4,186,96.5,143,-88.2]}"#,
            #"{"type":"line","title":"Depotwert","unit":"€","labels":["Jan","Feb","Mär","Apr","Mai","Jun","Jul","Aug","Sep","Okt","Nov","Dez"],"series":[{"name":"ETF Welt","values":[10200,10450,10100,10800,11200,11150,11600,null,11900,12400,12650,13010]},{"name":"Anleihen","values":[8000,8020,8050,8010,8080,8120,8150,8160,8200,8210,8260,8300]}]}"#,
            #"{"type":"bar","title":"Mit Lücken","labels":["Jan","Feb","Mär"],"series":[{"name":"A","values":[null,null,10]},{"name":"B","values":[20,null,30]}]}"#,
            #"{"type":"line","title":"Enger Bereich","labels":["Mo","Di","Mi"],"values":[10010,10020,10040]}"#,
            #"{"type":"area","title":"Schritte","labels":["Mo","Di","Mi","Do","Fr","Sa","So"],"values":[6400,8200,5100,9300,7800,12400,4300]}"#,
        ]
        let pie = #"{"type":"pie","title":"Aufteilung","unit":"%","labels":["MSCI World","Anleihen","Tagesgeld"],"values":[62,20,18]}"#
        let text = (island ? [bars, pie] : [bars] + rest + [pie]).map { "```chart\n\($0)\n```" }.joined(separator: "\n\n")
        return [Conversation(id: "charts", title: "Diagramme", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Zeig mir die Zahlen als Diagramme."), ChatMessage(role: .assistant, text: "Hier sind sie:\n\n" + text),
        ])]
    }

    /// A sample step labelled the way Pippa labels that tool, in the language the snapshot runs in.
    /// `seconds`: how long it took (or, still running, has taken so far).
    static func step(_ id: String, _ tool: String, _ arguments: [String: String] = [:], done: Bool = true,
                             failed: Bool = false, seconds: TimeInterval? = nil) -> ChatStep {
        let json = (try? JSONSerialization.data(withJSONObject: arguments)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        let now = Date()
        return ChatStep(id: id, label: StepLabel.text(tool: tool, arguments: json), done: done, failed: failed,
                        started: seconds.map { now.addingTimeInterval(-$0) }, ended: seconds != nil && done ? now : nil)
    }

    static func sampleConversations(answering: Bool = false, failed: Bool = false, starting: Bool = false,
                                            writing: Bool = false, limited: Bool = false) -> [Conversation] {
        let now = Date()
        var answer = ChatMessage(role: .assistant, text: """
        Dein aktueller Stand ist **ETF-Portfolio.md**, zuletzt geändert am 1. November 2026.

        ## Überblick
        - **MSCI World:** 62 % · Sparrate 400 €
        - **Emerging Markets:** 18 % · Sparrate 120 €
        - **Anleihen:** 20 % · keine Sparrate

        Die anderen beiden Dateien (`ETF-Ideen.md`, `ETF-2024.md`) sind älter und nennen andere Zahlen.
        """)
        answer.steps = [
            step("1", "search_files", ["query": "ETF"]),
            step("2", "read", ["path": "/Users/me/Documents/ETF-Portfolio.md"], seconds: 4),
            step("3", "read", ["path": "/Users/me/Documents/ETF-Ideen.md"], seconds: 2),
        ]
        let sample = CreatedItem(integration: .reminders, identifier: "snapshot", modified: nil)
        answer.receipts = [PippaMCPWriteReceipt(action: "reminderAdd", outcome: "done", name: "Sparplan prüfen · Fr., 7. Nov.", created: sample)]
        answer.duration = 18
        if answering {
            answer.text = ""
            answer.receipts = []
            answer.steps = [step("1", "search_files", ["query": "ETF"]),
                            step("2", "read", ["path": "/Users/me/Documents/ETF-Portfolio.md"], done: false, seconds: 6)]
            answer.thinking = "Die Person fragt nach der aktuellen ETF-Übersicht. Es gibt drei Dateien; ETF-Portfolio.md ist die neueste (updated 2026-11-01). Ich lese sie und nenne die Aufteilung." 
        }
        if writing {
            answer.steps[1].done = true
            answer.text = "Dein aktueller Stand ist **ETF-Portfolio.md**, zuletzt geändert am"
        }
        if starting {
            answer.steps = []
            answer.thinking = nil
        }
        if failed {
            answer.text = ""
            answer.receipts = []
            answer.steps = [step("1", "calendar_read", failed: true)]
            answer.error = "Pippa darf deinen Kalender nicht lesen. Erlaube es in den Systemeinstellungen unter Datenschutz & Sicherheit."
        }
        if limited {
            answer.text = ""
            answer.receipts = []
            answer.steps = [step("1", "search_files", ["query": "ETF"])]
            answer.error = T("The online AI is still at its limit. Wait a minute, then continue where it stopped.", table: "App")
            answer.resumeAfter = now.addingTimeInterval(38)
        }
        var letter = ChatMessage(role: .assistant, text: """
        Die Nachzahlung von **184,37 €** musst du **bis zum 15. November 2026** überweisen.

        Einwände gehen innerhalb von vier Wochen nach Zugang, also bis **19. November 2026**.
        """)
        letter.steps = [step("4", "read_document", ["path": "/Users/me/Downloads/Brief-Stadtwerke.pdf"])]
        letter.unsupportedDates = ["19. November 2026"]
        letter.checkedDates = ["15. November 2026"]
        letter.sources = [ChatSource(kind: .file, name: "Brief-Stadtwerke.pdf", location: "/Users/me/Downloads/Brief-Stadtwerke.pdf", detail: "Ganze Seite")]
        var undone = PippaMCPWriteReceipt(action: "calendarAdd", outcome: "done", name: "Fr., 14. Nov., 09:00 – Nachzahlung", created: sample)
        undone.undo = "removed"
        letter.receipts = [PippaMCPWriteReceipt(action: "reminderAdd", outcome: "done", name: "Nachzahlung überweisen · Fr., 14. Nov.", created: sample), undone]
        letter.context = ContextUsage(tokens: 12_431, window: 32_768)
        letter.session = PiSession.macSession
        letter.duration = 6
        if !answering && !failed && !limited {
            answer.sources = [ChatSource(kind: .file, name: "ETF-Portfolio.md", location: "/Users/me/Documents/ETF-Portfolio.md", detail: nil),
                              ChatSource(kind: .file, name: "ETF-Ideen.md", location: "/Users/me/Documents/ETF-Ideen.md", detail: nil)]
            answer.checkedDates = ["1. November 2026"]
            answer.session = PiSession.macSession
        }
        var messages = [ChatMessage(role: .user, text: "Wo ist meine aktuelle ETF-Übersicht und was steht drin?"), answer]
        if !answering && !failed && !limited {
            messages += [ChatMessage(role: .user, text: "Bis wann muss ich hier etwas tun?", files: ["/Users/me/Downloads/Brief-Stadtwerke.pdf"]), letter]
        }
        let first = Conversation(id: "c1", title: "Wo ist meine aktuelle ETF-Übersicht?", updated: now, messages: messages)
        return [
            first,
            Conversation(id: "c2", title: "Frist im Brief vom Finanzamt", updated: now.addingTimeInterval(-3600 * 5), messages: [
                ChatMessage(role: .user, text: "Bis wann?", files: ["/Users/me/Downloads/Finanzamt.pdf"]),
                ChatMessage(role: .assistant, text: "Einspruch bis **16. Dezember 2026**, steht auf Seite 2."),
            ]),
            Conversation(id: "c3", title: "Fotos vom Umzug als PDF", updated: now.addingTimeInterval(-3600 * 30), messages: [
                ChatMessage(role: .user, text: "", files: ["/Users/me/Desktop/IMG_2041.jpeg"]),
                ChatMessage(role: .assistant, text: "Fertig: ein PDF mit 12 Seiten, 3,1 MB."),
            ]),
            Conversation(id: "c4", title: "Termine nächste Woche", updated: now.addingTimeInterval(-3600 * 24 * 4), messages: [
                ChatMessage(role: .assistant, text: "Drei Termine: Montag Zahnarzt, Mittwoch Elternabend, Freitag Werkstatt."),
            ]),
            Conversation(id: "c5", title: "Kündigungsfrist Mietvertrag", updated: now.addingTimeInterval(-3600 * 24 * 20), messages: [
                ChatMessage(role: .assistant, text: "Drei Monate zum Monatsende, § 4 Absatz 2."),
            ], pinned: true),
        ]
    }
}

extension ChatModel {
    /// Snapshots only: show sample conversations without touching the saved ones.
    func showSample(_ conversations: [Conversation], current: String?, answering: Bool, starting: Bool = false,
                    writing: Bool = false, waiting: TimeInterval? = nil) {
        replaceForSnapshot(conversations, current: current, answering: answering, starting: starting, writing: writing, waiting: waiting)
    }
}
