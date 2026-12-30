import AppKit
import PiRPC
import PippaCore

/// `Pippa --snapshot-island <folder>`: renders Pippa Island in each state, at a notch and under a menu bar symbol, in
/// front of a neutral background as PNGs. Uses the real island view and geometry with made-up conversations; nothing is
/// read from or written to the person's conversations.
@MainActor
enum IslandSnapshots {
    static func run(into folder: URL) async -> Int32 {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSApp.setActivationPolicy(.accessory)
        let originalInference = SettingsModel.shared.inferenceSettings
        defer { SettingsModel.shared.showForSnapshot(originalInference) }
        SettingsModel.shared.showForSnapshot(InferenceSettings())
        let chat = ChatModel.shared, setup = SetupModel.shared, island = Island.shared, approvals = Approvals.shared
        setup.showForSnapshot(.ready(adoptedFrom: nil))
        // For You off: no nudge from this Mac in any scene but the one made for it.
        ProactivityCoordinator.shared.configureForSnapshot(enabled: false)
        // A presenter without a window: the sample question waits in `Approvals` instead of an alert.
        approvals.present("snapshot")
        func status(questions: Int = 0, flash: ChatModel.Unseen? = nil) -> IslandStatus {
            IslandStatus.current(chat: chat, setup: setup, questions: questions, flash: flash, targeted: false)
        }
        var question: Task<PiUIResponse, Never>?
        // Name, whether the island is open, and how to set it up.
        let scenes: [(String, Bool, () async -> Void)] = [
            ("rest", false, {
                chat.showSample(sample(.answered), current: "s1", answering: false)
                island.showForSnapshot(status())
            }),
            ("working", false, {
                chat.showSample(sample(.working), current: "s1", answering: true)
                island.showForSnapshot(status())
            }),
            ("needs-you-compact", false, {
                question = Task { await approvals.ask(sampleQuestion) }
                for _ in 0..<5 { await Task.yield() }
                island.showForSnapshot(status(questions: approvals.questions.count))
            }),
            ("needs-you", true, {}),
            ("done", false, {
                approvals.cancelAll()
                _ = await question?.value
                chat.showSample(sample(.answered), current: "s1", answering: false)
                island.showForSnapshot(status(flash: .answer))
            }),
            // A command Pippa wants to run: the whole command shows before Allow.
            ("needs-you-command", true, {
                question = Task { await approvals.ask(commandQuestion) }
                for _ in 0..<5 { await Task.yield() }
                island.showForSnapshot(status(questions: approvals.questions.count))
            }),
            // mail_send's card: its own buttons, and the whole mail scrolling inside the island.
            ("needs-you-send", true, {
                approvals.cancelAll()
                _ = await question?.value
                question = Task { await approvals.ask(sendQuestion) }
                for _ in 0..<5 { await Task.yield() }
                island.showForSnapshot(status(questions: approvals.questions.count))
            }),
            // A recipient list longer than the island: it must visibly go on below before Send.
            ("needs-you-send-recipients", true, {
                approvals.cancelAll()
                _ = await question?.value
                question = Task { await approvals.ask(sendManyQuestion) }
                for _ in 0..<5 { await Task.yield() }
                island.showForSnapshot(status(questions: approvals.questions.count))
            }),
            // A step in another app, with the longer yes as a third button.
            ("needs-you-app-use", true, {
                approvals.cancelAll()
                _ = await question?.value
                Snapshots.askAppUse(.step)
                for _ in 0..<100 where approvals.questions.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
                approvals.present("snapshot")
                question = nil
                island.showForSnapshot(status(questions: approvals.questions.count))
            }),
            // A choice of three, and a text answer: "Open Pippa" gets its own row under them.
            ("needs-you-select", true, {
                approvals.cancelAll()
                _ = await question?.value
                question = Task { await approvals.ask(selectQuestion) }
                for _ in 0..<5 { await Task.yield() }
                island.showForSnapshot(status(questions: approvals.questions.count))
            }),
            // Pippa's `ask` with four choices and "Something else…": four direct rows plus an inline free-text field.
            ("needs-you-select-long", true, {
                approvals.cancelAll()
                _ = await question?.value
                question = Task { await approvals.ask(selectLongQuestion) }
                for _ in 0..<5 { await Task.yield() }
                island.showForSnapshot(status(questions: approvals.questions.count))
            }),
            ("needs-you-text", true, {
                approvals.cancelAll()
                _ = await question?.value
                question = Task { await approvals.ask(textQuestion) }
                for _ in 0..<5 { await Task.yield() }
                island.showForSnapshot(status(questions: approvals.questions.count))
            }),
            ("needs-you-password", true, {
                approvals.cancelAll()
                _ = await question?.value
                question = Task { await approvals.ask(passwordQuestion) }
                for _ in 0..<5 { await Task.yield() }
                island.showForSnapshot(status(questions: approvals.questions.count))
            }),
            ("failed", false, {
                approvals.cancelAll()
                _ = await question?.value
                chat.showSample(sample(.failed), current: "s1", answering: false)
                island.showForSnapshot(status(flash: .failed))
            }),
            ("downloading", false, {
                // Built directly: an online AI chosen on this Mac would hide the setup from `IslandStatus.current`.
                island.showForSnapshot(IslandStatus(tone: .working, label: T("Loading my AI · %lld %%", table: "App", 42), progress: 0.42))
            }),
            // Charts fit the panel; a drawing is a line that opens the window.
            ("answer-charts", true, {
                chat.showSample(Snapshots.sampleCharts(island: true), current: "charts", answering: false)
                island.showForSnapshot(status(flash: .answer), fresh: chat.conversations.first?.messages.last?.id)
            }),
            ("answer-draft", true, {
                chat.showSample(Snapshots.sampleMailDraft(), current: "draft", answering: false)
                island.showForSnapshot(status(flash: .answer), fresh: chat.conversations.first?.messages.last?.id)
            }),
            ("answer-draft-text", true, {
                chat.showSample(Snapshots.sampleDraftText(), current: "text", answering: false)
                island.showForSnapshot(status(flash: .answer), fresh: chat.conversations.first?.messages.last?.id)
            }),
            // The steps the window offers under it, here too.
            ("answer-steps", true, {
                chat.showSample(Snapshots.sampleNextSteps(), current: "next", answering: false)
                chat.offerNextSteps(in: "next")
                island.showForSnapshot(status(flash: .answer), fresh: chat.conversations.first?.messages.last?.id)
            }),
            // An answer not seen yet: the island shows what she found, without what she said on the way.
            ("open", true, {
                chat.showSample(sample(.answered), current: "s1", answering: false)
                island.showForSnapshot(status(), fresh: chat.conversations.first?.messages.last?.id)
            }),
            // Seen already: the island starts empty, with the latest conversation one click away.
            ("open-recent", true, {
                chat.showSample(sample(.answered), current: "s1", answering: false)
                island.showForSnapshot(status())
            }),
            // Older than ten minutes: a new question starts fresh; the row (or ↑) goes on with it in the island.
            ("open-recent-older", true, {
                chat.showSample(sample(.answered).map { var c = $0; c.updated = Date().addingTimeInterval(-25 * 60); return c },
                                current: "s1", answering: false)
                island.showForSnapshot(status())
            }),
            ("open-recent-continue", true, { island.continuing = "s1" }),
            ("open-working", true, {
                island.continuing = nil
                chat.showSample(sample(.working), current: "s1", answering: true)
                island.showForSnapshot(status())
            }),
            // No step running: her thinking at the end of the chain, then the answer as it is written.
            ("open-thinking", true, {
                chat.showSample(sample(.thinking), current: "s1", answering: true)
                island.showForSnapshot(status())
            }),
            ("open-writing", true, {
                chat.showSample(sample(.writing), current: "s1", answering: true, writing: true)
                island.showForSnapshot(status())
            }),
            ("writing", false, {}),
            // The online AI said "too many requests": the wing counts down until Pi tries again.
            ("rate-limit-wait", false, {
                chat.showSample(sample(.thinking), current: "s1", answering: true, waiting: 42)
                island.showForSnapshot(status())
            }),
            ("rate-limit-wait-open", true, {}),
            // A file dragged toward the island, then over its tray.
            ("drop-tray", true, {
                chat.showSample(sample(.answered), current: "s1", answering: false)
                island.showForSnapshot(status(), dropMode: true)
            }),
            ("drop-tray-pdf", true, {
                island.showForSnapshot(status(), dropMode: true, dragPreview: IslandDragPreview(count: 3, kind: .pdfReady))
            }),
            ("drop-tray-over", true, { DropFeedback.island.targeted = true }),
            // Files dropped onto the notch: thumbnail shelf + smart 1-tap action pills.
            ("drop-shelf", true, {
                DropFeedback.island.targeted = false
                chat.showSample([], current: nil, answering: false)
                let tmp = folder.appendingPathComponent("island-fixtures", isDirectory: true)
                try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
                let pdfURL = tmp.appendingPathComponent("Stadtwerke-Rechnung.pdf")
                let jpgURL = tmp.appendingPathComponent("Beleg-Foto.jpg")
                try? Data("sample".utf8).write(to: pdfURL)
                try? Data("sample".utf8).write(to: jpgURL)
                chat.attachments = [pdfURL, jpgURL]
                island.showForSnapshot(status())
            }),
            // Completed One PDF right in the notch: draggable card with Open and Show in Finder.
            ("pdf-ready", true, {
                chat.attachments = []
                let pdfURL = folder.appendingPathComponent("island-fixtures/Stadtwerke-Rechnung.pdf")
                let card = PreparedFilesCard(jobID: UUID(), files: [pdfURL], pageCount: 4, totalBytes: 1_240_000, sizeLimitBytes: nil, withinLimit: nil, note: "")
                var answer = ChatMessage(role: .assistant, text: "")
                answer.cards = [.preparedFiles(card)]
                let convo = Conversation(id: "pdf", title: "One PDF", updated: Date(), messages: [ChatMessage(role: .user, text: "Make one PDF"), answer])
                chat.showSample([convo], current: "pdf", answering: false)
                island.showForSnapshot(status(flash: .answer), fresh: answer.id)
            }),
            // Clean idle open state with glanceable quick pills and ready-in-For-You pill.
            ("open-idle-quick", true, {
                chat.showSample([], current: nil, answering: false)
                chat.frontApp = "Mail"
                ProactivityCoordinator.shared.configureForSnapshot(enabled: true, activeNudge: nil, openMatters: [sampleNudge, sampleSecond])
                island.showForSnapshot(status())
            }),
            // What tasks ended with or ask, in one card.
            ("tasks-news", true, {
                chat.frontApp = nil
                chat.showSample([], current: nil, answering: false)
                ProactivityCoordinator.shared.configureForSnapshot(enabled: false)
                TaskEngine.shared.showSample([], news: Snapshots.sampleTasks().filter { [.needsYou, .done].contains($0.latest?.state) })
                island.showForSnapshot(status())
            }),
            // A calm notice waiting in the island, with a second one in For You.
            ("proactive-nudge", true, {
                chat.frontApp = nil
                DropFeedback.island.targeted = false
                chat.showSample([], current: nil, answering: false)
                let nudge = sampleNudge
                TaskEngine.shared.showSample([])
                ProactivityCoordinator.shared.configureForSnapshot(enabled: true, activeNudge: nudge, openMatters: [nudge, sampleSecond])
                island.showForSnapshot(status())
            }),
        ]
        let only = ProcessInfo.processInfo.environment["PIPPA_SNAPSHOT_ONLY"]?.split(separator: ",").map(String.init)
        for (name, open, prepare) in scenes + selectionScenes(folder, status: { status(flash: $0) }) {
            await prepare()
            if let only, !only.contains(where: name.hasPrefix) { continue }
            for notch in [true, false] {
                await render(notch: notch, open: open, status: island.status,
                             to: folder.appendingPathComponent("\(name)-\(notch ? "notch" : "menubar").png"))
            }
            // Without another notch tool in front of the open island.
            if open && ["open", "open-writing", "needs-you"].contains(name) {
                await render(notch: true, open: true, tool: false, status: island.status,
                             to: folder.appendingPathComponent("\(name)-notch-alone.png"))
            }
        }
        DropFeedback.island.targeted = false
        ProactivityCoordinator.shared.configureForSnapshot(enabled: false)
        IslandSelection.shared.show(.nothing)
        IslandActivities.shared.show()
        island.showForSnapshot(status())
        approvals.dismiss("snapshot")
        print(folder.path)
        return 0
    }

    // MARK: Selected text, the next event, a finished file

    private static var german: Bool { Bundle.module.preferredLocalizations.first == "de" }

    /// A made-up paragraph and its shorter version, in the language of the pictures.
    private static var paragraph: (long: String, short: String) {
        german ? ("Leider müssen wir Ihnen mitteilen, dass sich die Lieferung der bestellten Regale aufgrund von Verzögerungen bei unserem Zulieferer voraussichtlich um etwa zwei Wochen nach hinten verschieben wird.",
                  "Die Regale kommen etwa zwei Wochen später, weil unser Zulieferer im Verzug ist.")
            : ("Unfortunately we have to inform you that the delivery of the shelves you ordered will probably be postponed by around two weeks because of delays at our supplier.",
               "Your shelves will arrive about two weeks late because our supplier is behind.")
    }

    static func selected(_ text: String? = nil, app: String = "TextEdit", placing: SelectedText.Placing = .possible(formatted: false)) -> SelectedText {
        let text = text ?? paragraph.long
        return SelectedText(app: FrontApp(name: app, bundleID: "example." + app, pid: 1), element: SelectionHandle(UUID()), text: text,
                            range: NSRange(location: 0, length: text.utf16.count), placing: placing)
    }

    private static func selectionScenes(_ folder: URL, status: @escaping (ChatModel.Unseen?) -> IslandStatus) -> [(String, Bool, () async -> Void)] {
        let chat = ChatModel.shared, island = Island.shared, model = IslandSelection.shared, activities = IslandActivities.shared
        func clean() {
            ProactivityCoordinator.shared.configureForSnapshot(enabled: false)
            chat.showSample([], current: nil, answering: false)
            chat.frontApp = nil; chat.draft = ""; chat.attachments = []
            model.show(.nothing); activities.show()
            island.showForSnapshot(status(nil))
        }
        func reading(_ found: SelectionDesk.Reading, app: String = "TextEdit", note: IslandSelection.Note? = nil) {
            clean()
            model.show(found, app: app, note: note)
        }
        /// The finished answer about a selection.
        func result(_ text: SelectedText, _ task: SelectionTask = .shorten, answer: String? = nil, note: IslandSelection.Note? = nil) {
            clean()
            let question = ChatMessage(role: .user, text: IslandSelection.words(task))
            let answer = ChatMessage(role: .assistant, text: answer ?? "```draft\n\(paragraph.short)\n```")
            chat.showSample([Conversation(id: "selection", title: "Shelves", updated: Date(), messages: [question, answer])], current: "selection", answering: false)
            model.show(.nothing, app: text.app.name, job: .init(selection: text, task: task, conversation: "selection"), note: note)
            island.showForSnapshot(status(.answer), fresh: answer.id)
        }
        func event(_ minutes: Int, link: String? = "https://meet.google.com/abc-defg-hij", title: String? = nil) -> Island.Upcoming {
            let start = Date().addingTimeInterval(Double(minutes) * 60)
            return .init(event: IslandEvent(CalendarEvent(id: "e", title: title ?? (german ? "Abstimmung Regale" : "Shelves: next steps"), start: start, end: start.addingTimeInterval(1800),
                                                          calendar: "", location: german ? "Besprechungsraum 3" : "Meeting room 3", url: link)), minutes: minutes)
        }
        func closed(_ activity: IslandActivity, names: Bool = false) {
            clean()
            island.showForSnapshot(IslandStatus.words(for: activity, chat: chat, names: names))
        }
        let long = String(repeating: paragraph.long + " ", count: 6)
        let file = folder.appendingPathComponent("island-fixtures/\(german ? "Angebot Regale" : "Shelves offer").pdf")
        return [
            ("selection", true, { reading(.text(selected())) }),
            ("selection-long", true, { reading(.text(selected(long, app: "Microsoft Word for the Whole Family"))) }),
            ("selection-own-words", true, { reading(.text(selected())); chat.draft = german ? "freundlicher und mit neuem Termin" : "friendlier, and suggest a new date" }),
            ("selection-needs-access", true, { reading(.needsAccess) }),
            ("selection-asks", true, { reading(.asks(team: "x"), app: "Example Writer") }),
            ("selection-asks-unsigned", true, { reading(.asks(team: nil), app: "Example Writer") }),
            ("selection-refused", true, { reading(.refused(.commands), app: "Terminal") }),
            ("selection-password", true, { reading(.secret) }),
            ("selection-too-long", true, { reading(.tooLong(20_000)) }),
            ("selection-result", true, { result(selected()) }),
            ("selection-result-long", true, { result(selected(long), .rewrite, answer: "```draft\n\(long)\n\n\(long)\n```") }),
            ("selection-result-formatted", true, { result(selected(placing: .possible(formatted: true))) }),
            ("selection-result-not-allowed", true, { result(selected(app: "Example Browser", placing: .notAllowed)) }),
            ("selection-result-no-block", true, { result(selected(), answer: "Sure! Here is a shorter version:\n\n\(paragraph.short)\n\nShall I make it friendlier?") }),
            ("selection-result-changed", true, { result(selected(), note: .problem(.changed)) }),
            ("selection-result-goes-on", true, { result(selected(), answer: "```draft Dear Ms Kim,\n\(paragraph.short)\n```\nKind regards") }),
            ("selection-result-unclear", true, { result(selected(), note: .problem(.unclear(app: "Example Notes", old: "x"))) }),
            ("selection-reply", true, { result(selected(), .reply) }),
            ("selection-explained", true, { result(selected(), .explain, answer: paragraph.short) }),
            ("selection-replaced", true, { reading(.nothing, note: .placed(PlacedText(app: selected().app, element: SelectionHandle(1), place: NSRange(), text: "", before: ""))) }),
            ("selection-undone", true, { reading(.nothing, note: .undone(app: "TextEdit")) }),
            ("selection-undo-elsewhere", true, { reading(.nothing, note: .problem(.undoElsewhere(PlacedText(app: selected().app, element: SelectionHandle(1), place: NSRange(), text: "", before: "")))) }),
            ("selection-undo-gone", true, { reading(.nothing, note: .problem(.undoGone(app: "TextEdit", old: ""))) }),
            ("selection-undo-unclear", true, { reading(.nothing, note: .problem(.undoUnclear(app: "TextEdit", old: ""))) }),
            ("selection-undo-changed", true, { reading(.nothing, note: .problem(.undoChanged(app: "TextEdit", old: ""))) }),
            ("event-closed", false, { closed(.event(event(8).event, minutes: 8)) }),
            ("event-closed-now", false, { closed(.event(event(0).event, minutes: 0)) }),
            ("event-closed-names", false, { closed(.event(event(8, title: "Quarterly planning with the whole team and guests").event, minutes: 8), names: true) }),
            ("event", true, { clean(); island.showForSnapshot(status(nil), upcoming: event(8)) }),
            ("event-no-link", true, { clean(); island.showForSnapshot(status(nil), upcoming: event(4, link: nil)) }),
            ("event-own-link", true, { clean(); island.showForSnapshot(status(nil), upcoming: event(6, link: "https://accounts.google.com.termine.praxis.example/t/1")) }),
            ("event-own-link-while-working", true, { clean(); chat.showSample(sample(.working), current: "s1", answering: true); island.showForSnapshot(status(nil), upcoming: event(3, link: "https://accounts.google.com.termine-und-anmeldung.example/t/1", title: "Quarterly planning with the whole team and guests")) }),
            ("event-while-working", true, { clean(); chat.showSample(sample(.working), current: "s1", answering: true); island.showForSnapshot(status(nil), upcoming: event(3)) }),
            ("event-and-selection", true, { reading(.text(selected())); island.showForSnapshot(status(nil), upcoming: event(9, title: "Quarterly planning with the whole team and guests")) }),
            ("file-closed", false, { closed(.file(file)) }),
            ("notice-closed", false, { closed(.notice(title: sampleNudge.title)) }),
            ("notice-closed-names", false, { closed(.notice(title: sampleNudge.title), names: true) }),
            ("file", true, {
                clean()
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? Data("sample".utf8).write(to: file)
                var answer = ChatMessage(role: .assistant, text: german ? "Das Angebot liegt in deinen Dokumenten." : "The offer is in your Documents folder.")
                answer.cards = [.savedDocument(SavedDocumentCard(run: UUID(), path: file.path, folder: "Documents", bytes: 48_000, pages: 2))]
                chat.showSample([Conversation(id: "file", title: "Offer", updated: Date(), messages: [ChatMessage(role: .user, text: "Offer"), answer])], current: "file", answering: false)
                island.showForSnapshot(status(.answer), fresh: answer.id)
            }),
        ]
    }

    /// The morning brief as the island shows it (made-up appointments).
    private static var sampleNudge: ProactiveMatter {
        ProactiveMatter(kind: .morningBrief, matterKey: "snapshot-brief", sourceRef: "snapshot", sourceVersion: "1",
                        title: "Your Thursday: 3 appointments",
                        summary: "09:30 Dentist, Hauptstraße 12\n13:00 Lunch with Anna\n17:30 Parents’ evening\nDue today: renew the parking permit.",
                        preparedPrompt: "Help me plan my Thursday.",
                        createdAt: Date().addingTimeInterval(-20 * 60), updatedAt: Date().addingTimeInterval(-20 * 60))
    }

    private static var sampleSecond: ProactiveMatter {
        ProactiveMatter(kind: .calendarChange, matterKey: "snapshot-calendar", sourceRef: "snapshot", sourceVersion: "1",
                        title: "Team meeting moved to 15:00", summary: "Friday’s team meeting now starts an hour later.",
                        preparedPrompt: "What changes for my Friday?")
    }

    /// `tool`: another notch tool shows right of the housing, like tinyStats, in front of the island.
    static func render(notch: Bool, open: Bool, tool: Bool = true, status: IslandStatus, to file: URL) async {
        // Tall enough for the longest panel: a real screen has the room, so a cut-off lower edge would be this picture's.
        let size = NSSize(width: 640, height: open ? 560 : 110)
        let barHeight: CGFloat = notch ? 32 : 24
        let canvas = Canvas(frame: NSRect(origin: .zero, size: size))
        canvas.barHeight = barHeight
        let placement: IslandPlacement
        if notch {
            let housing = CGRect(x: ((size.width - 185) / 2).rounded(), y: size.height - barHeight, width: 185, height: barHeight)
            canvas.housing = housing
            placement = .notch(housing: housing, screen: canvas.bounds)
        } else {
            let anchor = CGRect(x: size.width - 150, y: size.height - barHeight, width: 30, height: barHeight)
            let mark = MarkNSView(size: 18, monochromeIdle: true)
            mark.frame = NSRect(x: anchor.midX - 9, y: anchor.midY - 9, width: 18, height: 18)
            mark.setState(status.tone == .done || status.tone == .rest ? .ruht : status.markState)
            mark.setWriting(status.writing)
            canvas.addSubview(mark)
            placement = .menuBar(anchor: anchor, visible: CGRect(x: 0, y: 0, width: size.width, height: size.height - barHeight))
        }
        let window = SnapshotWindow(contentRect: canvas.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = canvas
        var height: CGFloat = 200
        var view: IslandView?
        func layout() {
            guard let view else { return }
            let width = status.showsCompact ? (notch ? status.wingWidth : status.capsuleWidth) : nil
            let compact = width.map { IslandGeometry.compact(placement, width: $0) } ?? IslandGeometry.rest(placement)
            let openRect = IslandGeometry.open(placement, contentHeight: ceil(height))
            let frame = IslandGeometry.windowFrame(placement, covering: [compact] + (open ? [openRect] : []))
            view.frame = frame
            view.show(placement, compactShape: compact, compactTarget: compact, compactAlpha: width == nil && !notch ? 0 : 1,
                      open: open ? 1 : 0, openRect: openRect, origin: frame.origin)
        }
        view = IslandView(island: .shared) { measured in
            guard abs(measured - height) > 0.5 else { return }
            height = measured
            layout()
        }
        if let view { canvas.addSubview(view) }
        if notch && tool, let housing = canvas.housing {
            // tinyStats' real wing: it starts 36.5 pt inside the housing and is 118 pt wide.
            canvas.addSubview(NotchTool(frame: NSRect(x: housing.maxX - 36.5, y: housing.minY, width: 118, height: housing.height)))
        }
        layout()
        window.setFrameOrigin(NSPoint(x: -4000, y: -4000))
        window.orderFrontRegardless()
        // Let SwiftUI lay out and report the panel's height before drawing.
        for _ in 0..<6 { try? await Task.sleep(for: .milliseconds(120)); canvas.layoutSubtreeIfNeeded(); layout() }
        // Twice the points, like a Retina display.
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = size
        canvas.cacheDisplay(in: canvas.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: file)
        window.orderOut(nil)
    }

    /// A desktop with a menu bar and, for a MacBook, the camera housing.
    private final class Canvas: NSView {
        var barHeight: CGFloat = 24
        var housing: CGRect?
        override func draw(_ dirtyRect: NSRect) {
            NSGradient(starting: NSColor(srgbRed: 0.16, green: 0.20, blue: 0.35, alpha: 1),
                       ending: NSColor(srgbRed: 0.34, green: 0.40, blue: 0.53, alpha: 1))?.draw(in: bounds, angle: -65)
            NSColor.white.withAlphaComponent(0.06).setFill()
            NSRect(x: 0, y: bounds.maxY - barHeight, width: bounds.width, height: barHeight).fill()
            guard let housing else { return }
            NSColor.black.setFill()
            let path = NSBezierPath(roundedRect: housing, xRadius: 10, yRadius: 10)
            path.appendRect(NSRect(x: housing.minX, y: housing.midY, width: housing.width, height: housing.height / 2))
            path.fill()
        }
    }

    /// Another notch tool on the right of the housing, like tinyStats: it stays in front of the open island.
    private final class NotchTool: NSView {
        override func draw(_ dirtyRect: NSRect) {
            NSColor.black.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
            NSColor(srgbRed: 0.5, green: 0.72, blue: 1, alpha: 1).setFill()
            // Its bars right of the housing.
            for (i, h) in [6.0, 9, 13].enumerated() {
                NSBezierPath(roundedRect: NSRect(x: 50 + Double(i) * 8, y: 9, width: 4, height: h), xRadius: 2, yRadius: 2).fill()
            }
        }
    }

    private final class SnapshotWindow: NSWindow {
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    private enum Sample { case answered, working, thinking, writing, failed }

    private static func sample(_ kind: Sample) -> [Conversation] {
        var answer = ChatMessage(role: .assistant, text: """
        Die Nachzahlung von **184,37 €** musst du **bis zum 15. November 2026** überweisen.

        Einwände gehen innerhalb von vier Wochen nach Zugang, also bis **19. November 2026**. Die Abrechnung nennt \
        dafür die Hausverwaltung als Ansprechpartner.

        **Was du tun kannst**
        - Den Betrag bis zum 15. November überweisen
        - Bei Fragen die Hausverwaltung Berger anrufen
        """)
        let search = StepLabel.text(tool: "search_files", arguments: #"{"query":"Stadtwerke"}"#)
        let read = StepLabel.text(tool: "read", arguments: #"{"path":"/Users/me/Downloads/Brief-Stadtwerke.pdf"}"#)
        let now = Date()
        answer.steps = [ChatStep(id: "1", label: search, done: true, started: now.addingTimeInterval(-40), ended: now.addingTimeInterval(-39.6)),
                        ChatStep(id: "2", label: read, done: true, started: now.addingTimeInterval(-39), ended: now.addingTimeInterval(-31))]
        switch kind {
        case .answered:
            // What she said before reading: the chat shows it, the island only what follows.
            answer.lead = "Ich schaue in deine Downloads. ".count
            answer.text = "Ich schaue in deine Downloads.\n\n" + answer.text
        case .working:
            answer.text = ""
            answer.steps[1].done = false
            answer.steps[1].ended = nil
        case .thinking:
            answer.text = ""
            answer.thinking = "Der Brief nennt zwei Daten: die Fälligkeit der Nachzahlung und die Frist für Einwände. "
                + "Die Fälligkeit steht im zweiten Absatz, 15. November. Für den Einwand zählen vier Wochen ab Zugang, "
                + "der Brief kam am 22. Oktober, also bis zum 19. November."
        case .writing:
            answer.text = String(answer.text.prefix(150))
        case .failed:
            answer.text = ""
            answer.error = "Pippa darf deinen Kalender nicht lesen. Erlaube es in den Systemeinstellungen unter Datenschutz & Sicherheit."
        }
        return [Conversation(id: "s1", title: "Frist im Brief der Stadtwerke", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Bis wann muss ich hier etwas tun?", files: ["/Users/me/Downloads/Brief-Stadtwerke.pdf"]), answer,
        ])]
    }

    private static let sampleQuestion = PiUIRequest(
        id: "island-snapshot", method: "confirm", title: "Darf Pippa im Internet suchen?",
        message: "Pippa möchte bei DuckDuckGo suchen nach:\n\n„Widerspruchsfrist Nebenkostenabrechnung“", lasting: .conversation)

    /// The card `mail_send` shows, built by the server's own code from a made-up long draft with Cc and Bcc.
    private static var sendQuestion: PiUIRequest {
        let body = "Hallo Anna,\n\npasst dir Freitag um 10 Uhr für die Übergabe der Wohnung?\n\n"
            + (1...6).map { "Punkt \($0): Zählerstände ablesen, Fotos der Räume machen und die Nebenkostenabrechnung durchgehen." }.joined(separator: "\n")
            + "\n\nViele Grüße\nTobias"
        let card = PippaMCPWriteTools.sendCard(MailOutgoing(
            sender: "Beispiel <ich@example.org>", subject: "Wohnungsübergabe am Freitag", body: body,
            to: ["anna@example.org", "ben.mitbewohner@example.org"], cc: ["hausverwaltung@example.org"], bcc: ["archiv@example.org"],
            attachments: ["Protokoll.pdf"]))
        return PiUIRequest(id: "island-snapshot-send", method: "confirm", title: card.title, message: card.message,
                           options: [card.declineLabel, card.confirmLabel].compactMap { $0 })
    }

    /// The same card to 30 people.
    private static var sendManyQuestion: PiUIRequest {
        let card = PippaMCPWriteTools.sendCard(MailOutgoing(
            sender: "Beispiel <ich@example.org>", subject: "Hoffest am Samstag", body: "Hallo zusammen,\n\nbis Samstag!",
            to: (1...30).map { "nachbar\($0)@example.org" }))
        return PiUIRequest(id: "island-snapshot-send-many", method: "confirm", title: card.title, message: card.message,
                           options: [card.declineLabel, card.confirmLabel].compactMap { $0 })
    }

    private static let selectQuestion = PiUIRequest(
        id: "island-snapshot-select", method: "select", title: "Welche Datei soll Pippa lesen?", message: "",
        options: ["Brief-Stadtwerke.pdf", "Nebenkosten-2025.pdf", "Mietvertrag.pdf"])

    private static let selectLongQuestion = PiUIRequest(
        id: "island-snapshot-select-long", method: "select", title: "Was meinst du mit „aufräumen“ in deinem Downloads-Ordner?",
        message: "", options: ["In diese 5 thematischen Projektordner sortieren", "Alles in einen einzigen Hauptordner verschieben",
                               "Die Dateien im Downloads-Ordner nach Alphabet sortieren",
                               "Mir selbst sagen, welche Dateien/Ordner gelöscht werden sollen", "Etwas anderes …"])

    private static let textQuestion = PiUIRequest(
        id: "island-snapshot-text", method: "input", title: "Wie soll der Ordner heißen?",
        message: "Pippa legt einen neuen Ordner in Dokumente an.", placeholder: "Name des Ordners", prefill: "Steuer 2026")

    private static let passwordQuestion = PiUIRequest(
        id: "island-snapshot-password", method: "password", title: "Passwort für „Kontoauszug-November.pdf“",
        message: "Bleibt auf diesem Mac. Die KI bekommt es nie zu sehen.", placeholder: "Passwort")

    /// As shell.ts asks before a write (`grantAskText`).
    static let commandQuestion = PiUIRequest(
        id: "island-snapshot-command", method: "confirm", title: "Darf Pippa deine Dateien ändern?",
        message: "Pippa möchte in Dokumente/Steuer Bilder umwandeln oder bearbeiten. Nicht von allen Dateien kann sie vorher eine Kopie anlegen. "
            + "Dein Ja gilt für diese ganze Antwort: Pippa kann dann in deinen Ordnern Dateien anlegen und ändern, aber nicht löschen."
            + "\n\nBefehl:\nfor f in ~/Documents/Steuer/2026/Belege/*.heic; do n=$(basename \"$f\" .heic); "
            + "sips -s format jpeg \"$f\" --out ~/Documents/Steuer/2026/Belege/\"$n.jpg\"; done; ls -la ~/Documents/Steuer/2026/Belege | head -40", lasting: .answer)
}
