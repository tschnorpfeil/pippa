import AppKit
import PiRPC
import PippaCore
import PDFKit
import ScreenCaptureKit
import SwiftUI

/// `Pippa --snapshot <folder>`: renders the chat window with sample conversations, light and dark, as PNGs. For
/// checking the layout without screen access; nothing is read from or written to the person's conversations.
/// With `PIPPA_SNAPSHOT_LIVE=1` the window server draws each window, Liquid Glass included, and ScreenCaptureKit takes
/// it from Pippa's own windows, which needs no Screen Recording permission. Only a 2-point edge of each window shows.
@MainActor
enum Snapshots {
    private static var fixtureDirectory: URL?
    static let live = ProcessInfo.processInfo.environment["PIPPA_SNAPSHOT_LIVE"] == "1"
    /// Live captures that failed: the run then ends with 1, and no older PNG stands in for them.
    private static var failed: [String] = []
    static func run(into folder: URL) async -> Int32 {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        Theme.drawsGlass = live
        // Local-only default in memory for deterministic snapshots (never touches disk).
        let originalInference = SettingsModel.shared.inferenceSettings
        defer { SettingsModel.shared.showForSnapshot(originalInference) }
        SettingsModel.shared.showForSnapshot(InferenceSettings())
        // Calm notices off in every scene but the ones made for them: nothing from this Mac's routines shows.
        ProactivityCoordinator.shared.configureForSnapshot(enabled: false)
        if ProcessInfo.processInfo.environment["PIPPA_SNAPSHOT_PROVIDERS_ONLY"] == "1" {
            let setup = SetupModel.shared
            setup.showForSnapshot(.ready(adoptedFrom: nil))
            for dark in [false, true] {
                await render(SettingsView(tab: .ai, settings: .shared, setup: setup), size: NSSize(width: SettingsWindow.width, height: 820), dark: dark,
                             to: folder.appendingPathComponent("providers-\(dark ? "dark" : "light").png"))
            }
            setup.showForSnapshot(.askDownload(bytes: 5_400_000_000))
            await render(SettingsView(tab: .ai, settings: .shared, setup: setup), size: NSSize(width: SettingsWindow.width, height: 820), dark: false,
                         to: folder.appendingPathComponent("providers-first-run.png"))
            let preview = PiProviderSettingsModel()
            preview.providers = (try? JSONDecoder().decode([PiProvider].self, from: Data(#"[{"id":"openrouter","name":"OpenRouter","configured":false,"methods":[],"models":[]}]"#.utf8))) ?? []
            preview.selectedID = "openrouter"
            preview.prompt = try? JSONDecoder().decode(PiProviderEvent.self, from: Data(#"{"event":"prompt","id":"key","type":"secret","message":"API key","placeholder":"Enter API key"}"#.utf8))
            await render(ProviderLoginSheet(provider: preview), size: NSSize(width: 520, height: 400), dark: false,
                         to: folder.appendingPathComponent("provider-login.png"))
            // First run: the choice with a draft already typed (it stays), a Mac that can't run the AI, and the
            // online sheet's steps. Made-up providers; nothing signs in or downloads.
            let chat = ChatModel.shared
            chat.showSample([], current: nil, answering: false)
            chat.draft = "Fasse meinen Mietvertrag zusammen"
            let firstRun: [(String, PiSetupState)] = [
                ("first-run-choice", .askDownload(bytes: 5_400_000_000)),
                ("first-run-downloading", .downloading(progress: 0.42, remaining: 380)),
                ("first-run-unsupported", .failed(PiSetupProblem(message: "This Mac has too little memory to run the AI itself.",
                                                                 details: "No local model fits this Mac", canRetry: false))),
            ]
            for (name, state) in firstRun {
                setup.showForSnapshot(state)
                for dark in [false, true] {
                    await render(ChatView(chat: chat, setup: setup, inspector: false), size: NSSize(width: 1240, height: 760), dark: dark,
                                 to: folder.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
                }
            }
            chat.draft = ""
            let catalog = #"[{"id":"openai","name":"OpenAI","configured":true,"methods":[{"id":"oauth","name":"ChatGPT Plus/Pro"},{"id":"api_key","name":"API key"}],"models":[{"id":"gpt-old","name":"GPT Old"},{"id":"gpt-best","name":"GPT Best"}],"defaultModel":"gpt-best"},{"id":"anthropic","name":"Anthropic","configured":false,"methods":[{"id":"oauth","name":"Claude Pro/Max"},{"id":"api_key","name":"API key"}],"models":[]},{"id":"openrouter","name":"OpenRouter","configured":false,"methods":[{"id":"api_key","name":"API key"}],"models":[]},{"id":"custom","name":"Custom","configured":false,"methods":[],"models":[]}]"#
            let providers = (try? JSONDecoder().decode([PiProvider].self, from: Data(catalog.utf8))) ?? []
            let sheets: [(String, String?, String?)] = [
                ("online-setup-choose", nil, nil), ("online-setup-sign-in", "anthropic", nil),
                ("online-setup-activate", "openai", nil), ("online-setup-error", "anthropic", T("The connection didn’t work. Please try again.", table: "Settings")),
            ]
            setup.showForSnapshot(.downloading(progress: 0.42, remaining: 380))
            for (name, picked, problem) in sheets {
                let model = PiProviderSettingsModel()
                model.providers = providers
                if let picked { model.select(picked) }
                model.problem = problem
                for dark in [false, true] {
                    await render(OnlineSetupSheet(settings: .shared, setup: setup, provider: model, picked: picked, loadsOnAppear: false) {},
                                 size: NSSize(width: 560, height: 460), dark: dark,
                                 to: folder.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
                }
            }
            // The review before sharing (issue #193): made-up texts, Photos set to "Only on this Mac".
            var rules = SourceSharing(); rules.photos = .localOnly
            let destination = ShareDestination(PiModelSelection(providerID: "openai", modelID: "gpt-best", providerName: "OpenAI", modelName: "GPT Best"), recipient: "snapshot-account")
            let plan = SharePlan(destination: destination, question: "Is the notice period in my lease right?", candidates: [
                SharePiece(sources: [.documents], title: "Lease (sample).pdf", text: "§ 4 Notice period\nEither party may end the lease with three months’ notice to the end of a month."),
                SharePiece(sources: [.mail, .calendar], title: T("Pippa’s answer on this Mac", table: "App"),
                           text: "The landlord’s email asks you to confirm by 30 November. Your calendar has nothing that day."),
                SharePiece(sources: [.photos], title: "Picture “Scan 12.jpg”", text: "unused"),
            ], rules: rules)
            chat.review = ShareReview(plan: plan, handoff: false, files: [])
            for dark in [false, true] {
                await render(ShareReviewSheet(chat: chat), size: NSSize(width: 640, height: 720), dark: dark,
                             to: folder.appendingPathComponent("share-review-\(dark ? "dark" : "light").png"))
            }
            chat.review = nil
            await renderMacAccess(into: folder)
            return finish(folder)
        }
        let fixtures = folder.appendingPathComponent("fixtures", isDirectory: true)
        try? FileManager.default.createDirectory(at: fixtures, withIntermediateDirectories: true)
        fixtureDirectory = fixtures
        let image = NSImage(size: NSSize(width: 480, height: 320))
        image.lockFocus()
        NSColor(calibratedRed: 0.82, green: 0.90, blue: 0.96, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 480, height: 320).fill()
        ("Pippa · Preview" as NSString).draw(at: NSPoint(x: 40, y: 145), withAttributes: [.font: NSFont.systemFont(ofSize: 30), .foregroundColor: NSColor.black])
        image.unlockFocus()
        if let data = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: data) {
            try? bitmap.representation(using: .png, properties: [:])?.write(to: fixtures.appendingPathComponent("IMG-2041.png"))
        }
        let pdf = PDFDocument()
        if let page = PDFPage(image: image) { pdf.insert(page, at: 0) }
        pdf.write(to: fixtures.appendingPathComponent("Rechnung-Oktober.pdf"))
        let chat = ChatModel.shared
        let setup = SetupModel.shared
        setup.showForSnapshot(.ready(adoptedFrom: nil))
        // Name, how to set it up, window height, whether "Worked for …" starts open, and whether "About this answer" shows.
        let scenes: [(String, () -> Void, CGFloat, Bool, Bool)] = [
            ("welcome", { chat.showSample([], current: nil, answering: false) }, 760, false, false),
            // Called from Mail or Safari: the open email or page is the first suggestion.
            ("welcome-from-mail", { chat.showSample([], current: nil, answering: false); chat.frontApp = "Mail" }, 760, false, false),
            ("welcome-from-safari", { chat.showSample([], current: nil, answering: false); chat.frontApp = "Safari" }, 760, false, false),
            ("conversation", { chat.showSample(sampleConversations(), current: "c1", answering: false) }, 760, false, false),
            ("context", { chat.showSample(sampleConversations(), current: "c1", answering: false) }, 760, false, true),
            // A document too long to read at once: "About this answer" lists Pippa's notes on it.
            ("context-notes", { chat.showSample(sampleLongDocument() + sampleConversations(), current: "thesis", answering: false) }, 760, false, true),
            ("answering", { chat.showSample(sampleConversations(answering: true), current: "c1", answering: true) }, 760, false, false),
            // The question is out, the AI on this Mac still loads: nothing from Pi yet.
            ("starting", { chat.showSample(sampleConversations(answering: true, starting: true), current: "c1", answering: true, starting: true) }, 760, false, false),
            ("steps", { chat.showSample(sampleConversations(answering: true), current: "c1", answering: true) }, 760, true, false),
            // An online AI with Mac access went through the inbox with a script: one step for all its calls.
            ("steps-script", { chat.showSample(sampleScript() + sampleConversations(), current: "script", answering: false) }, 760, true, false),
            // Words of the answer coming in: her handwriting instead of the mark.
            ("writing", { chat.showSample(sampleConversations(answering: true, writing: true), current: "c1", answering: true, writing: true) }, 760, false, false),
            ("approval", {
                chat.showSample(sampleConversations(answering: true), current: "c1", answering: true)
                askSampleQuestion()
            }, 760, false, false),
            // One-card select question with direct options + inline free-text, plus a persisted answered question above.
            ("ask-select", {
                chat.showSample(sampleAnsweredQuestion() + sampleConversations(), current: "ask", answering: true)
                askSampleSelect()
            }, 760, false, false),
            // A locked PDF: the secure card; the password never reaches the AI or the conversation.
            ("password", {
                chat.showSample(sampleConversations(answering: true), current: "c1", answering: true)
                askSamplePassword()
            }, 760, false, false),
            // mail_draft: expandable unsent Mail draft card (saved + needs-paste states).
            ("mail-draft-card", { chat.showSample(sampleMailDraft() + sampleConversations(), current: "draft", answering: false) }, 920, false, false),
            // mail_send: the card with the draft as Mail has it (a long text scrolls inside the card), then its receipt.
            // A draft that is only text in the answer.
            ("mail-draft-text", { chat.showSample(sampleDraftText(), current: "text", answering: false) }, 760, false, false),
            ("mail-send-card", {
                chat.showSample(sampleConversations(answering: true), current: "c1", answering: true)
                askSampleMailSend()
            }, 900, false, false),
            ("mail-send-receipt", { chat.showSample(sampleMailSend() + sampleConversations(), current: "send", answering: false) }, 760, false, false),
            ("error", { chat.showSample(sampleConversations(failed: true), current: "c1", answering: false) }, 760, false, false),
            // The online AI said "too many requests": Pi waits and tries again, the row counts down.
            ("rate-limit-wait", { chat.showSample(sampleConversations(answering: true, starting: true), current: "c1", answering: true, waiting: 42) }, 760, false, false),
            // Still at its limit after every try: Continue counts down its minute.
            ("rate-limit-continue", { chat.showSample(sampleConversations(limited: true), current: "c1", answering: false) }, 760, false, false),
            ("cards", { chat.showSample(sampleCards() + sampleConversations(), current: "cards", answering: false) }, 1480, false, false),
            // An answer from the web: the pill with the sites stacked, closed and open.
            // Charts in the answer; drawings and HTML need PIPPA_SNAPSHOT_LIVE=1 (the window server draws web views).
            ("artifacts-charts", { chat.showSample(sampleCharts(island: false), current: "charts", answering: false) }, 3000, false, false),
            ("artifacts-pages", { chat.showSample(samplePages(), current: "pages", answering: false) }, 1300, false, false),
            ("artifacts-writing", { chat.showSample(sampleDrawing(), current: "drawing", answering: true, writing: true) }, 760, false, false),
            ("web-sources", { chat.showSample(sampleWeb() + sampleConversations(), current: "web", answering: false) }, 760, false, false),
            ("web-sources-open", { chat.showSample(sampleWeb() + sampleConversations(), current: "web", answering: false) }, 760, true, false),
            // One receipt per answer from the run journal: all checked with Undo, unclear after a crash, and after Undo.
            ("run-receipt", { chat.showSample(sampleRuns() + sampleConversations(), current: "runs", answering: false) }, 900, false, false),
            ("setup", {
                chat.showSample([], current: nil, answering: false)
                setup.showForSnapshot(.downloading(progress: 0.42, remaining: 380))
            }, 760, false, false),
            ("setup-failed", {
                chat.showSample([], current: nil, answering: false)
                setup.showForSnapshot(.failed(PiSetupProblem(message: "This Mac has too little memory to run the AI itself.",
                                                             details: "No local model fits this Mac", canRetry: false)))
            }, 760, false, false),
            ("setup-space", {
                chat.showSample([], current: nil, answering: false)
                setup.showForSnapshot(.failed(PiSetupProblem(.notEnoughSpace(bytes: 3_400_000_000))), detailsOpen: true)
            }, 760, false, false),
            ("attachments", {
                setup.showForSnapshot(.ready(adoptedFrom: nil))
                chat.showSample(sampleConversations(), current: nil, answering: false)
                chat.attachments = [fixtures.appendingPathComponent("Rechnung-Oktober.pdf"), fixtures.appendingPathComponent("IMG-2041.png")]
            }, 760, false, false),
        ]
        // PIPPA_SNAPSHOT_ONLY=artifacts draws just the chat scenes whose name starts that way.
        let only = ProcessInfo.processInfo.environment["PIPPA_SNAPSHOT_ONLY"]
        if only?.hasPrefix("app-use") ?? true { await renderAppUse(into: folder) }
        for (name, prepare, height, expandsWork, inspector) in scenes where only.map(name.hasPrefix) ?? true {
            prepare()
            // Let a question asked in `prepare` reach the list before drawing.
            for _ in 0..<5 { await Task.yield() }
            for dark in [false, true] {
                let view = ChatView(chat: chat, setup: setup, inspector: inspector).environment(\.expandsWork, expandsWork)
                let file = folder.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png")
                await render(view, size: NSSize(width: 1240, height: height), dark: dark, to: file)
            }
            chat.attachments = []
            chat.frontApp = nil
            Approvals.shared.cancelAll()
        }
        if only != nil { return finish(folder) }
        // For You: first visit (calm notices off, starter routines), then a day with prepared items and routines.
        let proactivity = ProactivityCoordinator.shared
        chat.showSample([], current: nil, answering: false)
        let deskScenes: [(String, Bool, () -> Void)] = [
            ("for-you-empty", true, {
                proactivity.configureForSnapshot(enabled: false, suggestedTemplates: [.morningBrief, .meetingPrep, .calendarRadar, .reminderRadar, .folderWatch])
            }),
            ("for-you-active", true, {
                proactivity.configureForSnapshot(enabled: true, openMatters: sampleMatters(fixtures), snoozedMatters: sampleSnoozed(),
                                                 routines: sampleRoutines(), recentRuns: sampleRoutineRuns(), deliveredTodayCount: 1,
                                                 nextScheduledSummary: "Evening Preview · Today 18:00", suggestedTemplates: [.reminderRadar])
            }),
            ("welcome-proactive", false, {
                proactivity.configureForSnapshot(enabled: true, openMatters: sampleMatters(fixtures))
            }),
        ]
        for (name, forYou, prepare) in deskScenes {
            prepare()
            for dark in [false, true] {
                await render(ChatView(chat: chat, setup: setup, inspector: false, showingForYou: forYou),
                             size: NSSize(width: 1240, height: forYou ? 1180 : 760), dark: dark,
                             to: folder.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
            }
        }
        for dark in [false, true] {
            await render(RoutineEditorSheet(seed: .fromText("Every weekday at 8:30 check my unread invoices"), onDismiss: {}),
                         size: NSSize(width: 540, height: 640), dark: dark, chrome: false,
                         to: folder.appendingPathComponent("routine-editor-\(dark ? "dark" : "light").png"))
        }
        proactivity.configureForSnapshot(enabled: false)
        // The sites beside "Looked up on 6 sites": stacked at rest, fanned out under the pointer.
        let hosts = ["wetter.com", "dwd.de", "kvb.koeln", "stadt-koeln.de"]
        for dark in [false, true] {
            await render(HStack(spacing: Space.xl) { SiteStack(hosts: hosts, fanned: false); SiteStack(hosts: hosts, fanned: true) }.padding(Space.l),
                         size: NSSize(width: 220, height: 50), dark: dark, chrome: false, fits: true,
                         to: folder.appendingPathComponent("site-stack-\(dark ? "dark" : "light").png"))
        }
        for dark in [false, true] {
            await render(StartingExplanation(), size: NSSize(width: 312, height: 160), dark: dark, chrome: false, fits: true,
                         to: folder.appendingPathComponent("starting-info-\(dark ? "dark" : "light").png"))
        }
        chat.showSample([], current: nil, answering: false)
        setup.showForSnapshot(.ready(adoptedFrom: nil))
        chat.attachments = [fixtures.appendingPathComponent("Rechnung-Oktober.pdf"), fixtures.appendingPathComponent("IMG-2041.png")]
        for width: CGFloat in [640, 860] {
            await render(ChatView(chat: chat, setup: setup, inspector: false), size: NSSize(width: width, height: 520), dark: false,
                         to: folder.appendingPathComponent("attachments-narrow-\(Int(width)).png"))
        }
        chat.attachments = []
        setup.showForSnapshot(.ready(adoptedFrom: nil))
        // One picture per settings page, without the toolbar (offscreen drawing leaves out its glass). Fixed permission
        // states, so the picture doesn't depend on this Mac.
        let permissions = PermissionStatus(sample: [.calendar: .granted, .reminders: .notDetermined, .photos: .denied,
                                                    .contacts: .granted, .notes: .notDetermined,
                                                    .accessibility: .granted, .mail: .unavailable(""),
                                                    .microphone: .notDetermined])
        SavedPasswords.shared.showForSnapshot([.init(id: UUID(), fileName: "Gehaltsabrechnung-Oktober.pdf"), .init(id: UUID(), fileName: "Kontoauszug-November.pdf")])
        for tab in SettingsTab.allCases {
            let page = SettingsView(tab: tab, settings: .shared, setup: setup, permissions: permissions)
            for dark in [false, true] {
                await render(page, size: NSSize(width: SettingsWindow.width, height: 400), dark: dark, chrome: false, fits: true,
                             to: folder.appendingPathComponent("settings-\(tab.rawValue)-\(dark ? "dark" : "light").png"))
            }
        }
        await renderMacAccess(into: folder)
        return finish(folder)
    }

    /// A model switch leaves the earlier grant behind. Use only fixture recipients, even on a signed-in Mac.
    private static func renderMacAccess(into folder: URL) async {
        let chat = ChatModel.shared, setup = SetupModel.shared
        setup.showForSnapshot(.ready(adoptedFrom: nil))
        chat.showSample([], current: nil, answering: false)
        chat.composer = ShareComposer()
        let model = PiModelSelection(providerID: "anthropic", modelID: "claude-sonnet-5-5", providerName: "Anthropic", modelName: "Claude Sonnet 5.5")
        let current = ShareDestination(model, recipient: "snapshot-account")
        let previous = ShareDestination(key: "pi|fixture|other", label: "Previous", provider: "Fixture", recipient: "snapshot-previous")
        for (name, grant) in [("online", previous), ("mac", current)] {
            SettingsModel.shared.showForSnapshot(InferenceSettings(piModel: model, macAccess: grant), destination: current)
            for dark in [false, true] {
                let suffix = "\(name)-\(dark ? "dark" : "light").png"
                await render(SettingsView(tab: .ai, settings: .shared, setup: setup),
                             size: NSSize(width: SettingsWindow.width, height: 400), dark: dark, chrome: false, fits: true,
                             to: folder.appendingPathComponent("settings-ai-\(suffix)"))
                await render(ChatView(chat: chat, setup: setup, inspector: false), size: NSSize(width: 1080, height: 740),
                             dark: dark, to: folder.appendingPathComponent("welcome-\(suffix)"))
            }
        }
    }

    private static func finish(_ folder: URL) -> Int32 {
        print(folder.path)
        guard failed.isEmpty else {
            print("live snapshot failed: \(failed.joined(separator: ", "))")
            return 1
        }
        return 0
    }

    /// Pi asks to search the web while the answer runs. The question goes to Pippa's own list (never the alert): a
    /// presenter is registered first, and no view's `reveal` may bring the real chat window up meanwhile.
    private static func askSampleQuestion() {
        let approvals = Approvals.shared
        for _ in 0..<20 where approvals.hasPresenter { approvals.dismiss("chat") }
        approvals.present("snapshot")
        let request = PiUIRequest(id: "snapshot-web", method: "confirm", title: "Darf Pippa im Internet suchen?",
                                  message: "Pippa möchte bei DuckDuckGo suchen nach:\n\n„aktuelle Kosten MSCI World ETF Sparplan“")
        Task {
            _ = await approvals.ask(request)
            approvals.dismiss("snapshot")
        }
    }

    private static func askSamplePassword() {
        let approvals = Approvals.shared
        for _ in 0..<20 where approvals.hasPresenter { approvals.dismiss("chat") }
        approvals.present("snapshot")
        Task {
            _ = await PippaMCPService.askPassword(.init(fileName: "Kontoauszug-November.pdf", isRetry: false))
            approvals.dismiss("snapshot")
        }
    }

    private static func askSampleSelect() {
        let approvals = Approvals.shared
        for _ in 0..<20 where approvals.hasPresenter { approvals.dismiss("chat") }
        approvals.present("snapshot")
        let request = PiUIRequest(id: "snapshot-select", method: "select", title: "Welchen Kalender meinst du?",
                                  message: "", options: ["Privat", "Arbeit", "Familie", "Etwas anderes …"])
        Task {
            _ = await approvals.ask(request)
            approvals.dismiss("snapshot")
        }
    }

    private static func sampleAnsweredQuestion() -> [Conversation] {
        var reply = ChatMessage(role: .assistant, text: "")
        reply.answeredQuestions = [
            AnsweredQuestion(id: "snapshot-answered", kind: .confirm, title: "Darf Pippa im Internet suchen?",
                             detail: "„aktuelle Kosten MSCI World ETF Sparplan“",
                             answer: "Erlauben", outcome: .allowed, answeredAt: Date()),
        ]
        return [Conversation(id: "ask", title: "Termin eintragen", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Trag bitte am Freitag um 15 Uhr Zahnarzt ein."), reply,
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

    /// The card `mail_send` shows before it sends, built by the server's own code from a made-up draft.
    private static func askSampleMailSend() {
        let approvals = Approvals.shared
        for _ in 0..<20 where approvals.hasPresenter { approvals.dismiss("chat") }
        approvals.present("snapshot")
        let body = "Hallo Anna,\n\npasst dir Freitag um 10 Uhr für die Übergabe der Wohnung? Ich bringe beide Schlüssel und das Protokoll mit.\n\n"
            + (1...6).map { "Punkt \($0): Zählerstände ablesen, Fotos der Räume machen und die Nebenkostenabrechnung durchgehen." }.joined(separator: "\n")
            + "\n\nViele Grüße\nTobias"
        let mail = MailOutgoing(sender: "Beispiel <ich@example.org>", subject: "Wohnungsübergabe am Freitag", body: body,
                                to: ["anna@example.org"], cc: ["hausverwaltung@example.org"], attachments: ["Protokoll.pdf"])
        let card = PippaMCPWriteTools.sendCard(mail)
        let request = PiUIRequest(id: "snapshot-send", method: "confirm", title: card.title, message: card.message,
                                  options: [card.declineLabel, card.confirmLabel].compactMap { $0 })
        Task {
            _ = await approvals.ask(request)
            approvals.dismiss("snapshot")
        }
    }

    /// The receipt after `mail_send`: sent and found in Sent, no Undo; the draft before it.
    private static func sampleMailSend() -> [Conversation] {
        var sent = ChatMessage(role: .assistant, text: "Die Mail an Anna ist raus, und sie liegt in „Gesendet“.")
        sent.receipts = [PippaMCPWriteReceipt(action: "mailSend", outcome: "done", name: "anna@example.org · “Wohnungsübergabe am Freitag”", reason: "verified")]
        sent.run = RunSummary(run: UUID(), changes: 1, checked: 1)
        sent.duration = 6
        return [Conversation(id: "send", title: "Mail an Anna", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Schick Anna den Entwurf von eben."), sent,
        ])]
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
            // ScreenCaptureKit needs a visible edge. Fixed-width sheets can shrink during layout,
            // so place the final frame two points onto the leftmost display.
            let left = NSScreen.screens.min { $0.frame.minX < $1.frame.minX }?.frame ?? .zero
            window.setFrameOrigin(NSPoint(x: left.minX - window.frame.width + 2, y: left.minY + 80))
            try? FileManager.default.removeItem(at: file)
            try? await Task.sleep(for: .milliseconds(400))   // the window server's first frame, glass included
            let png = await capture(window).flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
            if (try? png?.write(to: file)) == nil { failed.append(file.lastPathComponent) }
            window.orderOut(nil)
            return
        }
        guard let frameView = window.contentView?.superview,
              let rep = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) else { return }
        frameView.cacheDisplay(in: frameView.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: file)
        window.orderOut(nil)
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
            print("live snapshot failed: \(error.localizedDescription)"); return nil
        }
    }

    /// Keeps the size it is given, also taller than the screen (a normal window is clamped to it), and draws as key
    /// so controls keep their active tint in snapshots.
    private final class SnapshotWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var isKeyWindow: Bool { true }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    /// One answer with a table and every kind of result card that comes from this Mac's apps.
    private static func sampleCards() -> [Conversation] {
        let monday = Date(timeIntervalSinceReferenceDate: 815_904_000)
        func decode<T: Decodable>(_ json: String) -> T? { try? JSONDecoder().decode(T.self, from: Data(json.utf8)) }
        let calendar: CalendarCard? = decode("""
        {"title": "Diese Woche", "rangeLabel": "Mo., 3. – So., 9. Nov.", "showsCalendar": true,
         "footer": "Kalender auf diesem Mac · gelesen um 09:41",
         "days": [
          {"label": "Montag, 3. Nov.", "entries": [
            {"time": "08:30 – 09:15", "title": "Zahnarzt Dr. Weber", "calendar": "Privat", "color": "#E5484D", "inactive": false,
             "location": "Lindenstraße 12", "eventID": "e1", "start": \(monday.timeIntervalSinceReferenceDate)},
            {"time": "14:00 – 15:00", "title": "Abstimmung Umzug", "calendar": "Familie", "color": "#30A46C", "inactive": false,
             "note": "vorläufig", "eventID": "e2", "start": \(monday.timeIntervalSinceReferenceDate)}]},
          {"label": "Mittwoch, 5. Nov.", "entries": [
            {"time": "19:30 – 21:00", "title": "Elternabend 3b", "calendar": "Familie", "color": "#30A46C", "inactive": false,
             "location": "Grundschule am Park", "eventID": "e3", "start": \(monday.timeIntervalSinceReferenceDate)},
            {"time": "ganztägig", "title": "Werkstatt: Winterreifen", "calendar": "Privat", "color": "#E5484D", "inactive": true,
             "note": "abgesagt", "eventID": "e4", "start": \(monday.timeIntervalSinceReferenceDate)}]}]}
        """)
        let mail: MailCard? = decode("""
        {"query": "Nebenkosten", "unread": false, "total": 7, "footer": "Mail auf diesem Mac · 3 von 7",
         "notice": "Nicht gelesen: Reisen (Zeitüberschreitung)",
         "items": [
          {"subject": "Nebenkostenabrechnung 2025", "sender": "Hausverwaltung Berger", "account": "Privat", "dateLabel": "Fr., 31. Okt.",
           "preview": "Sehr geehrte Frau Schneider, anbei erhalten Sie die Abrechnung der Betriebskosten für das Jahr 2025 mit einer Nachzahlung von 184,37 €."},
          {"subject": "Re: Zählerstand Wasser", "sender": "Stadtwerke Kundenservice", "account": "Arbeit", "dateLabel": "Di., 21. Okt.",
           "preview": "Vielen Dank für Ihre Meldung. Der Zählerstand wurde übernommen."},
          {"subject": "Termin Ablesung Heizung", "sender": "Techem", "account": "Privat", "dateLabel": "09:12", "preview": ""}]}
        """)
        let reminders: ReminderCard? = decode("""
        {"title": "Erinnerungen · offen", "total": 3, "showsList": true, "footer": "Erinnerungen auf diesem Mac",
         "items": [
          {"title": "Nachzahlung überweisen", "list": "Haushalt", "dueLabel": "Gestern", "overdue": true},
          {"title": "Sparplan prüfen", "list": "Finanzen", "dueLabel": "Fr., 7. Nov.", "overdue": false},
          {"title": "Einspruch Finanzamt vorbereiten", "list": "Finanzen", "overdue": false}]}
        """)
        let prepared = PreparedFilesCard(jobID: UUID(), files: [fixtureDirectory?.appendingPathComponent("Rechnung-Oktober.pdf") ?? URL(fileURLWithPath: "/Users/me/Desktop/Umzug-Fotos.pdf")], pageCount: 12,
                                         totalBytes: 3_250_000, sizeLimitBytes: nil, withinLimit: nil, note: "")
        var answer = ChatMessage(role: .assistant, text: """
        Hier ist der Überblick über die Nebenkosten der letzten drei Jahre:

        | Jahr | Vorauszahlung | Abrechnung | Ergebnis |
        |---|---|---|---|
        | 2023 | 1.920,00 € | 1.874,12 € | −45,88 € |
        | 2024 | 1.920,00 € | 2.010,55 € | 90,55 € |
        | 2025 | 2.040,00 € | 2.224,37 € | 184,37 € |

        Dazu deine Termine, die passenden Mails und was noch offen ist.
        """)
        answer.cards = [calendar.map(ResultCard.calendar), mail.map(ResultCard.mail), reminders.map(ResultCard.reminders),
                        .preparedFiles(prepared)].compactMap { $0 }
        answer.steps = [step("c1", "calendar_read"), step("c2", "mail_search"), step("c3", "reminders_read"), step("c4", "prepare_files")]
        answer.duration = 24
        answer.sources = [ChatSource(kind: .mail, name: "Nebenkostenabrechnung 2025", location: "", detail: "Hausverwaltung Berger")]
        return [Conversation(id: "cards", title: "Nebenkosten und Termine", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Wie haben sich die Nebenkosten entwickelt, und was steht diese Woche an?"), answer,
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

    /// The drawing is an unedited answer of the local Qwen 4.
    private static func samplePages() -> [Conversation] {
        [Conversation(id: "pages", title: "Ablaufplan", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Zeig mir den Ablauf und eine Übersicht."),
            ChatMessage(role: .assistant, text: """
            So läuft der Umzug ab:

            ```svg
            <svg viewBox="0 0 720 220" xmlns="http://www.w3.org/2000/svg" font-family="sans-serif">
              <defs>
                <marker id="pfeil" markerWidth="10" markerHeight="10" refX="8" refY="3" orient="auto">
                  <path d="M0,0 L8,3 L0,6 Z" fill="#555"/>
                </marker>
              </defs>
              <rect x="20" y="60" width="190" height="90" rx="12" fill="#e8f0fe" stroke="#4285f4" stroke-width="2"/>
              <text x="115" y="95" text-anchor="middle" font-size="15" font-weight="bold" fill="#1a3d7c">1. Wohnung kündigen</text>
              <text x="115" y="118" text-anchor="middle" font-size="13" fill="#333">Frist beachten,</text>
              <text x="115" y="136" text-anchor="middle" font-size="13" fill="#333">Kündigung bestätigen lassen</text>
              <line x1="210" y1="105" x2="255" y2="105" stroke="#555" stroke-width="2" marker-end="url(#pfeil)"/>
              <rect x="260" y="60" width="190" height="90" rx="12" fill="#fef3e0" stroke="#f4a242" stroke-width="2"/>
              <text x="355" y="95" text-anchor="middle" font-size="15" font-weight="bold" fill="#8a5a12">2. Kartons packen</text>
              <text x="355" y="118" text-anchor="middle" font-size="13" fill="#333">Karton für Karton,</text>
              <text x="355" y="136" text-anchor="middle" font-size="13" fill="#333">mit Beschriftung + Helfer planen</text>
              <line x1="450" y1="105" x2="495" y2="105" stroke="#555" stroke-width="2" marker-end="url(#pfeil)"/>
              <rect x="500" y="60" width="190" height="90" rx="12" fill="#e6f4ea" stroke="#34a853" stroke-width="2"/>
              <text x="595" y="95" text-anchor="middle" font-size="15" font-weight="bold" fill="#1e6b34">3. Übergabe</text>
              <text x="595" y="118" text-anchor="middle" font-size="13" fill="#333">Wohnung besichtigt übergeben,</text>
              <text x="595" y="136" text-anchor="middle" font-size="13" fill="#333">Protokoll + Schlüssel zurück</text>
            </svg>
            ```

            Und die Übersicht:

            ```html
            <style>.g{display:grid;grid-template-columns:1fr 1fr 1fr;gap:12px}.g div{background:#f3f4f6;border-radius:10px;padding:14px}b{font-size:22px;display:block}</style>
            <h3 style="margin-top:0">Umzug in Zahlen</h3><div class="g"><div><b>42</b>Kisten</div><div><b>3</b>Helfer</div><div><b>1.240 €</b>Kosten</div></div>
            ```
            """),
        ])]
    }

    /// The block is still being written.
    private static func sampleDrawing() -> [Conversation] {
        [Conversation(id: "drawing", title: "Diagramm", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Zeig mir die Kosten als Diagramm."),
            ChatMessage(role: .assistant, text: "Hier sind die Kosten:\n\n```chart\n{\"type\":\"bar\",\"labels\":["),
        ])]
    }

    private static func sampleWeb() -> [Conversation] {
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

    /// A thesis read part by part (runtime/pippa-tools/digest.ts): the answer rests on Pippa's notes.
    private static func sampleRuns() -> [Conversation] {
        let sample = CreatedItem(integration: .calendar, identifier: "snapshot", modified: nil)
        var tidy = ChatMessage(role: .assistant, text: "Erledigt: zwei Termine eingetragen und die Rechnung ins Archiv verschoben.")
        tidy.receipts = [PippaMCPWriteReceipt(action: "calendarAdd", outcome: "done", name: "Mo., 24. Nov., 09:00 – Zahnarzt", created: sample),
                         PippaMCPWriteReceipt(action: "calendarAdd", outcome: "done", name: "Di., 25. Nov., 18:00 – Elternabend", created: sample)]
        tidy.run = RunSummary(run: UUID(), changes: 3, checked: 3, undoable: 3)
        tidy.duration = 9
        var cut = ChatMessage(role: .assistant, text: "")
        cut.run = RunSummary(run: UUID(), changes: 2, checked: 1, unclear: 1)
        var undone = ChatMessage(role: .assistant, text: "Drei Erinnerungen für die Steuer sind angelegt.")
        undone.run = RunSummary(run: UUID(), changes: 3, checked: 3, undone: 2, left: 1)
        undone.duration = 5
        var sorted = ChatMessage(role: .assistant, text: "17 Rechnungen liegen jetzt im Ordner „Rechnungen“. Bei einer hat Mail nicht rechtzeitig geantwortet; sieh bitte in Mail nach.")
        sorted.run = RunSummary(run: UUID(), changes: 18, checked: 17, unclear: 1, undoable: 17, mailMoves: 18)
        sorted.duration = 31
        return [Conversation(id: "runs", title: "Woche vorbereiten", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Trag die Termine aus dem Brief ein und leg die Rechnung ins Archiv."), tidy,
            ChatMessage(role: .user, text: "Und die Termine für Dezember?"), cut,
            ChatMessage(role: .user, text: "Erinnere mich an die Steuerunterlagen."), undone,
            ChatMessage(role: .user, text: "Sortier die Rechnungen aus dem Posteingang in „Rechnungen“."), sorted,
        ])]
    }

    /// Prepared items for For You and the welcome: made-up appointments and a sample invoice.
    private static func sampleMatters(_ fixtures: URL) -> [ProactiveMatter] {
        let now = Date()
        return [
            ProactiveMatter(kind: .morningBrief, matterKey: "snapshot-brief", sourceRef: "snapshot", sourceVersion: "1",
                            title: "Your Thursday: 3 appointments",
                            summary: "09:30 Dentist, Hauptstraße 12\n13:00 Lunch with Anna\n17:30 Parents’ evening at school\nDue today: renew the parking permit.",
                            preparedPrompt: "Help me plan my Thursday.",
                            createdAt: now.addingTimeInterval(-2 * 3600), updatedAt: now.addingTimeInterval(-2 * 3600)),
            ProactiveMatter(kind: .watchedFile, matterKey: "snapshot-file", sourceRef: "snapshot", sourceVersion: "1",
                            title: "New in Downloads: Rechnung-Oktober.pdf",
                            summary: "An invoice from Stadtwerke for October, 84.20 €, due on 30 November.",
                            preparedPrompt: "Look at this invoice and tell me what I need to do.",
                            preparedFiles: [fixtures.appendingPathComponent("Rechnung-Oktober.pdf").path],
                            createdAt: now.addingTimeInterval(-40 * 60), updatedAt: now.addingTimeInterval(-40 * 60)),
            ProactiveMatter(kind: .calendarChange, matterKey: "snapshot-calendar", sourceRef: "snapshot", sourceVersion: "1",
                            title: "Team meeting moved to 15:00",
                            summary: "Friday’s team meeting now starts an hour later and moved to room 2.",
                            preparedPrompt: "What changes for my Friday?",
                            createdAt: now.addingTimeInterval(-10 * 60), updatedAt: now.addingTimeInterval(-10 * 60)),
        ]
    }

    private static func sampleSnoozed() -> [ProactiveMatter] {
        let tomorrow = Calendar.current.date(bySettingHour: 8, minute: 0, second: 0,
                                             of: Date().addingTimeInterval(86_400)) ?? Date().addingTimeInterval(86_400)
        return [ProactiveMatter(kind: .reminderDue, matterKey: "snapshot-reminder", sourceRef: "snapshot", sourceVersion: "1",
                                title: "Call the landlord about the heating", summary: "", preparedPrompt: "Help me call the landlord.",
                                state: .snoozed, snoozedUntil: tomorrow)]
    }

    private static func sampleRoutines() -> [ProactiveRoutine] {
        let now = Date()
        var packs = ProactiveRoutine.starterPacks(language: RoutineUI.language, now: now)
        packs = packs.filter { [.morningBrief, .eveningPreview, .calendarRadar].contains($0.template) }
        for index in packs.indices {
            packs[index].enabled = true
            switch packs[index].template {
            case .morningBrief:
                packs[index].lastOutcome = .prepared; packs[index].lastRunAt = now.addingTimeInterval(-2 * 3600)
            case .calendarRadar:
                packs[index].lastOutcome = .silent; packs[index].lastRunAt = now.addingTimeInterval(-25 * 60)
            default:
                packs[index].nextRunAt = Calendar.current.date(bySettingHour: 18, minute: 0, second: 0, of: now)
            }
        }
        let invoices = ProactiveRoutine(title: "Unread invoices", instruction: "Check my unread mail for invoices.", template: .customCheck,
                                        trigger: .schedule(.weekdays(hour: 8, minute: 30)), executionMode: .localAIReadOnly,
                                        deliveryMode: .deskOnly, lastRunAt: now.addingTimeInterval(-26 * 3600), lastOutcome: .silent, createdAt: now)
        let folder = ProactiveRoutine.watchedFolder(path: "/Users/sample/Downloads", language: RoutineUI.language, enabled: false, now: now)
        return packs + [invoices, folder]
    }

    private static func sampleRoutineRuns() -> [RoutineRunRecord] {
        let now = Date()
        func run(_ title: String, _ outcome: RoutineRunOutcome, _ ago: TimeInterval) -> RoutineRunRecord {
            RoutineRunRecord(routineID: UUID(), routineTitle: title, slotKey: "snapshot", outcome: outcome,
                             startedAt: now.addingTimeInterval(-ago - 2), finishedAt: now.addingTimeInterval(-ago))
        }
        return [run("Calendar Radar", .silent, 25 * 60), run("Morning Brief", .prepared, 2 * 3600), run("Unread invoices", .silent, 26 * 3600)]
    }

    private static func sampleLongDocument() -> [Conversation] {
        var answer = ChatMessage(role: .assistant, text: """
        Die Arbeit untersucht, wie sich **Wärmepumpen in Altbauten** rechnen.

        - **Methode:** 42 Gebäude, Messzeitraum zwei Heizperioden
        - **Ergebnis:** Jahresarbeitszahl im Mittel 3,4; unter 2,8 nur ohne Dämmung der obersten Geschossdecke
        - **Fazit:** wirtschaftlich ab einer Vorlauftemperatur unter 55 °C

        Ich habe das Dokument in Teilen gelesen und mir Notizen gemacht. Für ein genaues Zitat lese ich die Stelle nach.
        """)
        answer.steps = [step("t1", "read", ["path": "/Users/me/Documents/Thesis.docx"], seconds: 312)]
        answer.duration = 341
        answer.sources = [ChatSource(kind: .file, name: "Thesis.docx", location: "/Users/me/Documents/Thesis.docx", detail: nil,
                                     notes: "/Users/me/Library/Application Support/Pippa/digests/Thesis.docx.3f9a1c2b7d.md")]
        answer.context = ContextUsage(tokens: 9_870, window: 16_384)
        return [Conversation(id: "thesis", title: "Thesis zusammenfassen", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Fass mir die Thesis zusammen.", files: ["/Users/me/Documents/Thesis.docx"]), answer,
        ])]
    }

    private static func sampleScript() -> [Conversation] {
        var answer = ChatMessage(role: .assistant, text: """
        In deinem Posteingang sind **240 Mails**. **31** davon sind Rechnungen, **4** warten auf deine Antwort.

        Ich habe dir eine Erinnerung gesetzt, die vier Antworten morgen zu schreiben.
        """)
        answer.steps = [step("s1", "mail_search", ["query": "Posteingang"], seconds: 2),
                        step("s2", "codemode", ["code": "…"], seconds: 9)]
        let sample = CreatedItem(integration: .reminders, identifier: "snapshot-script", modified: nil)
        answer.receipts = [PippaMCPWriteReceipt(action: "reminderAdd", outcome: "done", name: "Vier Mails beantworten · Fr., 20. Nov.", created: sample)]
        answer.duration = 14
        return [Conversation(id: "script", title: "Was liegt im Posteingang?", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Was liegt in meinem Posteingang, und was muss ich beantworten?"), answer,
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

    private static func sampleConversations(answering: Bool = false, failed: Bool = false, starting: Bool = false,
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
        letter.duration = 6
        if !answering && !failed && !limited {
            answer.sources = [ChatSource(kind: .file, name: "ETF-Portfolio.md", location: "/Users/me/Documents/ETF-Portfolio.md", detail: nil),
                              ChatSource(kind: .file, name: "ETF-Ideen.md", location: "/Users/me/Documents/ETF-Ideen.md", detail: nil)]
            answer.checkedDates = ["1. November 2026"]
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
